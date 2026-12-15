import base64
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import textwrap
import time
import unittest

from terminal_fixture import Terminal

REPO = Path(__file__).resolve().parents[1]
ANNOTATE = REPO / "tmux/annotate"
MARKER = "──────── your message below ────────"


def run(*command, **options):
    return subprocess.run([str(c) for c in command], capture_output=True, text=True, timeout=30, **options)


def write_tool(folder, name, body):
    folder.mkdir(exist_ok=True)
    (folder / name).write_text("#!/bin/sh\n" + body)
    (folder / name).chmod(0o755)


class Scratch(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="annotate test ")  # a space, on purpose
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)


def text(value):
    return {"type": "text", "text": value}


def tool(name):
    return {"type": "tool_use", "name": name, "input": {}}


class Session:
    """A transcript in which every record follows the one before it."""

    def __init__(self):
        self.records = []
        self.last = None

    def add(self, kind, after=None, **fields):
        uuid = f"u{len(self.records)}"
        self.records.append({"type": kind, "uuid": uuid, "parentUuid": after or self.last, **fields})
        self.last = uuid
        return uuid

    def user(self, content, **fields):
        return self.add("user", message={"content": content}, **fields)

    def claude(self, *blocks, **fields):
        return self.add("assistant", message={"content": list(blocks)}, **fields)

    def queued(self, prompt, **fields):
        return self.add("attachment", attachment={"type": "queued_command", "prompt": prompt, **fields})


class ClaudeAdapterTests(Scratch):
    def conversation(self, session, account=".claude-2", recorded=True):
        home = self.root / account
        (home / "sessions").mkdir(parents=True)
        (home / "projects/-moved-here").mkdir(parents=True)
        if recorded:
            (home / "sessions/77.json").write_text(json.dumps({"pid": 77, "sessionId": "abc"}))
        if session:
            lines = "\n".join(json.dumps(r) for r in session.records)
            # mid-turn the last line can be half-written
            (home / "projects/-moved-here/abc.jsonl").write_text(lines + '\n{"type": "assist')
        env = {k: v for k, v in os.environ.items() if k != "CLAUDE_CONFIG_DIR"}
        return run(ANNOTATE / "adapters/claude", "socket", "%1", "77", env=dict(env, HOME=str(self.root)))

    def test_whole_conversation_with_tool_calls_summed_up(self):
        s = Session()
        s.user("<system-reminder>injected</system-reminder>", isMeta=True)
        s.user("first question")
        s.claude(text("answer one"))
        s.claude(tool("Bash"))
        s.user([{"type": "tool_result", "content": "secret output"}])
        s.claude(tool("Bash"), tool("mcp__web__search"))
        s.claude(text("done"))
        s.user("<command-name>/review</command-name>\n<command-args>pr 5</command-args>")
        s.claude(text("subagent chatter"), isSidechain=True)
        s.claude(tool("Read"))
        s.queued("also check the tests", humanTurn=True)
        s.queued("<task-notification>x</task-notification>")
        s.user("a summary of what came before", isCompactSummary=True)
        s.user([text("what is this?"), {"type": "image"}])
        s.claude(text("a picture"))
        result = self.conversation(s)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            result.stdout.split("\n\n"),
            [
                "## You", "first question",
                "## Claude", "answer one", "⏺ 3 tool calls: Bash, search", "done",
                "## You", "/review pr 5",
                "## Claude", "⏺ 1 tool call: Read",
                "## You", "also check the tests", "what is this?\n[image]",
                "## Claude", "a picture\n",
            ],
        )  # fmt: skip

    def test_a_rewound_prompt_and_its_replies_are_left_out(self):
        s = Session()
        s.user("start")
        fork = s.claude(text("ready"))
        s.user("first wording")
        s.claude(text("abandoned reply"))
        s.user("abandoned follow-up")
        s.user("second wording", after=fork)
        s.claude(text("kept reply"))
        shown = self.conversation(s).stdout
        self.assertIn("ready\n\n## You\n\nsecond wording\n\n## Claude\n\nkept reply", shown)
        self.assertNotIn("first wording", shown)
        self.assertNotIn("abandoned", shown)

    def test_replies_to_parallel_tool_calls_are_not_mistaken_for_a_rewind(self):
        s = Session()
        s.user("start")
        one = s.claude(tool("Read"))
        s.claude(tool("Grep"))
        s.user([{"type": "tool_result", "content": "b"}])
        s.user([{"type": "tool_result", "content": "a"}], after=one)
        s.claude(text("both read"))
        self.assertIn("⏺ 2 tool calls: Read, Grep\n\nboth read", self.conversation(s).stdout)

    def test_images_sent_mid_turn_shell_commands_and_dialog_answers(self):
        s = Session()
        s.user("start")
        one = s.claude(tool("AskUserQuestion"))
        s.claude(tool("Read"))
        s.user([{"type": "tool_result", "content": "x"}])
        # answered while another call ran: beside the main line, not a rewind
        s.user([{"type": "tool_result", "content": "x"}], after=one, toolUseResult={"answers": {"Which?": "this"}})
        s.queued([text("look"), {"type": "image"}], humanTurn=True)
        s.user("<bash-input>ls -l</bash-input>")
        s.user("<bash-stdout>files</bash-stdout><bash-stderr></bash-stderr>")
        s.claude(text("seen"))
        result = self.conversation(s)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("## You\n\nWhich?\n→ this\n\nlook\n[image]\n\n! ls -l\n\n## Claude\n\nseen", result.stdout)

    def test_says_why_there_is_nothing_to_show(self):
        unknown = self.conversation(None, account=".claude", recorded=False)
        self.assertEqual((unknown.returncode, unknown.stderr.strip()), (1, "Claude Code has no record of this session"))
        empty = self.conversation(None, account=".claude-2")
        self.assertEqual((empty.returncode, empty.stderr.strip()), (1, "this session has no messages yet"))


