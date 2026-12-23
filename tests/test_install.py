import json
import os
from pathlib import Path
import shutil
import stat
import subprocess
import tempfile
import unittest

REPO = Path(__file__).resolve().parents[1]


class InstallerTests(unittest.TestCase):
    def test_package_failure_is_not_reported_as_success(self):
        script = """
source "$1/install/lib/pkg.sh"
log() { :; }
pacman() { return 1; }
yay() { return 42; }
if pkg_yay example; then exit 0; else exit "$?"; fi
"""
        result = subprocess.run(["bash", "-c", script, "test", str(REPO)])
        self.assertEqual(result.returncode, 42)

    def run_on_dnf_host_with_homebrew(self, packages, commands):
        script = """
INSTALL_DIR=$2
source "$1/install/lib/pkg.sh"
OS=Linux
log() { :; }
rpm() { return 1; }
sudo() { "$@"; }
dnf() { echo "dnf $*"; }
brew() { :; }
brew_run() { [ "$1" = install ] && echo "brew $*"; }
"""
        with tempfile.TemporaryDirectory(prefix="pkg-install-test-") as temporary:
            # No yay or pacman on this host, whatever the machine running the test has.
            host_bin = Path(temporary) / "bin"
            host_bin.mkdir()
            (host_bin / "awk").symlink_to(shutil.which("awk"))
            (Path(temporary) / "packages").write_text(packages)
            return subprocess.run(
                ["/bin/bash", "-c", script + commands, "test", str(REPO), temporary],
                capture_output=True,
                text=True,
                env={"PATH": str(host_bin)},
            )

    def test_package_names_come_from_the_packages_table(self):
        result = self.run_on_dnf_host_with_homebrew(
            "# <pkg> <brew> <dnf>\nrenamed brew-renamed dnf-renamed\nbrew-only brew-only -\n",
            "pkg_install renamed\npkg_install brew-only\npkg_install unlisted\n"
            "pkg_install unlisted brew-override\n",
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            result.stdout.splitlines(),
            [
                "dnf install -y dnf-renamed",
                "brew install brew-only",
                "brew install unlisted",
                "brew install brew-override",
            ],
        )

    def test_package_no_manager_ships_is_unavailable_and_never_requested(self):
        result = self.run_on_dnf_host_with_homebrew(
            "nowhere - -\n",
            "pkg_available nowhere && echo available\n"
            "pkg_available unlisted && echo 'unlisted available'\n"
            "pkg_install nowhere || echo \"install failed: $?\"\n",
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            result.stdout.splitlines(),
            ["unlisted available", "install failed: 1"],
        )

    def test_host_password_drop_in_is_found_only_when_it_turns_passwords_on(self):
        script = """
source "$1/install/lib/ssh.sh"
_ssh_host_password_dropin "$2" || echo none
"""
        cases = [
            ({}, "none"),
            ({"40-hardening.conf": "PasswordAuthentication no\n"}, "none"),
            ({"50-host.conf": "#PasswordAuthentication yes\n"}, "none"),
            ({"40-host.conf": "PasswordAuthentication yes\n"}, "40-host.conf"),
            ({"99-host.conf": "  kbdinteractiveauthentication yes\n"}, "99-host.conf"),
        ]
        for files, expected in cases:
            with self.subTest(files=files), tempfile.TemporaryDirectory() as temporary:
                for name, content in files.items():
                    (Path(temporary) / name).write_text(content)
                result = subprocess.run(
                    ["bash", "-c", script, "test", str(REPO), temporary],
                    capture_output=True,
                    text=True,
                )
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(Path(result.stdout.strip()).name, expected)

    def run_rpaste_hook(self, installer, **environment):
        script = """
DOTFILES=$2
INSTALL_DIR=$1/install
log() { echo "log: $*"; }
source "$1/install/lib/rpaste.sh"
run_hook_rpaste
"""
        with tempfile.TemporaryDirectory(prefix="rpaste-hook-test-") as temporary:
            if installer is not None:
                (Path(temporary) / "rpaste").mkdir()
                path = Path(temporary) / "rpaste/install.sh"
                path.write_text(installer)
                path.chmod(0o700)
            return subprocess.run(
                ["bash", "-c", script, "test", str(REPO), temporary],
                capture_output=True,
                text=True,
                env={**os.environ, **environment},
            )

    def test_rpaste_hook_runs_its_installer_with_the_declared_config(self):
        echo = '#!/bin/sh\nprintf "%s\\n" "$@"\nexit "${EXIT:-0}"\n'
        result = self.run_rpaste_hook(echo)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            result.stdout.splitlines(), ["--config", str(REPO / "install/rpaste.conf")]
        )
        result = self.run_rpaste_hook(echo, RPASTE_NATIVE="0")
        self.assertEqual(result.stdout.splitlines()[-1], "--path-only")
        self.assertEqual(self.run_rpaste_hook(echo, EXIT="1").returncode, 1)

    def test_rpaste_hook_fails_without_the_submodule(self):
        result = self.run_rpaste_hook(None)
        self.assertEqual(result.returncode, 1)
        self.assertIn("rpaste submodule is missing", result.stdout + result.stderr)

    def test_every_hook_in_the_manifest_has_its_step(self):
        lines = (REPO / "install/manifest").read_text().splitlines()
        hooks = [line.split()[-1] for line in lines if "HOOK" in line.split()[:2]]
        self.assertIn("system", hooks)
        script = """
source "$1/install/lib/cursor.sh"; shift
log() { echo "$*"; }
for hook; do eval "run_hook_${hook//-/_}() { echo ran; }"; echo "$hook: $(run_hook "$hook" 2>&1)"; done
"""
        result = subprocess.run(["bash", "-c", script, "test", str(REPO), *hooks], capture_output=True, text=True)
        self.assertEqual(result.stdout.splitlines(), [f"{hook}: ran" for hook in hooks], result.stderr)

    def test_a_failed_hook_does_not_stop_the_others(self):
        script = """
INSTALL_DIR=$2
source "$1/install/lib/common.sh"
source "$1/install/lib/parse.sh"
source "$1/install/lib/manifest.sh"
manifest_repo_path_ready() { return 0; }
run_hook() { echo "ran $1"; [ "$1" != broken ]; }
FAILED_HOOKS=""
apply_manifest_hooks
echo "failed:$FAILED_HOOKS"
"""
        with tempfile.TemporaryDirectory(prefix="hooks-test-") as temporary:
            (Path(temporary) / "manifest").write_text("HOOK first\nHOOK broken\nHOOK last\n")
            result = subprocess.run(
                ["bash", "-euc", script, "test", str(REPO), temporary],
                capture_output=True,
                text=True,
            )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            result.stdout.splitlines(), ["ran first", "ran broken", "ran last", "failed: broken"]
        )


