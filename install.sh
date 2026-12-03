#!/usr/bin/env bash
# Install the OMEN driver patch, the udev rule and the Omarchy plugin.
# Run as your normal user; it calls sudo only for the privileged half.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
plugins="${XDG_CONFIG_HOME:-$HOME/.config}/omarchy/plugins"
target="$plugins/io.github.syjohnm.omen"

if [[ $EUID -eq 0 ]]; then
  echo "Run this as your normal user; it will call sudo itself." >&2
  echo "To run only the privileged half: $here/setup-root.sh <group>" >&2
  exit 1
fi

sudo "$here/setup-root.sh" "$(id -gn)"

# Installed by `omarchy plugin install`, which clones this repo straight into
# the plugins folder, so copying is only needed when running from a git clone.
if [[ "$here" != "$target" ]]; then
  echo "==> installing plugin"
  install -d -m0755 "$target"
  install -m0644 "$here"/manifest.json "$here"/Model.js "$here"/Panel.qml "$target/"
fi

echo
echo "Done. Checks:"
echo "  LED   : $(ls -d /sys/class/leds/hp::kbd_backlight 2>/dev/null || echo MISSING)"
echo "  zones : $(ls /sys/devices/platform/hp-wmi/rgb_zones 2>/dev/null | tr '\n' ' ')"
echo "  write : $(test -w /sys/devices/platform/hp-wmi/rgb_zones/zone00 && echo yes || echo NO)"