def item(item_type, **fields):
    return {"type": "event_msg", "payload": {"type": "item_completed", "item": {"type": item_type, **fields}}}


def said(item_type, *texts, **fields):
    block = "text" if item_type == "UserMessage" else "Text"
    return item(item_type, content=[{"type": block, "text": t} for t in texts], **fields)


class CodexAdapterTests(Scratch):
    def rollout(self, name, records, source="cli"):
        path = self.root / f"rollout-{name}.jsonl"
        meta = {"type": "session_meta", "payload": {"id": name, "source": source}}
        lines = [json.dumps(r) for r in [meta, *records]]
        path.write_text("\n".join(lines) + '\n{"type": "event_m')  # half-written, mid-turn
        return path

    def conversation(self, *open_files):
        # a process holding the files open, as Codex does
        holder = subprocess.Popen(
            ["bash", "-c", 'n=3; for f; do eval "exec $n<\\"\\$f\\""; n=$((n + 1)); done; exec sleep 30', "x", *map(str, open_files)]
        )
        self.addCleanup(holder.wait)
        self.addCleanup(holder.kill)
        time.sleep(0.3)
        return run(ANNOTATE / "adapters/codex", "socket", "%1", str(holder.pid))

    def test_the_conversation_with_tool_calls_summed_up(self):
        main = self.rollout(
            "main",
            [
                {"type": "response_item", "payload": {"type": "message", "role": "user", "content": []}},  # AGENTS.md
                said("UserMessage", "fix the build"),
                item("Reasoning", summary_text=["thinking"]),
                said("AgentMessage", "looking", phase="commentary"),
                item("CommandExecution", command=["/bin/zsh", "-lc", "make"]),
                item("FileChange", changes={"a.py": {}}),
                item("McpToolCall", server="browser", tool="click"),
                item("Extension", kind="web.search"),
                item("Extension", kind="clock.sleep"),
                item("ContextCompaction"),
                said("AgentMessage", "fixed", phase="final_answer"),
                said("UserMessage", "thanks"),
                {"type": "event_msg", "payload": {"type": "item_completed", "item": {"type": "UserMessage", "content": [{"type": "skill", "name": "review", "path": "/x"}]}}},
            ],
        )
        result = self.conversation(main)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            result.stdout.split("\n\n"),
            [
                "## You", "fix the build",
                "## Codex", "looking", "⏺ 5 tool calls: shell, edit, click, web search, wait", "fixed",
                "## You", "thanks", "[skill: review]\n",
            ],
        )  # fmt: skip

    def test_shows_the_session_the_person_started_not_its_subagents(self):
        earlier = self.rollout("earlier", [said("UserMessage", "before /new")])
        main = self.rollout("main", [said("UserMessage", "the main thread")])
        os.utime(earlier, (1, 1))
        spawned = {"subagent": {"thread_spawn": {"parent_thread_id": "main"}}}
        sub = self.rollout("sub", [said("UserMessage", "subagent brief")], source=spawned)
        os.utime(main, (100, 100))
        os.utime(sub, (200, 200))  # a subagent's file is often the newest
        self.assertEqual(self.conversation(earlier, main, sub).stdout, "## You\n\nthe main thread\n")

    def test_says_why_there_is_nothing_to_show(self):
        none = self.conversation()
        self.assertEqual((none.returncode, none.stderr.strip()), (1, "Codex has no session file open"))
        empty = self.conversation(self.rollout("main", []))
        self.assertEqual((empty.returncode, empty.stderr.strip()), (1, "this session has no messages yet"))