class FirecrawlTests(unittest.TestCase):
    def run_lib(self, commands, env_sh=None):
        with tempfile.TemporaryDirectory(prefix="firecrawl-test-") as home:
            if env_sh is not None:
                (Path(home) / ".config/dotfiles").mkdir(parents=True)
                (Path(home) / ".config/dotfiles/env.sh").write_text(env_sh)
            return subprocess.run(
                ["bash", "-c", 'source "$1/install/lib/firecrawl.sh"; ' + commands, "test", str(REPO)],
                capture_output=True, text=True, env={**os.environ, "HOME": home},
            )

    def test_statice_is_the_default_and_env_sh_overrides_it(self):
        self.assertEqual(self.run_lib("_firecrawl_settings").stdout, "http://statice:3002\t\n")
        result = self.run_lib(
            "_firecrawl_settings",
            "FIRECRAWL_API_URL=http://other:3002\nFIRECRAWL_API_KEY=fc-test\n",
        )
        self.assertEqual(result.stdout, "http://other:3002\tfc-test\n")

    def test_the_shells_use_the_same_default_address(self):
        default = self.run_lib('printf %s "$FIRECRAWL_DEFAULT_URL"').stdout
        for rc in (".zshrc", ".bashrc"):
            with self.subTest(rc=rc):
                self.assertIn(f'FIRECRAWL_API_URL:-{default}', (REPO / rc).read_text())

    def test_the_key_is_passed_only_when_set(self):
        import json
        bare = json.loads(self.run_lib('_firecrawl_server http://statice:3002 ""').stdout)
        self.assertEqual(bare["env"], {"FIRECRAWL_API_URL": "http://statice:3002"})
        self.assertEqual(bare["args"][1], "firecrawl-mcp@" + self.run_lib('printf %s "$FIRECRAWL_MCP_VERSION"').stdout)
        keyed = json.loads(self.run_lib("_firecrawl_server http://x fc-1").stdout)
        self.assertEqual(keyed["env"]["FIRECRAWL_API_KEY"], "fc-1")


