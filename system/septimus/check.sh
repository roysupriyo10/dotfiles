# septimus: what the install can't set. Sourced by check_hook_system.

bios=$(cat /sys/class/dmi/id/bios_version 2>/dev/null)
if [ "${bios##*.}" -ge 317 ] 2>/dev/null; then
  check_ok "BIOS $bios"
else
  check_bad "BIOS ${bios:-unknown}: update to 317 or newer (ASUS EZ Flash), then check VMD again"
fi

if [ -n "$(find /sys/bus/pci/drivers/vmd -maxdepth 1 -name '0000:*' 2>/dev/null)" ]; then
  check_ok "Intel VMD is on"
else
  check_bad "Intel VMD is off: BIOS > Advanced > VMD setup menu > Enabled (deep sleep needs it)"
fi

if awk 'NR > 1 && $1 !~ /zram/ { found = 1 } END { exit !found }' /proc/swaps; then
  check_ok "swap on disk, for hibernation"
else
  check_bad "no swap on disk: hibernation needs a swap file about the size of the RAM"
fi

if [ -f /etc/sway/config.d/displays.conf ]; then
  check_ok "monitor layout"
else
  check_bad "no monitor layout: open wdisplays, arrange, Apply and close it (once with each monitor)"
fi

arch_sway=$(pacman -Si sway 2>/dev/null | sed -n 's/^Version *: //p')
if ! pacman -Q sway-accordion >/dev/null 2>&1; then
  check_note "Arch's sway: build.sh in system/septimus/sway-accordion makes the one with the accordion"
elif [ "${arch_sway%-*}" = "$(pacman -Q sway-accordion | sed 's/.* //; s/-[^-]*$//')" ]; then
  check_ok "sway-accordion, as new as Arch's sway"
else
  check_bad "sway-accordion is older than Arch's sway ($arch_sway): set the versions in its PKGBUILD, then build.sh"
fi
