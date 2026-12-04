// Pure helpers for the OMEN widget (fan, keyboard RGB, CPU governor). Kept out
// of Panel.qml so they can be exercised with `node Model.js` (selfcheck at the
// bottom).

// ---------------------------------------------------------------- fan

// Modes omen-fand reads from /etc/omen-fan/mode: follow the curve, or full speed.
var FAN_OVERRIDES = ["curve", "max"]

function clampIndex(index, length) {
  if (length <= 0) return 0
  var i = index % length
  return i < 0 ? i + length : i
}

// /run/omen-fan/status.json is world-readable and rewritten every two seconds.
// A missing file or a torn read must degrade to null rather than throw, so the
// section hides itself instead of erroring out in the shell.
function parseFanStatus(raw) {
  var text = String(raw || "").trim()
  if (!text) return null
  try {
    var st = JSON.parse(text)
    return (st && typeof st === "object") ? st : null
  } catch (e) {
    return null
  }
}

// Nerd Font (JetBrainsMono) codepoints, written as numbers rather than pasted
// glyphs: a pasted one here was U+DC474, which the font does not map, so the
// bar drew an empty box in fan MAX mode and nothing said so.
var ICONS = { keyboard: 0xF030C, fan: 0xF0210,
              fanAuto: 0xF171D, fanMax: 0xF1474 }

function fanOverrideIcon(name) {
  return String.fromCodePoint(name === "max" ? ICONS.fanMax : ICONS.fanAuto)
}
function fanOverrideLabel(name) {
  if (name === "max") return "Max"
  if (name === "curve") return "Auto"
  return String(name || "")
}
function fanStateLabel(status) {
  var fan = (status || {}).fan || {}
  if (fan.state === "CURVE") return "Auto"
  if (fan.state === "MAX") return "Max"
  return fan.state ? String(fan.state) : "—"
}
function fanRpmLabel(status, fmt) {
  var f = typeof fmt === "function" ? fmt : function(v) { return String(v) }
  var fan = (status || {}).fan || {}
  var parts = []
  if (typeof fan.rpm1 === "number") parts.push(f(fan.rpm1, 0))
  if (typeof fan.rpm2 === "number") parts.push(f(fan.rpm2, 0))
  return parts.length === 0 ? "—" : parts.join(" / ") + " rpm"
}
function formatTemp(value, fmt) {
  var f = typeof fmt === "function" ? fmt : function(v) { return String(v) }
  return (typeof value === "number") ? (f(Math.round(value), 0) + "°C") : "n/a"
}
function fanCpuTemp(status, fmt) { return formatTemp(((status || {}).temps || {}).cpu, fmt) }
// The dGPU powers down when idle and reports null, rendered "n/a" not a fake 0.
function fanGpuTemp(status, fmt) { return formatTemp(((status || {}).temps || {}).dgpu, fmt) }

// ---------------------------------------------------------------- keyboard RGB

var ZONE_COUNT = 4

// Clicking a zone cycles this list. "Off" is last so it is never hit by accident.
var PALETTE = [
  { name: "White",  hex: "FFFFFF" },
  { name: "Rose",   hex: "FF69B4" },
  { name: "Red",    hex: "FF0000" },
  { name: "Orange", hex: "FF7700" },
  { name: "Green",  hex: "00FF00" },
  { name: "Cyan",   hex: "00FFFF" },
  { name: "Blue",   hex: "0346FF" },
  { name: "Purple", hex: "5000FF" },
  { name: "Off",    hex: "000000" }
]

var BRIGHTNESS_STEPS = [0, 25, 50, 75, 100]