class DefaultAdapterTests(Scratch):
    def capture(self, alternate):
        tools = self.root / "bin"
        body = """case "$*" in
  *alternate_on*) echo %d ;;
  *) echo "$@" > "$ARGS"; printf "\\n\\n$ make\\nok\\n\\n\\nbuilt\\n\\n\\n" ;;
esac
"""
        write_tool(tools, "tmux", body % alternate)
        env = dict(os.environ, PATH=f"{tools}:{os.environ['PATH']}", ARGS=str(self.root / "args"))
        shown = run(ANNOTATE / "adapters/default", "/tmp/s", "%3", env=env).stdout
        return shown, (self.root / "args").read_text().strip()

    def test_whole_scrollback_without_blank_lines_at_the_ends(self):
        shown, asked = self.capture(alternate=0)
        self.assertEqual(shown, "$ make\nok\n\n\nbuilt\n")
        self.assertEqual(asked, "-S /tmp/s capture-pane -p -J -t %3 -S -")

    def test_a_full_screen_program_shows_its_screen_not_what_ran_before(self):
        self.assertEqual(self.capture(alternate=1)[1], "-S /tmp/s capture-pane -p -J -t %3 -S 0")


# Claude started through a wrapper, which leads the pane's foreground group. A
# tool command of Claude's has a group of its own; another pane runs Claude too;
# a process named like the adapters' lib folder is not an adapter.
FAKE_PS = """case "$*" in
  "-o tpgid= -p 400") echo " 500" ;;
  "-eo pid=,pgid=,comm=") printf '300 300 claude\\n400 400 zsh\\n500 500 bash\\n501 500 lib\\n502 500 /opt/bin/claude\\n600 600 bash\\n' ;;
esac
"""
FAKE_TMUX = """for last; do :; done
case "$last" in
  '#{?pane_in_mode,#{scroll_position},}') echo "$SCROLLED" ;;
  '#{pane_height}') echo 10 ;;
  '#{pane_pid}') echo 400 ;;
  '#{pane_current_command}') echo bash ;;
  '#{pane_current_path}') echo /tmp ;;
esac
case "$*" in
  *"capture-pane -p -J -t %1 -S -30 -E -21"*) echo 'scrolled to' ;;
  *"capture-pane -p -J -t %1") echo 'on screen' ;;
  *capture-pane*) echo 'screen text' ;;
  *display-popup*) printf '%s' "$last" > "$POPUP"; printf '%s\\n' "$@" > "$POPUP.args" ;;
esac
"""


