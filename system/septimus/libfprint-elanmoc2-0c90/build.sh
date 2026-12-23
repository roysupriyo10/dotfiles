#!/usr/bin/env bash
# Build the package in a throwaway Arch container, so none of the build tools are installed here.
# Leaves it in ~/.cache/libfprint-elanmoc2-0c90 and prints the command that installs it.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
out="${XDG_CACHE_HOME:-$HOME/.cache}/libfprint-elanmoc2-0c90"
mkdir -p "$out"
docker run --rm -v "$here:/recipe:ro" -v "$out:/out" -e OWNER="$(id -u):$(id -g)" archlinux:base-devel bash -euc '
  pacman -Syu --noconfirm --needed git glib2-devel gobject-introspection meson systemd libgudev libgusb openssl pixman >/dev/null
  useradd -m build
  install -d -o build /work
  cp /recipe/PKGBUILD /recipe/*.patch /work
  cd /work
  key=$(sed -n "s/^validpgpkeys=(\([0-9A-F]*\)).*/\1/p" PKGBUILD)
  runuser -u build -- gpg -q --keyserver hkps://keyserver.ubuntu.com --recv-keys "$key"
  runuser -u build -- makepkg --noconfirm
  install -o "${OWNER%:*}" -g "${OWNER#*:}" -m 644 ./*.pkg.tar.zst /out
'
echo "sudo pacman -U $out/$(cd "$out" && ls -t -- *.pkg.tar.zst | grep -v -- -debug- | head -1)"
