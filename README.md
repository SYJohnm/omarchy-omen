# omarchy-omen

Fan, four-zone keyboard RGB and CPU governor for HP OMEN laptops, in one
Omarchy bar widget — plus the kernel driver patch that makes the keyboard
lighting work at all.

![status](https://img.shields.io/badge/tested-OMEN%2015--ga0xxx%20(8F5C)-blue)

## Why this exists

Every published Linux driver for OMEN four-zone keyboard lighting (pelrun,
OmenLinux, nevetscar, arfelious) writes colours with HP WMI command `0x20009`,
**commandtype `0x03`** (`COLOR_SET`), into a 128-byte table with colours at
byte 25.

On this board that call **returns success and does nothing**. The table it
writes is a read-only mirror.

Windows does not use it either. Disassembling `OMENLighting.sys` — HP's own
kernel driver, which reaches the same WMI GUID
(`5FB7F034-2C63-45E9-BE91-3D44E2C707E4`) that `hp-wmi` uses — shows the colours
go out as **commandtype `0x0B`**, with a completely different layout.

That protocol is documented in [driver/PROTOCOL.md](driver/PROTOCOL.md) and
implemented here. As far as I can tell it has not been published before.

## What you get

- **`/sys/class/leds/hp::kbd_backlight`** — a standard LED class device.
  Omarchy's `omarchy-brightness-keyboard`, its `XF86KbdBrightnessUp/Down` and
  `XF86KbdLightOnOff` keybindings, its OSD, the hibernate hook and lock-screen
  blanking all start working, with no extra code. Before, they failed with
  *"No keyboard backlight device found"*.
- **`/sys/devices/platform/hp-wmi/rgb_zones/zone00..zone03`** — `RRGGBB` hex
  per zone.
- **An Omarchy bar widget** with fan mode and temperatures, a schematic
  keyboard, a colour picker, brightness steps, and the CPU governor. The
  keyboard is drawn without legends: each key is tinted with its zone's
  colour, so you can see which band you are editing. Click any key to pick its
  band — pointing at one key lights the whole band, because a zone is one
  light — then click a palette swatch or anywhere on the hue strip. Every
  colour is one click; nothing cycles.

  If colour control is not set up yet, the keyboard section says so and offers
  a button that runs the installer for you — through `pkexec` when a polkit
  agent is running, otherwise in a terminal where `sudo` can actually prompt.

## Install

```sh
omarchy plugin install https://github.com/SYJohnm/omarchy-omen.git --enable
```

That installs the widget. The lighting also needs the kernel driver, so run the
bundled installer once:

```sh
~/.config/omarchy/plugins/io.github.syjohnm.omen/install.sh
```

It grafts the patch onto your existing `hp-wmi-patched` 1.5.2 DKMS source,
installs it as 1.5.3, and drops the udev rule. It is idempotent.

The privileged half lives in `setup-root.sh`, which is what the widget's
**Enable colour control** button runs — `install.sh` itself refuses to run as
root, because it also copies files into `$HOME`.

Without the driver the widget still shows the fan and CPU sections; the
keyboard section hides itself.

### Requirements

- An HP OMEN with a four-zone keyboard (`keyboard_type` 1 or 2 via WMI GM `0x2b`).
- An existing `hp-wmi-patched` 1.5.2 DKMS source to patch, plus `dkms`,
  kernel headers and `python3`.
- `omen-fand` for the fan section, `brightnessctl` for brightness, and a
  `cpu-gov` sudo helper for the governor section. Each section hides itself if
  its backend is absent.

## Permissions

Brightness needs nothing: the LED class device is handled by
logind/`brightnessctl`.

Colours live in root-owned sysfs files, so the shipped udev rule makes
`rgb_zones/zone0*` group-writable by your login group. This grants exactly one
capability — changing keyboard colours — and runs **no root code on the
caller's behalf**, so unlike a `sudo` helper there is no privileged script to
invoke with hostile arguments.

If you would rather not have that, delete
`/etc/udev/rules.d/99-omen-rgb.rules`; brightness and the fan section keep
working and colours become a `sudo` job.

## After a kernel upgrade

Re-run `sudo ./setup-root.sh`. The module has to be rebuilt, and two things go
wrong on their own:

- Once the distro ships prebuilt kernel modules, nothing depends on `dkms`
  any more, so an orphan sweep removes it and no rebuild happens at all.
- Every registered version builds for the new kernel, and whichever is
  installed last is the one left in `/lib/modules`. After one upgrade that was
  the unpatched 1.5.1, so `rgb_zones` and the LED device just vanished while
  everything reported success.

`setup-root.sh` now reinstalls `dkms` as an explicit package, unregisters older
versions of its own module, and refuses to exit 0 if `rgb_zones` is absent.

## Known limits

- The driver caches the four colours, because `0x0B` has no readback and the
  `0x02` mirror goes stale. Fn+Space cycles firmware modes behind its back, so
  the cache can drift from what you see.
- Fn+F9 changes brightness in firmware, independently of the LED device.
- Effect modes (rainbow, audio wave) are not implemented. Commandtype `0x07`
  carries a single RGB colour and is the lead for them.
- Tested on exactly one machine: OMEN 15-ga0xxx, board 8F5C, HyperX edition.
  Other OMEN boards may well need `0x03` instead — this patch does not probe
  which one works.

## Checks

    ./check.sh

Parses `Panel.qml`, runs the `Model.js` self-check, and resolves every
`root.*` and `Model.*` name the panel uses against this file, the base `Panel`
type and `Model.js`'s exports. `qmlformat` alone accepts a call to a function
that no longer exists, which is how the fan buttons silently did nothing for
five commits.

Icon codepoints are written as numbers and asserted to fall inside the Nerd
Font's Material Design range, because a pasted glyph that the font does not
map just draws an empty box.

## Credits

Protocol recovered by disassembling HP's `OMENLighting.sys`. The USB HID
interface on these keyboards (`0c45:7d18`, usage page `0xFF90`) is a dead end:
a USBPcap capture of OMEN Gaming Hub changing colours shows zero packets on it.

MIT licensed.