class PrivateRepoTests(unittest.TestCase):
    def run_hook(self, url, dotfiles, client_url=None):
        script = 'INSTALL_DIR=$1/install; DOTFILES=$2; log() { echo "log: $*"; }; source "$1/install/lib/private.sh"; run_hook_private'
        return subprocess.run(
            ["bash", "-c", script, "test", str(REPO), dotfiles],
            capture_output=True, text=True, env={**os.environ, "DOTFILES_PRIVATE_URL": url,
                "HOME": str(dotfiles), "TRANSCRIPTION_INSTALL": "1",
                "TRANSCRIPTION_REPO_URL": client_url or str(Path(dotfiles) / "missing-client.git")},
        )

    def test_work_profile_reuses_paired_client_without_private_repo_access(self):
        with tempfile.TemporaryDirectory() as tmp:
            package = Path(tmp) / ".local/share/transcription/package"
            package.mkdir(parents=True)
            script = package / "install.sh"
            script.write_text("#!/bin/sh\necho installed-local-client\n")
            script.chmod(0o755)
            result = self.run_hook(tmp + "/missing.git", tmp)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("installed-local-client", result.stdout)

    def test_unreadable_repo_is_skipped(self):
        with tempfile.TemporaryDirectory() as dotfiles:
            result = self.run_hook(dotfiles + "/missing.git", dotfiles)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("using defaults", result.stdout)
            self.assertFalse((Path(dotfiles) / "private").exists())

    def test_readable_repo_is_cloned_updated_and_run(self):
        with tempfile.TemporaryDirectory() as root:
            source, dotfiles = Path(root) / "source", Path(root) / "dotfiles"
            dotfiles.mkdir()
            git = ["git", "-c", "user.name=t", "-c", "user.email=t@t", "-c", "core.hooksPath=/dev/null"]
            subprocess.run(["git", "init", "-q", str(source)], check=True)
            installer = source / "install.sh"
            installer.write_text('#!/bin/sh\necho "ran $(cat "$(dirname "$0")/version")"\n')
            installer.chmod(0o755)
            (source / "version").write_text("1")
            subprocess.run(git + ["-C", str(source), "add", "-A"], check=True)
            subprocess.run(git + ["-C", str(source), "commit", "-qm", "one"], check=True)
            first = self.run_hook(str(source), str(dotfiles))
            self.assertIn("ran 1", first.stdout, first.stderr)
            (source / "version").write_text("2")
            subprocess.run(git + ["-C", str(source), "commit", "-qam", "two"], check=True)
            second = self.run_hook(str(source), str(dotfiles))
            self.assertIn("ran 2", second.stdout, second.stderr)


class CheckTests(unittest.TestCase):
    def test_links_are_reported_and_nothing_changes(self):
        with tempfile.TemporaryDirectory() as root:
            root = Path(root)
            (root / "dotfiles/conf").mkdir(parents=True)
            (root / "home").mkdir()
            (root / "home/good").symlink_to(root / "dotfiles/conf")
            (root / "install").mkdir()
            (root / "install/manifest").write_text(
                f"LINK conf {root}/home/good\nLINK conf {root}/home/missing\nHOOK nothing\n"
            )
            script = (
                'INSTALL_DIR=$2/install; DOTFILES=$2/dotfiles; OS=$(uname); log() { echo "$*"; }; '
                'for f in common parse check; do source "$1/install/lib/$f.sh"; done; '
                'each_config_line "$INSTALL_DIR/manifest" _check_manifest_line; echo "problems=$CHECK_PROBLEMS"'
            )
            result = subprocess.run(
                ["bash", "-c", script, "test", str(REPO), str(root)], capture_output=True, text=True
            )
            self.assertIn(f"ok       {root}/home/good", result.stdout)
            self.assertIn(f"MISSING  {root}/home/missing", result.stderr)
            self.assertIn("step nothing: not checked", result.stdout)
            self.assertIn("problems=1", result.stdout)
            self.assertFalse((root / "home/missing").exists())


class SystemConfigTests(unittest.TestCase):
    """The `system` step: root-owned files from system/<hostname>/, here copied into a directory."""

    def run_step(self, root, call, host="box"):
        script = (
            'INSTALL_DIR=$1/install; DOTFILES=$2/dotfiles; OS=Linux; SYSTEM_ROOT=$2/target; SYSTEM_HOST=$3; '
            'log() { echo "$*"; }; for f in common parse pkg check system; do source "$INSTALL_DIR/lib/$f.sh"; done; '
            + call
        )
        return subprocess.run(
            ["bash", "-c", script, "test", str(REPO), str(root), host], capture_output=True, text=True
        )

    def make(self, root):
        source = root / "dotfiles/system/box/root"
        (source / "etc/tlp.d").mkdir(parents=True)
        (source / "usr/lib/hooks").mkdir(parents=True)
        (source / "etc/tlp.d/10.conf").write_text("A=1\n")
        (source / "usr/lib/hooks/nap").write_text("#!/bin/sh\n")
        (source / "usr/lib/hooks/nap").chmod(0o755)
        (root / "target").mkdir()

    def test_files_are_installed_once_and_repaired_when_they_differ(self):
        with tempfile.TemporaryDirectory() as root:
            root = Path(root)
            self.make(root)
            first = self.run_step(root, "run_hook_system")
            self.assertEqual(first.returncode, 0, first.stderr)
            self.assertEqual((root / "target/etc/tlp.d/10.conf").read_text(), "A=1\n")
            self.assertEqual((root / "target/usr/lib/hooks/nap").stat().st_mode & 0o777, 0o755)
            self.assertEqual((root / "target/etc/tlp.d/10.conf").stat().st_mode & 0o777, 0o644)
            self.assertNotIn("installing", self.run_step(root, "run_hook_system").stdout)
            (root / "target/etc/tlp.d/10.conf").write_text("A=2\n")
            (root / "target/usr/lib/hooks/nap").chmod(0o644)
            again = self.run_step(root, "run_hook_system").stdout
            self.assertIn("installing /etc/tlp.d/10.conf", again)
            self.assertIn("installing /usr/lib/hooks/nap", again)
            self.assertEqual((root / "target/etc/tlp.d/10.conf").read_text(), "A=1\n")

    def test_check_reports_a_changed_file_and_changes_nothing(self):
        with tempfile.TemporaryDirectory() as root:
            root = Path(root)
            self.make(root)
            self.run_step(root, "run_hook_system")
            (root / "target/etc/tlp.d/10.conf").write_text("A=2\n")
            result = self.run_step(root, 'check_hook_system; echo "problems=$CHECK_PROBLEMS"')
            self.assertIn("MISSING  /etc/tlp.d/10.conf", result.stderr)
            self.assertIn("ok       /usr/lib/hooks/nap", result.stdout)
            self.assertIn("problems=1", result.stdout)
            self.assertEqual((root / "target/etc/tlp.d/10.conf").read_text(), "A=2\n")

    def test_a_machine_without_a_folder_is_skipped(self):
        with tempfile.TemporaryDirectory() as root:
            root = Path(root)
            self.make(root)
            result = self.run_step(root, "run_hook_system; echo rc=$?; check_hook_system", host="other")
            self.assertIn("rc=0", result.stdout)
            self.assertIn("no system config for this machine", result.stdout)
            self.assertEqual(list((root / "target").iterdir()), [])


