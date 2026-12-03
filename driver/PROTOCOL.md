# OMEN 15-ga0xxx (8F5C) — four-zone keyboard RGB on Linux

**Solved.** Colours and brightness work from Linux. The protocol is HP BIOS WMI
command `0x20009`, **commandtype `0x0B`** — not the `COLOR_SET` (`0x03`) that
every published OMEN driver uses, which this board accepts and silently ignores.

`graft.py` turns the installed `hp-wmi-patched` DKMS source into 1.5.3, which
exposes:

- `/sys/class/leds/hp::kbd_backlight` — standard LED class device, 0..100.
  Omarchy's `omarchy-brightness-keyboard`, its three keybindings
  (`XF86KbdBrightnessUp/Down`, `XF86KbdLightOnOff`), its OSD, hibernate hook and
  lock-screen blanking all work through this with no extra code.
- `/sys/devices/platform/hp-wmi/rgb_zones/zone00..zone03` — `RRGGBB` hex per zone.

Install: `python3 graft.py hp-wmi.c && sudo dkms add/build/install -m hp-wmi-patched -v 1.5.3`.

## The protocol

Buffer is the usual HP `bios_args`: signature `"SECU"`, command `0x20009`,
commandtype, datasize `0x80`, then 128 bytes of data. Output size 128
(WMI method id 3).

Commandtype `0x0B`, colour write:

| byte | value |
|---|---|
| 0 | `0x01` (apply/profile selector; a second code path uses `0x00`) |
| 1-2 | `0x00` |
| 3 | `0xFF` |
| 4-5 | `0x00` |
| 6 | `0x04` — zone count |
| 7-9 | zone 0 R,G,B |
| 10-12 | zone 1 R,G,B |
| 13-15 | zone 2 R,G,B |
| 16-18 | zone 3 R,G,B |
| 19-127 | `0x00` |

Commandtype `0x07` carries a single RGB colour (`00 00 00 01 00 RR GG BB`,
rest zero) — an effect/mode colour. Not used by this driver.

There is no hardware brightness level and no readback for `0x0B`, so the driver
caches the four colours and dims by scaling them on the way out.

## How this was found

Published drivers (pelrun, OmenLinux, nevetscar, arfelious) all use `0x03` with
a 128-byte table holding colours from byte 25. On this board `COLOR_GET` (`0x02`)
reads that table fine, but `0x03` returns success and does nothing — confirmed
visually across every datasize/outsize combination.

Dead ends ruled out with evidence, in order:

- **USB HID interface 3** (`0c45:7d18`, usage page `0xFF90`, EP `0x04` OUT).
  Looked like the obvious culprit: vendor collection, no kernel driver.
  A USBPcap capture under Windows while OMEN Gaming Hub changed the colours
  showed **zero packets** on that endpoint and zero control transfers to the
  device. The interface is vestigial. (Report descriptor: 31 bytes, no report
  ID; `SET_REPORT` stalls for both output and feature; the interrupt endpoint
  accepts exactly one packet per USB reset and never drains.)
- **`BRIGHT_SET` (`0x05`)** — inert across all 256 values, read frozen at `0xE4`.
- **EC RAM via `ec_sys`** — this DSDT declares no EmbeddedControl region at all.
- **`BL01`-`BL16`, `RGBC` in the DSDT** — GNVS BIOS variables (display brightness
  table and a config flag), not control registers.

The answer came from disassembling `OMENLighting.sys` (the Windows kernel
driver, `IoWMIExecuteMethod` on GUID `5FB7F034-2C63-45E9-BE91-3D44E2C707E4`,
the same GUID `hp-wmi` uses). Five call sites build `bios_args` in `PAGE`;
the two at file offsets `0x3878`/`0x3C6C` build the `0x0B` colour write, with a
four-iteration loop stepping the source by 4 and the destination by 3.

## Known limits

- The driver's colour cache can drift from the hardware, because Fn+Space cycles
  firmware modes behind its back and nothing reads `0x0B` state back.
- Fn+F9 changes brightness in firmware, independently of the LED device.
- Effect modes (rainbow, audio wave) are not implemented; `0x07` is the lead.
