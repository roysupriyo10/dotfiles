#!/usr/bin/env bash
# Build the package in a throwaway Arch container, so none of the build tools are installed here.
# Leaves it in ~/.cache/sway-accordion and prints the command that installs it.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
out="${XDG_CACHE_HOME:-$HOME/.cache}/sway-accordion"
mkdir -p "$out"
docker run --rm --memory 2g --cpus 4 -v "$here:/recipe:ro" -v "$out:/out" -e OWNER="$(id -u):$(id -g)" archlinux:base-devel bash -euc '
  useradd -m build
  install -d -o build /work
  cp /recipe/PKGBUILD /recipe/accordion.* /recipe/*.install /work
  cd /work
  packages=$(. ./PKGBUILD; echo "${depends[@]} ${makedepends[@]}")
  pacman -Syu --noconfirm --needed noto-fonts $packages >/dev/null
  runuser -u build -- gpg -q --keyserver hkps://keyserver.ubuntu.com --recv-keys $(. ./PKGBUILD; echo "${validpgpkeys[@]}")
  runuser -u build -- makepkg --noconfirm
  install -o "${OWNER%:*}" -g "${OWNER#*:}" -m 644 ./*.pkg.tar.zst /out
'
echo "sudo pacman -U $out/$(cd "$out" && ls -t -- *.pkg.tar.zst | grep -v -- -debug- | head -1)"
