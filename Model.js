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

function fanOverrideIcon(name) { return name === "max" ? "󰘐" : "󰒓" }
function fanOverrideLabel(name) {
  if (name === "max") return "Max"
  if (name === "curve") return "Curve"
  return String(name || "")
}
function fanStateLabel(status) {
  var fan = (status || {}).fan || {}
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

function nextColor(hex) {
  var cur = normalizeHex(hex)
  for (var i = 0; i < PALETTE.length; i++)
    if (PALETTE[i].hex === cur) return PALETTE[clampIndex(i + 1, PALETTE.length)].hex
  return PALETTE[0].hex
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

// A schematic laptop keyboard: one array of key widths per row, in standard
// key units. Rows do not sum to the same width and do not need to -- each row
// is scaled to the full panel width when drawn, which keeps the picture honest
// enough to point at a zone without hard-coding pixel sizes.
var KEY_ROWS = [
  [1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1],
  [1,1,1,1,1,1,1,1,1,1,1,1,1,2, 1,1,1,1],
  [1.5,1,1,1,1,1,1,1,1,1,1,1,1,1, 1,1,1,1],
  [1.75,1,1,1,1,1,1,1,1,1,1,1,2.25, 1,1,1],
  [2.25,1,1,1,1,1,1,1,1,1,1,1.75, 1, 1,1,1],
  [1,1,1,1,6,1,1,1,1,1, 2,1]
]

// The four zones are vertical bands, so a key belongs to the band its centre
// falls in. Returns 0..3.
function zoneForKey(row, index) {
  var total = 0, i
  for (i = 0; i < row.length; i++) total += row[i]
  if (total <= 0) return 0
  var before = 0
  for (i = 0; i < index; i++) before += row[i]
  var centre = (before + row[index] / 2) / total
  var zone = Math.floor(centre * ZONE_COUNT)
  return Math.max(0, Math.min(ZONE_COUNT - 1, zone))
}

function rowUnits(row) {
  var total = 0
  for (var i = 0; i < row.length; i++) total += row[i]
  return total
}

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
  return String(fan.state) === "MAX" ? "󜑴" : "󰒐"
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
    normalizeHex: normalizeHex, nextColor: nextColor, colorName: colorName,
    parseZones: parseZones, parseBrightness: parseBrightness, swatchColor: swatchColor,
    KEY_ROWS: KEY_ROWS, zoneForKey: zoneForKey, rowUnits: rowUnits,
    GOVERNORS: GOVERNORS, parseGovernor: parseGovernor, governorLabel: governorLabel,
    barIcon: barIcon, barTooltip: barTooltip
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
    // Cycling wraps and lands on the palette, including from an unknown colour.
    assert.strictEqual(nextColor("FFFFFF"), "FF69B4")
    assert.strictEqual(nextColor("000000"), "FFFFFF")
    assert.strictEqual(nextColor("123456"), "FFFFFF")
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
    // The keyboard picture must cover all four zones on a full-width row, in
    // order, left to right -- otherwise clicking a key edits the wrong zone.
    KEY_ROWS.forEach(function(row, r) {
      assert.ok(rowUnits(row) > 0, "row " + r + " has width")
      var seen = row.map(function(_, i) { return zoneForKey(row, i) })
      for (var i = 1; i < seen.length; i++)
        assert.ok(seen[i] >= seen[i - 1], "row " + r + " zones must not go backwards")
      assert.strictEqual(seen[0], 0, "row " + r + " starts in zone 0")
      assert.strictEqual(seen[seen.length - 1], ZONE_COUNT - 1, "row " + r + " ends in zone 3")
    })
    console.log("Model.js selfcheck ok")
  }
}
