#!/usr/bin/env bash
# Privileged half of the install: DKMS module, udev rule, one-off permissions.
# Safe to call directly with sudo or pkexec, which is what the bar widget does.
#
# The group allowed to set zone colours is the first argument; with none, it is
# taken from whoever invoked us through sudo or pkexec, so the widget does not
# have to work it out.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ver="1.5.3"
pkg="hp-wmi-patched"
base="/usr/src/${pkg}-${ver}"

if [[ $EUID -ne 0 ]]; then
  echo "This half must run as root: sudo $0 [group]" >&2
  exit 1
fi

group="${1:-}"
if [[ -z $group ]]; then
  if [[ -n ${PKEXEC_UID:-} ]]; then
    group="$(id -gn "$PKEXEC_UID")"
  elif [[ -n ${SUDO_USER:-} ]]; then
    group="$(id -gn "$SUDO_USER")"
  fi
fi
if [[ -z $group ]] || ! getent group "$group" >/dev/null; then
  echo "Could not work out which group to grant; pass one: sudo $0 <group>" >&2
  exit 1
fi

# dkms stops being any package's dependency once the distro ships prebuilt
# kernel modules, so an orphan sweep takes it and nothing rebuilds this module
# on the next kernel. --asexplicit keeps it out of the next sweep.
if ! command -v dkms >/dev/null; then
  echo "==> dkms is missing, installing it"
  pacman -S --needed --noconfirm --asexplicit dkms
fi

src="/usr/src/${pkg}-1.5.2/hp-wmi.c"
if [[ ! -r $src ]]; then
  echo "Need $src (the unpatched $pkg 1.5.2 DKMS source) to graft onto." >&2
  exit 1
fi

echo "==> generating patched driver"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
python3 "$here/driver/graft.py" "$tmp/hp-wmi.c"

echo "==> building DKMS module $pkg/$ver (this is the slow step, ~30 s)"
install -d -m0755 "$base"
install -m0644 "$tmp/hp-wmi.c" "$here/driver/Makefile" "$here/driver/dkms.conf" "$base/"
dkms remove "$pkg/$ver" --all >/dev/null 2>&1 || true
# Older versions registered for the same kernel all build, and whichever lands
# last is the one left in /lib/modules: after one kernel upgrade that was the
# unpatched 1.5.1, so the keyboard silently lost rgb_zones. Unregister them.
for old_ver in $(dkms status -m "$pkg" 2>/dev/null |
                 sed -n "s|^$pkg/\([^,:]*\).*|\1|p" | grep -vx "$ver" | sort -u); do
  echo "==> unregistering stale $pkg/$old_ver"
  dkms remove "$pkg/$old_ver" --all >/dev/null 2>&1 || true
done
dkms add -m "$pkg" -v "$ver" >/dev/null
dkms build -m "$pkg" -v "$ver" >/dev/null
dkms install -m "$pkg" -v "$ver" >/dev/null

echo "==> installing udev rule (group: $group)"
sed "s/@GROUP@/$group/g" "$here/udev/99-omen-rgb.rules.in" \
  > /etc/udev/rules.d/99-omen-rgb.rules
udevadm control --reload

echo "==> reloading hp-wmi"
systemctl stop fancontrol.service omen-fan.service 2>/dev/null || true
rmmod hp_wmi 2>/dev/null || true
modprobe hp_wmi
systemctl start omen-fan.service fancontrol.service 2>/dev/null || true

# Fail loudly rather than finish "successfully" with no colour control: this is
# exactly what a kernel upgrade did silently once.
if [[ ! -d /sys/devices/platform/hp-wmi/rgb_zones ]]; then
  echo "rgb_zones did not appear, so the loaded hp_wmi is not the patched build." >&2
  echo "Installed: $(modinfo -n hp_wmi 2>/dev/null)" >&2
  exit 1
fi

# The uevent can fire before the driver has created rgb_zones, so apply once here.
chgrp "$group" /sys/devices/platform/hp-wmi/rgb_zones/zone0?
chmod g+w /sys/devices/platform/hp-wmi/rgb_zones/zone0?

echo "==> done"