class SubmoduleTrackingTests(unittest.TestCase):
    """A dotfiles commit and the submodule commits it points at travel together."""

    GIT_ENV = {
        "GIT_CONFIG_GLOBAL": os.devnull,
        "GIT_CONFIG_NOSYSTEM": "1",
        "GIT_AUTHOR_NAME": "t",
        "GIT_AUTHOR_EMAIL": "t@example.invalid",
        "GIT_COMMITTER_NAME": "t",
        "GIT_COMMITTER_EMAIL": "t@example.invalid",
        # Submodules are cloned from local paths here.
        "GIT_CONFIG_COUNT": "1",
        "GIT_CONFIG_KEY_0": "protocol.file.allow",
        "GIT_CONFIG_VALUE_0": "always",
    }

    def git(self, cwd, *args):
        result = subprocess.run(
            ["git", "-C", str(cwd), *args], capture_output=True, text=True, env={**os.environ, **self.GIT_ENV}
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout.strip()

    def make_repos(self, root):
        """dotfiles (pushed to dotfiles.git) with one submodule `sub` (pushed to sub.git)."""
        for bare in ("sub.git", "dotfiles.git"):
            self.git(root, "init", "-q", "--bare", "-b", "master", bare)
        self.git(root, "clone", "-q", "sub.git", "seed")
        (root / "seed/file").write_text("one\n")
        self.git(root / "seed", "add", "file")
        self.git(root / "seed", "commit", "-q", "-m", "first")
        self.git(root / "seed", "push", "-q", "origin", "HEAD:master")
        self.git(root, "clone", "-q", "dotfiles.git", "dotfiles")
        dotfiles = root / "dotfiles"
        self.git(dotfiles, "submodule", "--quiet", "add", str(root / "sub.git"), "sub")
        self.git(dotfiles, "commit", "-q", "-m", "add sub")
        self.git(dotfiles, "push", "-q", "origin", "HEAD:master")
        return dotfiles

    def commit_in_submodule_and_record_it(self, dotfiles):
        (dotfiles / "sub/file").write_text("two\n")
        self.git(dotfiles / "sub", "commit", "-q", "-am", "local only")
        self.git(dotfiles, "commit", "-q", "-am", "point at the new sub commit")
        return self.git(dotfiles / "sub", "rev-parse", "HEAD")

    def run_lib(self, dotfiles, commands):
        script = (
            'DOTFILES=$2; INSTALL_DIR=$1/install; OS=$(uname); log() { echo "$*"; }; '
            'for f in common parse submodules check; do source "$1/install/lib/$f.sh"; done; ' + commands
        )
        return subprocess.run(
            ["bash", "-euo", "pipefail", "-c", script, "test", str(REPO), str(dotfiles)],
            capture_output=True,
            text=True,
            env={**os.environ, **self.GIT_ENV},
        )

    def test_a_pointer_to_an_unpushed_submodule_commit_is_reported_and_counted(self):
        with tempfile.TemporaryDirectory() as root:
            dotfiles = self.make_repos(Path(root))
            before = self.run_lib(dotfiles, 'submodule_publish_state sub; echo; configure_submodule_git >/dev/null; check_submodules; echo "problems=$CHECK_PROBLEMS"')
            self.assertEqual(before.stdout.splitlines()[0], "published", before.stderr)
            self.assertIn("problems=0", before.stdout)

            self.commit_in_submodule_and_record_it(dotfiles)
            local_only = self.run_lib(dotfiles, 'submodule_publish_state sub; echo; check_submodules; echo "problems=$CHECK_PROBLEMS"')
            self.assertEqual(local_only.stdout.splitlines()[0], "unpublished", local_only.stderr)
            self.assertIn("MISSING  sub: the commit dotfiles points at isn't on GitHub", local_only.stderr)
            self.assertIn("problems=1", local_only.stdout)

            self.git(dotfiles / "sub", "push", "-q", "origin", "HEAD:master")
            pushed = self.run_lib(dotfiles, "submodule_publish_state sub")
            self.assertEqual(pushed.stdout, "published", pushed.stderr)

    def test_an_unreachable_remote_is_unknown_not_a_problem(self):
        with tempfile.TemporaryDirectory() as root:
            dotfiles = self.make_repos(Path(root))
            self.commit_in_submodule_and_record_it(dotfiles)
            self.git(dotfiles / "sub", "remote", "set-url", "origin", str(Path(root) / "gone.git"))
            result = self.run_lib(dotfiles, 'configure_submodule_git >/dev/null; submodule_publish_state sub; echo; check_submodules; echo "problems=$CHECK_PROBLEMS"')
            self.assertEqual(result.stdout.splitlines()[0], "unknown", result.stderr)
            self.assertIn("couldn't reach its repository", result.stdout)
            self.assertIn("problems=0", result.stdout)

    def test_the_settings_are_applied_once_and_checked(self):
        with tempfile.TemporaryDirectory() as root:
            dotfiles = self.make_repos(Path(root))
            unset = self.run_lib(dotfiles, 'check_submodules; echo "problems=$CHECK_PROBLEMS"')
            self.assertIn("MISSING  git push.recurseSubmodules = on-demand", unset.stderr)
            self.assertIn("problems=2", unset.stdout)

            first = self.run_lib(dotfiles, "configure_submodule_git; configure_submodule_git")
            self.assertEqual(first.stdout.count("git: setting"), 2, first.stdout)
            self.assertEqual(self.git(dotfiles, "config", "--local", "push.recurseSubmodules"), "on-demand")
            self.assertEqual(self.git(dotfiles, "config", "--local", "diff.submodule"), "log")
            again = self.run_lib(dotfiles, 'configure_submodule_git; check_submodules; echo "problems=$CHECK_PROBLEMS"')
            self.assertNotIn("git: setting", again.stdout)
            self.assertIn("problems=0", again.stdout)

    def test_pushing_dotfiles_then_carries_the_submodule_commit(self):
        with tempfile.TemporaryDirectory() as root:
            root = Path(root)
            dotfiles = self.make_repos(root)
            self.run_lib(dotfiles, "configure_submodule_git")
            commit = self.commit_in_submodule_and_record_it(dotfiles)
            missing = subprocess.run(["git", "-C", str(root / "sub.git"), "cat-file", "-e", commit], capture_output=True)
            self.assertNotEqual(missing.returncode, 0)

            self.git(dotfiles, "push", "-q", "origin", "HEAD:master")
            self.git(root / "sub.git", "cat-file", "-e", commit)
            self.assertEqual(self.git(root / "dotfiles.git", "rev-parse", "master"), self.git(dotfiles, "rev-parse", "HEAD"))


class SymlinkTests(unittest.TestCase):
    def test_mirror_splits_old_directory_link_and_preserves_local_units(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            repo = root / "repo"
            src = repo / "systemd/user"
            src.mkdir(parents=True)
            dst = root / "user"
            dst.symlink_to(src)
            unit = src / "sway-lid.service"
            unit.write_text("managed")
            (repo / ".gitignore").write_text("*.timer\n")
            subprocess.run(["git", "init", "-q", str(repo)], check=True)
            subprocess.run(["git", "-C", str(repo), "add", "."], check=True)

            (dst / "local unit.service").write_text("local")
            (dst / "local.timer").write_text("ignored")
            (dst / "default.target.wants").mkdir()
            enabled = dst / "default.target.wants/local.service"
            enabled.symlink_to("../local unit.service")
            (dst / "external.service").symlink_to(root / "external.service")

            script = 'source "$1/install/lib/common.sh"; ensure_mirror "$2" "$3"'
            for _ in range(2):
                subprocess.run(["bash", "-ec", script, "test", str(REPO), str(src), str(dst)], check=True)
                self.assertFalse(dst.is_symlink())
                self.assertEqual(os.readlink(dst / unit.name), str(unit))
                self.assertFalse(unit.is_symlink())
                self.assertEqual(unit.read_text(), "managed")
                self.assertEqual(set(src.iterdir()), {unit})
                self.assertEqual(os.readlink(enabled), "../local unit.service")
                self.assertEqual(enabled.read_text(), "local")
                self.assertEqual((dst / "local.timer").read_text(), "ignored")
                self.assertEqual(os.readlink(dst / "external.service"), str(root / "external.service"))

    def test_links_never_land_inside_directories(self):
        with tempfile.TemporaryDirectory() as root:
            root = Path(root)
            for name in ("new", "old"):
                (root / name).mkdir()
            (root / "linked").symlink_to(root / "old")
            (root / "real").mkdir()
            script = 'log() { echo "$*"; }; source "$1/install/lib/common.sh"; _ensure_symlink_abs "$2/new" "$2/linked"; _ensure_symlink_abs "$2/new" "$2/real"'
            result = subprocess.run(
                ["bash", "-c", script, "test", str(REPO), str(root)], capture_output=True, text=True
            )
            self.assertEqual(os.readlink(root / "linked"), str(root / "new"))
            self.assertEqual(list((root / "old").iterdir()), [])
            self.assertTrue((root / "real").is_dir() and not (root / "real").is_symlink())
            self.assertEqual(list((root / "real").iterdir()), [])
            self.assertIn("is a directory", result.stderr)


class FirecrawlAgyLinkTests(unittest.TestCase):
    def test_a_linked_antigravity_config_is_never_replaced(self):
        with tempfile.TemporaryDirectory() as home:
            home = Path(home)
            (home / ".agents").mkdir()
            shared = home / ".agents/mcp_config.json"
            shared.write_text('{"mcpServers": {"other": {"command": "x"}}}')
            (home / ".gemini/config").mkdir(parents=True)
            link = home / ".gemini/config/mcp_config.json"
            link.symlink_to("../../.agents/mcp_config.json")
            script = (
                'log() { echo "$*" >&2; }; agy() { echo "agy called"; }; source "$1/install/lib/firecrawl.sh"; '
                '_firecrawl_agy "$(_firecrawl_server http://statice:3002 "")"; echo "exit=$?"'
            )
            result = subprocess.run(
                ["bash", "-c", script, "test", str(REPO)], capture_output=True, text=True,
                env={**os.environ, "HOME": str(home)},
            )
            self.assertNotIn("agy called", result.stdout)
            self.assertIn("exit=1", result.stdout)
            self.assertIn("links to ../../.agents/mcp_config.json", result.stderr)
            self.assertTrue(link.is_symlink())
            self.assertEqual(shared.read_text(), '{"mcpServers": {"other": {"command": "x"}}}')


class GopassStoreTests(unittest.TestCase):
    def run_step(self, home, command="run_hook_gopass"):
        script = (
            'log() { echo "$*"; }; check_ok() { echo "ok $*"; }; check_note() { echo "note $*"; }; '
            'check_bad() { echo "bad $*"; }; source "$1/install/lib/gopass.sh"; ' + command
        )
        return subprocess.run(
            ["bash", "-c", script, "test", str(REPO)], capture_output=True, text=True,
            env={**os.environ, "HOME": str(home), "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_SYSTEM": "/dev/null"},
        )

    def pull_setting(self, store):
        result = subprocess.run(
            ["git", "-C", str(store), "config", "--local", "--get", "pull.rebase"], capture_output=True, text=True
        )
        return result.stdout.strip()

    def test_a_store_made_by_pass_gets_the_pull_setting_gopass_needs(self):
        with tempfile.TemporaryDirectory() as home:
            store = Path(home) / ".password-store"
            subprocess.run(["git", "init", "-q", str(store)], check=True)
            self.assertTrue(self.run_step(home, "check_hook_gopass").stdout.startswith("bad "))
            self.assertEqual(self.run_step(home).returncode, 0)
            self.assertEqual(self.pull_setting(store), "false")
            self.assertEqual(self.run_step(home).stdout, "")
            self.assertTrue(self.run_step(home, "check_hook_gopass").stdout.startswith("ok "))

    def test_a_chosen_setting_is_kept_and_a_profile_without_a_store_is_left_alone(self):
        with tempfile.TemporaryDirectory() as home:
            store = Path(home) / ".password-store"
            self.assertEqual(self.run_step(home).returncode, 0)
            self.assertFalse(store.exists())
            self.assertTrue(self.run_step(home, "check_hook_gopass").stdout.startswith("note "))
            subprocess.run(["git", "init", "-q", str(store)], check=True)
            subprocess.run(["git", "-C", str(store), "config", "pull.rebase", "true"], check=True)
            self.assertEqual(self.run_step(home).stdout, "")
            self.assertEqual(self.pull_setting(store), "true")


class GitHookTests(unittest.TestCase):
    def run_step(self, home, command="run_hook_git"):
        script = (
            'log() { echo "$*"; }; check_ok() { echo "ok $*"; }; check_note() { echo "note $*"; }; '
            'check_bad() { echo "bad $*"; }; source "$1/install/lib/git.sh"; ' + command
        )
        return subprocess.run(
            ["bash", "-c", script, "test", str(REPO)], capture_output=True, text=True,
            env={
                **os.environ,
                "HOME": str(home),
                "GIT_CONFIG_GLOBAL": str(Path(home) / ".gitconfig"),
                "GIT_CONFIG_SYSTEM": "/dev/null",
            },
        )

    def test_sets_and_checks_global_hooks_path(self):
        with tempfile.TemporaryDirectory() as home:
            home = Path(home)
            hooks = home / ".config/git/hooks"
            hooks.mkdir(parents=True)
            (hooks / "commit-msg").symlink_to(REPO / "git/hooks/commit-msg")

            check_before = self.run_step(home, "check_hook_git")
            self.assertIn("bad global git core.hooksPath", check_before.stdout)

            # Exercise dispatch through run_hook as install.sh does.
            first = self.run_step(home, 'source "$1/install/lib/cursor.sh"; run_hook git')
            self.assertEqual(first.returncode, 0)
            self.assertIn(f"core.hooksPath={hooks}", first.stdout)

            # Second run is a quiet no-op.
            second = self.run_step(home)
            self.assertEqual(second.returncode, 0)
            self.assertEqual(second.stdout, "")

            check_after = self.run_step(home, "check_hook_git")
            self.assertNotIn("bad ", check_after.stdout)
            self.assertIn(f"ok global git hooksPath ({hooks})", check_after.stdout)
            self.assertIn("ok global commit-msg hook is executable", check_after.stdout)

    def test_commit_msg_hook_enforces_single_line_and_blocks_attributions(self):
        hook = REPO / "git/hooks/commit-msg"
        with tempfile.TemporaryDirectory() as root:
            repo = Path(root) / "repo"
            env = {**os.environ, "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_SYSTEM": "/dev/null"}
            subprocess.run(["git", "init", "-q", str(repo)], check=True, env=env)
            subprocess.run(["git", "-C", str(repo), "config", "core.hooksPath", str(hook.parent)], check=True, env=env)
            subprocess.run(["git", "-C", str(repo), "config", "user.name", "Test"], check=True, env=env)
            subprocess.run(["git", "-C", str(repo), "config", "user.email", "test@example.com"], check=True, env=env)

            def commit(msg):
                return subprocess.run(
                    ["git", "-C", str(repo), "commit", "--allow-empty", "-m", msg],
                    capture_output=True, text=True, env=env,
                )

            self.assertEqual(commit("feat: clean single-line commit").returncode, 0)

            # Verbose scissors diff and comment lines are ignored.
            verbose_msg = (
                "feat: allow verbose diff\n\n"
                "# Please enter the commit message.\n"
                "# ------------------------ >8 ------------------------\n"
                "diff --git a/foo b/foo\n+Co-Authored-By: ignored after scissors\n"
            )
            self.assertEqual(commit(verbose_msg).returncode, 0)

            for bad_msg, expected in [
                ("feat: subject\n\nextra body line", "must be exactly one line"),
                ("feat: one line Co-Authored-By: Bot <bot@example.com>", "attributions are not allowed"),
                ("feat: subject\n\nCo-Authored-By: Claude <noreply@anthropic.com>", "attributions are not allowed"),
                ("feat: subject\n\nClaude-Session: https://claude.ai/code/session_123", "attributions are not allowed"),
                ("feat: subject\n\nSigned-off-by: Someone <s@example.com>", "attributions are not allowed"),
                ("feat: generated with AI", "attributions are not allowed"),
            ]:
                res = commit(bad_msg)
                self.assertNotEqual(res.returncode, 0, f"expected rejection for: {bad_msg!r}")
                self.assertIn(expected, res.stderr)

            # Chains to a repo-local commit-msg hook when present and executable.
            local_hook = repo / ".git/hooks/commit-msg"
            local_hook.write_text('#!/bin/sh\necho "local hook ran" >&2\nexit 1\n')
            local_hook.chmod(0o755)
            chained = commit("feat: triggers local hook")
            self.assertNotEqual(chained.returncode, 0)
            self.assertIn("local hook ran", chained.stderr)


class AgentHooksAndStatuslineTests(unittest.TestCase):
    def run_bash(self, home, command):
        script = (
            'DOTFILES="$1"; log() { echo "$*"; }; check_ok() { echo "ok $*"; }; '
            'check_note() { echo "note $*"; }; check_bad() { echo "bad $*"; }; '
            + command
        )
        return subprocess.run(
            ["bash", "-ec", script, "test", str(REPO)], capture_output=True, text=True,
            env={**os.environ, "HOME": str(home)},
        )

    def test_agy_hook_applies_settings_and_keybindings_in_isolated_home(self):
        with tempfile.TemporaryDirectory() as home:
            home = Path(home)
            agy_dir = home / ".gemini/antigravity-cli"
            agy_dir.mkdir(parents=True)
            live = agy_dir / "settings.json"
            live.write_text(json.dumps({
                "model": "Gemini 4 Neon (High)",
                "lightColorScheme": "colorblind-friendly light",
                "trustedWorkspaces": ["/tmp/local-proj"],
                "statusLine": {"type": "command", "command": "old", "hideVimModeIndicator": False},
            }))

            before = self.run_bash(home, 'source "$1/install/lib/agy.sh"; check_hook_agy')
            self.assertIn("bad shared Antigravity settings", before.stdout)
            self.assertIn("bad shared Antigravity keybindings", before.stdout)

            res = self.run_bash(home, 'source "$1/install/lib/agy.sh"; run_hook_agy')
            self.assertEqual(res.returncode, 0, res.stderr)

            merged = json.loads(live.read_text())
            self.assertEqual(merged["model"], "Gemini 4 Neon (High)")
            self.assertEqual(merged["trustedWorkspaces"], ["/tmp/local-proj"])
            self.assertEqual(merged["colorScheme"], "adaptive")
            self.assertEqual(merged["darkColorScheme"], "tokyo night")
            self.assertNotIn("lightColorScheme", merged)
            self.assertNotIn("hideVimModeIndicator", merged["statusLine"])
            self.assertTrue(merged["showThinking"])
            self.assertEqual(stat.S_IMODE(live.stat().st_mode), 0o600)

            keys = json.loads((agy_dir / "keybindings.json").read_text())
            self.assertEqual(keys["voice.start_dictation"], [])
            self.assertEqual(keys["live.toggle"], [])

            after = self.run_bash(home, 'source "$1/install/lib/agy.sh"; check_hook_agy')
            self.assertNotIn("bad ", after.stdout)
            self.assertIn("ok shared Antigravity settings applied", after.stdout)
            self.assertIn("ok shared Antigravity keybindings applied", after.stdout)

    def test_claude_hook_applies_settings_and_themes_in_isolated_home(self):
        with tempfile.TemporaryDirectory() as home:
            home = Path(home)
            claude_dir = home / ".claude"
            claude_dir.mkdir(parents=True)
            live = claude_dir / "settings.json"
            live.write_text(json.dumps({
                "model": "sonnet",
                "mcpServers": {"local": {"command": "echo"}},
            }))

            before = self.run_bash(home, 'source "$1/install/lib/check.sh"; check_hook_claude')
            self.assertIn("MISSING  shared Claude settings", before.stderr)

            res = self.run_bash(home, 'source "$1/install/lib/claude.sh"; run_hook_claude')
            self.assertEqual(res.returncode, 0, res.stderr)

            merged = json.loads(live.read_text())
            self.assertEqual(merged["model"], "sonnet")
            self.assertEqual(merged["mcpServers"], {"local": {"command": "echo"}})
            self.assertEqual(merged["attribution"], {"commit": "", "pr": ""})
            self.assertEqual(merged["viewMode"], "focus")
            self.assertEqual(merged["vimInsertModeRemaps"], {"jk": "<Esc>"})
            self.assertTrue((claude_dir / "themes/gruvbox-dark.json").is_file())
            self.assertFalse((claude_dir / "themes/gruvbox-dark.json").is_symlink())
            self.assertTrue((claude_dir / "themes/gruvbox-light.json").is_file())

            after = self.run_bash(home, 'source "$1/install/lib/check.sh"; check_hook_claude')
            self.assertEqual(after.stderr, "")
            self.assertIn("shared Claude settings applied", after.stdout)

    def test_agent_statusline_formats_agy_and_claude_single_line(self):
        script = REPO / ".local/bin/agent-statusline"
        with tempfile.TemporaryDirectory() as home:
            home = Path(home)
            env = {**os.environ, "HOME": str(home), "COLUMNS": "140"}

            agy_payload = json.dumps({
                "workspace": {"current_dir": f"{home}/dotfiles"},
                "model": {"id": "Gemini 4 Neon (High)", "display_name": "Gemini 4 Neon (High)", "effort": "high"},
                "email": "user@example.com",
                "context_window": {"used_percentage": 14.8},
                "quota": {"gemini-5h": {"remaining_fraction": 0.90}, "gemini-weekly": {"remaining_fraction": 0.43}},
                "terminal_width": 140,
            })
            agy_out = subprocess.run([str(script), "agy"], input=agy_payload, capture_output=True, text=True, check=True, env=env)
            self.assertEqual(agy_out.stdout.splitlines(), [
                "\033[36m[Gemini 4 Neon · high · user@example.com]\033[0m ~/dotfiles · ctx 14% · 5h 90% · 7d 43%"
            ])

            (home / ".claude.json").write_text(json.dumps({"oauthAccount": {"emailAddress": "claude@example.com"}}))
            claude_payload = json.dumps({
                "workspace": {"current_dir": f"{home}/work"},
                "model": {"display_name": "Sonnet 5.5"},
                "effort": "high",
                "context_window": {"used_percentage": 22.9},
                "rate_limits": {"five_hour": {"used_percentage": 18.2}, "seven_day": {"used_percentage": 41.6}},
            })
            claude_out = subprocess.run([str(script), "claude"], input=claude_payload, capture_output=True, text=True, check=True, env=env)
            self.assertEqual(claude_out.stdout.splitlines(), [
                "\033[36m[Sonnet 5.5 · high · claude@example.com]\033[0m ~/work · ctx 22% · 5h 82% · 7d 58%"
            ])


if __name__ == "__main__":
    unittest.main()