class PaneAnnotateTests(Scratch):
    def open_pane(self, adapter, scrolled=""):
        # the script next to adapters of our own, in a folder with a space
        shutil.rmtree(self.root / "annotate", ignore_errors=True)
        shutil.copytree(ANNOTATE, self.root / "annotate")
        write_tool(self.root / "annotate/adapters", "claude", adapter)
        tools = self.root / "bin"
        write_tool(tools, "ps", FAKE_PS)
        write_tool(tools, "tmux", FAKE_TMUX)
        write_tool(tools, "nvim", 'printf "%s\\n" "$@" > "$OPENED"\n')
        env = dict(
            os.environ,
            PATH=f"{tools}:{os.environ['PATH']}",
            POPUP=str(self.root / "popup"),
            OPENED=str(self.root / "opened"),
            XDG_CACHE_HOME=str(self.root / "cache dir"),
            SCROLLED=scrolled,
        )
        result = run(self.root / "annotate/bin/pane-annotate", "/tmp/s", "%1", "client", env=env)
        self.assertEqual(result.returncode, 0, result.stderr)
        # run the popup's command the way tmux does, through a shell
        run("bash", "-c", (self.root / "popup").read_text(), env=env)
        *flags, script, opened = (self.root / "opened").read_text().splitlines()
        self.assertEqual(flags, ["--cmd", "set nomodeline", "-S"])
        self.assertEqual(Path(script), (self.root / "annotate/annotate.lua").resolve())
        self.assertEqual(Path(opened).stat().st_mode & 0o077, 0, "a conversation must not be readable by others")
        self.assertIn(f"ANNOTATE_VIEW={opened}.view", (self.root / "popup.args").read_text().splitlines())
        return Path(opened)

    def test_finds_the_claude_of_this_pane_behind_its_wrapper(self):
        opened = self.open_pane('echo "conversation for $2 pid $3"')
        self.assertEqual(opened.read_text(), "conversation for %1 pid 502\n")
        self.assertTrue(opened.name.endswith("-claude-1.md"))

    def test_hands_over_what_is_on_screen_or_where_copy_mode_is_scrolled_to(self):
        opened = self.open_pane("echo text")
        self.assertEqual(Path(f"{opened}.view").read_text(), "on screen\n")
        opened = self.open_pane("echo text", scrolled="30")
        self.assertEqual(Path(f"{opened}.view").read_text(), "scrolled to\n")

    def test_a_failing_adapter_shows_the_screen_and_why(self):
        opened = self.open_pane('echo partial; echo "no messages yet" >&2; exit 1')
        self.assertEqual(
            opened.read_text(), "> claude adapter: no messages yet; showing the screen instead\n\nscreen text\n"
        )