// Accepts "ff69b4", "FF69B4\n", "#FF69B4"; anything else is null so a torn
// sysfs read can never be written back to the hardware as a colour.
function normalizeHex(value) {
  var s = String(value == null ? "" : value).trim().replace(/^#/, "").toUpperCase()
  return /^[0-9A-F]{6}$/.test(s) ? s : null
}

// Full-saturation hue from a 0..1 position along a spectrum strip, so any hue
// is one click away instead of several steps through the palette.
function hueHex(fraction) {
  var f = Math.max(0, Math.min(1, Number(fraction) || 0))
  var h = (f >= 1 ? 0 : f) * 6
  var sector = Math.floor(h)
  var rise = Math.round((h - sector) * 255)
  var fall = 255 - rise
  var rgb = [[255, rise, 0], [fall, 255, 0], [0, 255, rise],
             [0, fall, 255], [rise, 0, 255], [255, 0, fall]][sector]
  return rgb.map(function(v) {
    var t = v.toString(16).toUpperCase()
    return t.length < 2 ? "0" + t : t
  }).join("")
}

function colorName(hex) {
  var cur = normalizeHex(hex)
  for (var i = 0; i < PALETTE.length; i++)
    if (PALETTE[i].hex === cur) return PALETTE[i].name
  return cur ? "#" + cur : "—"
}

// The panel reads all four zones in one `cat`, so one line per zone, in order.
// A short or malformed read yields nulls rather than a partial write later.
function parseZones(raw) {
  var lines = String(raw || "").trim().split(/\s+/)
  var out = []
  for (var i = 0; i < ZONE_COUNT; i++) out.push(normalizeHex(lines[i]))
  return out
}

function parseBrightness(raw) {
  var n = parseInt(String(raw || "").trim(), 10)
  if (!isFinite(n)) return null
  return Math.max(0, Math.min(100, n))
}

// QML needs "#RRGGBB"; an unreadable zone shows as the bar foreground instead.
function swatchColor(hex) {
  var cur = normalizeHex(hex)
  return cur ? "#" + cur : "#444444"
}

// Physical keyboard map of an OMEN 15-ga0 (AZERTY, with numpad), read off a
// photo of the keyboard with one colour per zone. One entry per key:
// [legend, width in key units, zone], plus an optional 4th field `true`
// meaning "draw with no gap before this key".
//
// A zone boundary can fall in the middle of a key: the spacebar is lit green
// on its left half and blue on its right. Such a key is split into two
// entries, the second joined to the first, so it draws as one bar in two
// colours instead of pretending the boundary sits between two keys.
//
// The legend is never drawn -- the picture has no lettering -- it is only here
// so this table can be read and corrected by hand. To move a key to another
// band, change its zone number; nothing else depends on it.
//
// Zones, as measured on the hardware:
//   0  gaming block   A Z E R / Q S D F  (QWER/ASDF on a QWERTY unit)
//   1  left           esc..F5, the left half, and everything under it
//   2  centre         F6..F12 and the keys below them
//   3  right edge     backspace, enter, right shift, insert..power, numpad
var KEY_ROWS = [
  [["esc",1,1],["F1",1,1],["F2",1,1],["F3",1,1],["F4",1,1],["F5",1,1],
   ["F6",1,2],["F7",1,2],["F8",1,2],["F9",1,2],["F10",1,2],["F11",1,2],["F12",1,2],
   ["insert",1,3],["delete",1,3],["prtsc",1,3],["play",1,3],["calc",1,3],["power",1,3]],

  [["²",1,1],["1",1,1],["2",1,1],["3",1,1],["4",1,1],["5",1,1],
   ["6",1,2],["7",1,2],["8",1,2],["9",1,2],["0",1,2],[")",1,2],["=",1,2],
   ["backspace",2,3],["numlock",1,3],["num/",1,3],["num*",1,3]],

  [["tab",1.5,1],["A",1,0],["Z",1,0],["E",1,0],["R",1,0],["T",1,1],
   ["Y",1,2],["U",1,2],["I",1,2],["O",1,2],["P",1,2],["^",1,2],
   ["$",1,3],["num7",1,3],["num8",1,3],["num9",1,3],["num+",1,3]],

  [["capslock",1.75,1],["Q",1,0],["S",1,0],["D",1,0],["F",1,0],["G",1,1],
   ["H",1,2],["J",1,2],["K",1,2],["L",1,2],["M",1,2],["ù",1,2],
   ["enter",1.75,3],["num4",1,3],["num5",1,3],["num6",1,3]],

  [["lshift",1.5,1],["W",1,1],["X",1,1],["C",1,1],["V",1,1],["B",1,1],
   ["N",1,2],[",",1,2],[";",1,2],[":",1,2],["!",1,2],
   ["rshift",1.5,3],["up",1,3],["num1",1,3],["num2",1,3],["num3",1,3]],

  [["ctrl",1.25,1],["fn",1,1],["win",1,1],["alt",1.25,1],["omen",1,1],["space",2.5,1],["space",2.5,2,true],
   ["ralt",1,2],["menu",1,2],["rctrl",1,2],
   ["left",1,3],["down",1,3],["right",1,3],["num0",1.5,3],["num.",1,3]]
]

function rowUnits(row) {
  var total = 0
  for (var i = 0; i < row.length; i++) total += row[i][1]
  return total
}

function keyWidth(key) { return key[1] }
function keyZone(key) { return key[2] }
function keyJoined(key) { return key[3] === true }

// ---------------------------------------------------------------- CPU governor

var GOVERNORS = ["performance", "powersave"]

function parseGovernor(raw) {
  var s = String(raw || "").trim()
  return GOVERNORS.indexOf(s) >= 0 ? s : null
}

function governorLabel(name) {
  if (name === "performance") return "Performance"
  if (name === "powersave") return "Powersave"
  return "—"
}

// ---------------------------------------------------------------- bar

function barIcon(status) {
  var fan = (status || {}).fan || {}
  return String.fromCodePoint(String(fan.state) === "MAX" ? ICONS.fan : ICONS.keyboard)
}

function barTooltip(status, brightness, fmt) {
  var parts = []
  if (status) parts.push("Fan " + fanStateLabel(status) + " · " + fanRpmLabel(status, fmt))
  if (typeof brightness === "number") parts.push("Keyboard " + brightness + "%")
  return parts.join(" · ")
}

if (typeof module !== "undefined") {
  module.exports = {
    FAN_OVERRIDES: FAN_OVERRIDES, clampIndex: clampIndex, parseFanStatus: parseFanStatus,
    fanOverrideIcon: fanOverrideIcon, fanOverrideLabel: fanOverrideLabel,
    fanStateLabel: fanStateLabel, fanRpmLabel: fanRpmLabel, formatTemp: formatTemp,
    fanCpuTemp: fanCpuTemp, fanGpuTemp: fanGpuTemp,
    ZONE_COUNT: ZONE_COUNT, PALETTE: PALETTE, BRIGHTNESS_STEPS: BRIGHTNESS_STEPS,
    normalizeHex: normalizeHex, hueHex: hueHex, colorName: colorName,
    parseZones: parseZones, parseBrightness: parseBrightness, swatchColor: swatchColor,
    KEY_ROWS: KEY_ROWS, rowUnits: rowUnits, keyWidth: keyWidth, keyZone: keyZone, keyJoined: keyJoined,
    GOVERNORS: GOVERNORS, parseGovernor: parseGovernor, governorLabel: governorLabel,
    ICONS: ICONS, barIcon: barIcon, barTooltip: barTooltip
  }

  if (require.main === module) {
    var assert = require("assert")
    // Colour parsing must reject anything it cannot prove is a colour.
    assert.strictEqual(normalizeHex("ff69b4"), "FF69B4")
    assert.strictEqual(normalizeHex("#FF69B4\n"), "FF69B4")
    assert.strictEqual(normalizeHex("FF69B"), null)
    assert.strictEqual(normalizeHex("GGGGGG"), null)
    assert.strictEqual(normalizeHex(""), null)
    assert.strictEqual(normalizeHex(null), null)
    // The hue strip must hit the primaries exactly at the thirds, stay inside
    // the strip at both ends, and never emit a malformed colour.
    assert.strictEqual(hueHex(0), "FF0000")
    assert.strictEqual(hueHex(1 / 3), "00FF00")
    assert.strictEqual(hueHex(2 / 3), "0000FF")
    assert.strictEqual(hueHex(1), "FF0000")
    assert.strictEqual(hueHex(1 / 6), "FFFF00")
    assert.strictEqual(hueHex(-5), "FF0000")
    assert.strictEqual(hueHex(99), "FF0000")
    assert.strictEqual(hueHex("nonsense"), "FF0000")
    for (var t = 0; t <= 100; t++)
      assert.ok(normalizeHex(hueHex(t / 100)), "hue " + t + "% is a valid colour")
    assert.strictEqual(colorName("FF69B4"), "Rose")
    assert.strictEqual(colorName("123456"), "#123456")
    assert.strictEqual(colorName("zzz"), "—")
    // A short read gives nulls, never a half-filled zone list.
    assert.deepStrictEqual(parseZones("FF7700\nFF0C01\n5000FF\n0346FF"),
                           ["FF7700", "FF0C01", "5000FF", "0346FF"])
    assert.deepStrictEqual(parseZones("FF7700\nFF0C01"), ["FF7700", "FF0C01", null, null])
    assert.deepStrictEqual(parseZones(""), [null, null, null, null])
    assert.strictEqual(parseBrightness("90\n"), 90)
    assert.strictEqual(parseBrightness("250"), 100)
    assert.strictEqual(parseBrightness("-5"), 0)
    assert.strictEqual(parseBrightness("abc"), null)
    assert.strictEqual(swatchColor("FF0000"), "#FF0000")
    assert.strictEqual(swatchColor("nope"), "#444444")
    // Fan status must degrade, not throw.
    assert.strictEqual(parseFanStatus("{bad json"), null)
    assert.strictEqual(parseFanStatus(""), null)
    assert.strictEqual(parseFanStatus('{"fan":{"state":"MAX"}}').fan.state, "MAX")
    assert.strictEqual(fanStateLabel(null), "—")
    assert.strictEqual(fanRpmLabel({ fan: { rpm1: 2400, rpm2: 2400 } }), "2400 / 2400 rpm")
    assert.strictEqual(fanGpuTemp({ temps: { dgpu: null } }), "n/a")
    assert.strictEqual(parseGovernor("performance"), "performance")
    assert.strictEqual(parseGovernor("schedutil"), null)
    assert.strictEqual(clampIndex(-1, 4), 3)
    // Every key must declare a width and a real zone, and all four zones must
    // actually appear -- a typo in the table would silently orphan a zone.
    var seenZones = {}
    KEY_ROWS.forEach(function(row, r) {
      assert.ok(rowUnits(row) > 0, "row " + r + " has width")
      row.forEach(function(key, i) {
        assert.strictEqual(typeof key[0], "string", "row " + r + " key " + i + " has a name")
        assert.ok(keyWidth(key) > 0, "row " + r + " key " + i + " has positive width")
        var z = keyZone(key)
        assert.ok(Number.isInteger(z) && z >= 0 && z < ZONE_COUNT,
                  "row " + r + " key " + i + " (" + key[0] + ") has zone 0..3")
        seenZones[z] = true
        assert.ok(key[3] === undefined || key[3] === true,
                  "row " + r + " key " + i + " (" + key[0] + ") 4th field is true or absent")
      })
    })
    KEY_ROWS.forEach(function(row, r) {
      assert.ok(!keyJoined(row[0]), "row " + r + " cannot start with a joined key")
    })
    // The split spacebar must still add up to one spacebar.
    var space = KEY_ROWS[5].filter(function(k) { return k[0] === "space" })
    assert.strictEqual(space.length, 2, "spacebar is split in two")
    assert.strictEqual(keyWidth(space[0]) + keyWidth(space[1]), 5, "halves sum to 5u")
    assert.strictEqual(keyZone(space[0]), 1, "left half is the left zone")
    assert.strictEqual(keyZone(space[1]), 2, "right half is the centre zone")
    assert.ok(keyJoined(space[1]), "right half draws with no gap")

    // Every icon must land in the Nerd Font's Material Design range. The old
    // MAX icon sat outside it and drew a box, which no test would have caught.
    Object.keys(ICONS).forEach(function (k) {
      assert.ok(ICONS[k] >= 0xF0001 && ICONS[k] <= 0xF1AF0,
                k + " icon U+" + ICONS[k].toString(16).toUpperCase() + " is in the MDI range")
    })
    assert.strictEqual(barIcon({ fan: { state: "MAX" } }), String.fromCodePoint(ICONS.fan))
    assert.strictEqual(barIcon(null), String.fromCodePoint(ICONS.keyboard))
    assert.strictEqual(barIcon({}), String.fromCodePoint(ICONS.keyboard))
    assert.strictEqual(fanOverrideIcon("max"), String.fromCodePoint(ICONS.fanMax))
    assert.strictEqual(fanOverrideIcon("curve"), String.fromCodePoint(ICONS.fanAuto))
    // "curve" is omen-fan's own name for the mode; the UI calls it Auto, and
    // the button and the status line must not disagree about that.
    assert.strictEqual(fanOverrideLabel("curve"), "Auto")
    assert.strictEqual(fanStateLabel({ fan: { state: "CURVE" } }), "Auto")
    assert.strictEqual(fanOverrideLabel("max"), "Max")
    assert.strictEqual(fanStateLabel({ fan: { state: "MAX" } }), "Max")
    assert.strictEqual(fanStateLabel(null), "—")

    for (var z = 0; z < ZONE_COUNT; z++)
      assert.ok(seenZones[z], "zone " + z + " appears somewhere on the keyboard")
    console.log("Model.js selfcheck ok")
  }
}
