#!/usr/bin/env bash
# Install the OMEN driver patch, the udev rule and the Omarchy plugin.
# Run as your normal user; it calls sudo only for the system parts.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ver="1.5.3"
pkg="hp-wmi-patched"
base="/usr/src/${pkg}-${ver}"
plugins="${XDG_CONFIG_HOME:-$HOME/.config}/omarchy/plugins"
group="$(id -gn)"

if [[ $EUID -eq 0 ]]; then
  echo "Run this as your normal user, not root (it needs your group and \$HOME)." >&2
  exit 1
fi

# The patch is generated from whatever hp-wmi source DKMS already has, so this
# refuses rather than guessing if the base package is missing.
src="/usr/src/${pkg}-1.5.2/hp-wmi.c"
if [[ ! -r $src ]]; then
  echo "Need $src (the unpatched $pkg 1.5.2 DKMS source) to graft onto." >&2
  exit 1
fi

echo "==> generating patched driver"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
python3 "$here/driver/graft.py" "$tmp/hp-wmi.c"

echo "==> installing DKMS module $pkg/$ver"
sudo install -d -m0755 "$base"
sudo install -m0644 "$tmp/hp-wmi.c" "$here/driver/Makefile" "$here/driver/dkms.conf" "$base/"
sudo dkms remove "$pkg/$ver" --all >/dev/null 2>&1 || true
sudo dkms add -m "$pkg" -v "$ver"
sudo dkms build -m "$pkg" -v "$ver"
sudo dkms install -m "$pkg" -v "$ver"

echo "==> installing udev rule (group: $group)"
sed "s/@GROUP@/$group/g" "$here/udev/99-omen-rgb.rules.in" \
  | sudo tee /etc/udev/rules.d/99-omen-rgb.rules >/dev/null
sudo udevadm control --reload

echo "==> reloading hp-wmi"
sudo systemctl stop fancontrol.service omen-fan.service 2>/dev/null || true
sudo rmmod hp_wmi 2>/dev/null || true
sudo modprobe hp_wmi
sudo systemctl start omen-fan.service fancontrol.service 2>/dev/null || true

# The uevent can fire before the driver creates rgb_zones, so apply once here too.
if [[ -d /sys/devices/platform/hp-wmi/rgb_zones ]]; then
  sudo chgrp "$group" /sys/devices/platform/hp-wmi/rgb_zones/zone0?
  sudo chmod g+w /sys/devices/platform/hp-wmi/rgb_zones/zone0?
fi

echo "==> installing plugin"
install -d -m0755 "$plugins/io.github.syjohnm.omen"
install -m0644 "$here"/plugin/io.github.syjohnm.omen/* "$plugins/io.github.syjohnm.omen/"

echo
echo "Done. Checks:"
echo "  LED   : $(ls -d /sys/class/leds/hp::kbd_backlight 2>/dev/null || echo MISSING)"
echo "  zones : $(ls /sys/devices/platform/hp-wmi/rgb_zones 2>/dev/null | tr '\n' ' ')"
echo "  plugin: $plugins/io.github.syjohnm.omen"
echo "Add the OMEN widget to your bar in Omarchy's settings."