@unittest.skipUnless(shutil.which("nvim"), "needs nvim")
class NvimTests(Scratch):
    """Real keys in a headless nvim, ending in :wq or :q!."""

    def edit(self, content, keys, view=None, copy='echo "$@" > "$COPIED.args"; cat > "$COPIED"', quit="wq"):
        page = self.root / "page.md"
        page.write_text(textwrap.dedent(content))
        tools = self.root / "bin"
        write_tool(tools, "tmux", copy + "\n")
        driver = self.root / "drive.lua"
        driver.write_text(
            f"""
            vim.o.wrap = false -- as the config has it
            vim.cmd.edit(vim.fn.fnameescape({json.dumps(str(page))}))
            require("core.markdown.user_comment").attach(0)
            dofile({json.dumps(str(ANNOTATE / "annotate.lua"))})
            print("wrap", vim.wo.wrap, "at the end", vim.fn.line(".") == vim.fn.line("$"), "row", vim.fn.line("."))
            for _, keys in ipairs(vim.json.decode({json.dumps(json.dumps(keys))})) do
                vim.api.nvim_feedkeys(vim.keycode(keys), "xt", false)
            end
            vim.api.nvim_feedkeys(vim.keycode({json.dumps(":" + quit + "<CR>")}), "xt", false)
            print("still open")
            """
        )
        env = dict(
            os.environ,
            PATH=f"{tools}:{os.environ['PATH']}",
            COPIED=str(self.root / "copied"),
            ANNOTATE_CLIENT="/dev/pts/8",
        )
        if view is not None:
            (self.root / "view").write_text(textwrap.dedent(view))
            env["ANNOTATE_VIEW"] = str(self.root / "view")
        result = run("nvim", "--headless", "--clean", "--cmd", f"set rtp^={REPO / 'nvim'}", "-l", driver, env=env)
        copied = self.root / "copied"
        return copied.read_text() if copied.exists() else None, result.stdout + result.stderr

    def test_wq_copies_only_commented_passages_and_the_message(self):
        copied, output = self.edit(
            """\
            ## Claude

            para one
            para two

            line three

            untouched
            """,
            # a selection made upwards, a line, then an edit above both
            ["4GVk\\mccheck both<Esc>", "6G\\mcwhy<Esc>", "ggOinserted above<Esc>", "Gimy message<Esc>"],
        )
        self.assertEqual(
            copied,
            "> para one\n"
            "> para two <!-- USER COMMENT resolved:[ ] check both -->\n"
            "\n"
            "> line three <!-- USER COMMENT resolved:[ ] why -->\n"
            "\n"
            "my message",
        )
        self.assertEqual((self.root / "copied.args").read_text(), "load-buffer -w -t /dev/pts/8 -\n")
        self.assertIn("wrap true at the end true", output)
        self.assertNotIn("still open", output)

    def test_comments_from_earlier_messages_are_not_sent_again(self):
        copied, _ = self.edit(
            """\
            > old passage <!-- USER COMMENT resolved:[ ] old -->

            new passage
            """,
            ["3G\\mcnew<Esc>", "ggOshifted<Esc>"],
        )
        self.assertEqual(copied, "> new passage <!-- USER COMMENT resolved:[ ] new -->")

    def test_a_block_comment_takes_the_paragraph_above_it(self):
        copied, _ = self.edit("before\n\nthe point\ngoes on\n\nnext\n", ["4G\\mCabout this<Esc>"])
        self.assertEqual(copied, "> the point\n> goes on\n>\n> <!-- USER COMMENT resolved:[ ] about this -->")

    def test_enter_inside_a_comment_keeps_all_of_it(self):
        copied, _ = self.edit("the point\n\nnext\n", ["gg\\mcone<CR>two<CR>three<Esc>"])
        self.assertEqual(copied, "> the point <!-- USER COMMENT resolved:[ ] one\n> two\n> three-->")  # vim drops the space

    def test_a_selection_stays_tied_to_its_own_comment(self):
        content = "one\ntwo\nthree\n\nnext\n"
        moved, _ = self.edit(content, ["ggVjj\\mcnote<Esc>", "3G0f<i<CR><Esc>"])
        self.assertEqual(moved, "> one\n> two\n> three \n> <!-- USER COMMENT resolved:[ ] note -->")
        undone, _ = self.edit(content, ["ggVjj\\mcnote<Esc>", "uu", "3G\\mconly this<Esc>"])
        self.assertEqual(undone, "> three <!-- USER COMMENT resolved:[ ] only this -->")

    def test_quitting_without_writing_copies_nothing(self):
        copied, output = self.edit("text\n", ["gg\\mcnote<Esc>"], quit="q!")
        self.assertIsNone(copied)
        self.assertIn("note -->", (self.root / "page.md").read_text(), "unsent work stays on disk")
        self.assertNotIn("still open", output)

    def test_wq_with_nothing_to_send_closes_and_leaves_the_clipboard_alone(self):
        copied, output = self.edit("text\n", [])
        self.assertIsNone(copied)
        self.assertNotIn("still open", output)

    def test_stays_open_when_the_copy_fails_or_the_marker_is_gone(self):
        _, output = self.edit("text\n", ["gg\\mcnote<Esc>"], copy="echo no terminal >&2; exit 1")
        self.assertIn("Not copied: no terminal", output)
        self.assertIn("still open", output)
        copied, output = self.edit("text\n", ["gg\\mcnote<Esc>", "3Gdd"])
        self.assertIsNone(copied)
        self.assertIn("marker line was changed", output)
        self.assertIn("still open", output)

    # 80 paragraphs; the screen shows three in the middle as Claude draws them:
    # wrapped, markup gone, a bullet in front, and a line that is everywhere.
    CONVERSATION = "\n\n".join(f"## Claude\n\nParagraph {n} talks about **item {n}** in some depth." for n in range(80))

    def test_opens_where_the_screen_was_scrolled_to(self):
        view = """\
            ⏺ Paragraph 40 talks about item 40 in
              some depth.
              Claude
            ⏺ Paragraph 41 talks about item 41 in some depth.
            ⏺ Paragraph 42 talks about item 42 in some depth.
            ✻ Worked for 2m
            """
        _, output = self.edit(self.CONVERSATION, [], view=view, quit="q!")
        self.assertIn("at the end false row 167", output)  # Paragraph 41: row 4n + 3
        self.assertFalse((self.root / "view").exists(), "the captured screen is not kept")

    def test_opens_at_the_end_when_the_screen_showed_the_end_or_nothing_known(self):
        for view in ("⏺ Paragraph 79 talks about item 79 in some depth.\n", "something else entirely here\n"):
            _, output = self.edit(self.CONVERSATION, [], view=view, quit="q!")
            self.assertIn("at the end true", output)

    def test_a_screen_line_found_twice_is_not_used(self):
        # Paragraph 42 is said again at the very end; taking that copy would
        # open at the end
        repeated = self.CONVERSATION + "\n\nParagraph 42 talks about **item 42** in some depth."
        view = "⏺ Paragraph 40 talks about item 40 in some depth.\n⏺ Paragraph 42 talks about item 42 in some depth.\n"
        _, output = self.edit(repeated, [], view=view, quit="q!")
        self.assertIn("at the end false row 163", output)  # Paragraph 40 alone

    def test_undo_stops_at_the_text_as_it_was_opened(self):
        copied, _ = self.edit("text\n", ["uuu", "Gihello<Esc>"])
        self.assertEqual(copied, "hello")


@unittest.skipUnless(shutil.which("nvim") and shutil.which("tmux"), "needs nvim and tmux")
class PopupTests(Scratch):
    """The key binding, the popup and the clipboard in a real tmux of its own,
    with two terminals attached. nvim runs without the person's plugins."""

    def setUp(self):
        super().setUp()
        (self.root / ".config").mkdir()
        (self.root / ".config/tmux").symlink_to(REPO / "tmux")
        attach = (
            "autocmd FileType markdown lua require('core.markdown.user_comment').attach(0)"  # as the config does
        )
        write_tool(
            self.root / "bin",
            "nvim",
            f"""exec {shutil.which("nvim")} --clean --cmd 'set rtp^={REPO / "nvim"}' --cmd "{attach}" "$@"\n""",
        )
        (self.root / "tmux.conf").write_text(
            "set -as terminal-features ',*:clipboard'\nset -g set-clipboard on\n"
            f"set -g default-shell {shutil.which('bash')}\n"
            "source-file ~/.config/tmux/annotate/annotate.conf\n"
        )
        env = {k: v for k, v in os.environ.items() if not k.startswith(("TMUX", "XDG_", "VIM", "NVIM"))}
        self.env = dict(env, HOME=str(self.root), TERM="xterm-256color", PATH=f"{self.root / 'bin'}:{env['PATH']}")
        self.tmux = ["tmux", "-S", str(self.root / "socket"), "-f", str(self.root / "tmux.conf")]
        run(*self.tmux, "new-session", "-d", "-s", "t", "echo pane text; exec cat", env=self.env)
        self.addCleanup(run, *self.tmux, "kill-server", env=self.env)
        self.here, self.elsewhere = self.terminal(), self.terminal()

    def terminal(self):
        terminal = Terminal([*self.tmux, "attach", "-t", "t"], self.env)
        self.addCleanup(lambda: terminal.master and terminal.close())
        terminal.pump(0.5)
        return terminal

    def wait(self, ready, what):
        deadline = time.monotonic() + 15
        while time.monotonic() < deadline:
            for terminal in (self.here, self.elsewhere):
                if terminal.master:
                    terminal.pump(0.05)
            if ready():
                return
        self.fail(f"timed out waiting for {what}")

    def open_popup(self):
        self.here.write(b"\x02e")
        self.wait(lambda: "your message below".encode() in self.here.output, "the popup")
        # the other terminal is now the one tmux saw used last
        self.elsewhere.write(b"x")
        self.elsewhere.pump(0.3)

    def copies(self, terminal):
        found = re.findall(rb"\x1b\]52;[^;]*;([A-Za-z0-9+/=]+)", bytes(terminal.output))
        return [base64.b64decode(data).decode() for data in found]

    def page(self):
        pages = list((self.root / ".cache/pane-annotate").glob("*.md"))
        return pages[0].read_text() if pages else ""

    def test_wq_copies_to_the_terminal_that_opened_the_popup(self):
        self.open_popup()
        self.here.write(b"gg\\mcnoted\x1b")
        self.here.pump(0.5)
        self.here.write(b'"+yy')
        self.wait(lambda: self.copies(self.here), "a yank to the clipboard")
        self.here.write(b"Gihello\x1b")
        self.here.pump(0.5)
        self.here.write(b":wq\r")
        line = "pane text <!-- USER COMMENT resolved:[ ] noted -->"
        self.wait(lambda: len(self.copies(self.here)) > 1, "the message")
        self.assertEqual(self.copies(self.here), [line + "\n", f"> {line}\n\nhello"])
        self.assertEqual(self.copies(self.elsewhere), [])

    def test_a_shell_pane_scrolled_up_in_copy_mode_opens_at_that_place(self):
        lines = 'for i in $(seq 1 400); do echo "this is output line number $i of a long run"; done; exec cat'
        run(*self.tmux, "respawn-pane", "-k", "-t", "t", lines, env=self.env)
        self.here.pump(1)
        run(*self.tmux, "copy-mode", "-t", "t", env=self.env)
        run(*self.tmux, "send-keys", "-t", "t", "-X", "history-top", env=self.env)
        run(*self.tmux, "send-keys", "-t", "t", "-N", "8", "-X", "halfpage-down", env=self.env)
        shown = run(*self.tmux, "capture-pane", "-p", "-t", "t", env=self.env).stdout
        self.here.pump(0.5)
        before = len(self.here.output)
        self.here.write(b"\x02e")
        self.wait(lambda: b"annotate" in self.here.output[before:], "the popup")
        self.here.pump(2)
        drawn = bytes(self.here.output[before:])
        numbers = [int(n) for n in re.findall(rb"line number (\d+) of", drawn)]
        self.assertTrue(numbers, drawn[-300:])
        self.assertLess(max(numbers), 300, "opened near the end instead")
        self.assertGreater(min(numbers), 60, "opened at the top instead")

    def test_a_dropped_connection_keeps_what_was_typed_and_leaves_the_pane_alone(self):
        self.open_popup()
        self.here.write(b"Gihalf a message\x1b")
        self.wait(lambda: "half a message" in self.page(), "the text on disk")
        self.here.close()
        self.here.master = None
        self.elsewhere.pump(1.5)
        mode = run(*self.tmux, "display", "-p", "-t", "t", "#{pane_in_mode}", env=self.env).stdout.strip()
        self.assertEqual(mode, "0", "tmux must not cover the pane with an error")
        self.assertIn("half a message", self.page())


if __name__ == "__main__":
    unittest.main()
