import QtQuick
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

Panel {
  id: root
  moduleName: "io.github.syjohnm.omen"
  ipcTarget: "io.github.syjohnm.omen"

  readonly property string ledPath: "/sys/class/leds/hp::kbd_backlight"
  readonly property string zonePath: "/sys/devices/platform/hp-wmi/rgb_zones"

  property var fanStatus: null
  property var zones: [null, null, null, null]
  property int brightness: -1
  property string governor: ""
  property bool rgbWritable: false
  property bool polkitAgent: false
  // Hover is a zone-level idea, not a key-level one: a zone is one light, and
  // pointing at any of its keys must light the whole band.
  property int hoverZone: -1
  // Clicking a key picks the band to edit; the colour then comes from the
  // palette or the hue strip, so no colour costs more than one click.
  property int selectedZone: 0
  property bool setupRunning: false
  property string setupStatus: ""

  // install.sh ships beside this file, both from a git clone and from
  // `omarchy plugin install`, which clones the repo into the plugin folder.
  readonly property string pluginDir:
    String(Qt.resolvedUrl(".")).replace(/^file:\/\//, "").replace(/\/$/, "")
  property int cursor: 0
  property bool cursorActive: false

  readonly property bool fanAvailable: !!root.fanStatus
  readonly property bool rgbAvailable: root.brightness >= 0
  readonly property bool govAvailable: root.governor !== ""
  readonly property string fanOverride: String(root.fanStatus ? (root.fanStatus.override || "") : "")

  // The widget is useful if any one subsystem answers, so a machine without
  // omen-fand still gets the keyboard controls.
  readonly property bool anyAvailable: fanAvailable || rgbAvailable || govAvailable

  // One flat cursor list across the three sections, so arrow keys walk the
  // whole panel instead of being trapped in one row.
  readonly property int zoneBase: Model.FAN_OVERRIDES.length
  readonly property int paletteBase: zoneBase + Model.ZONE_COUNT
  readonly property int brightBase: paletteBase + Model.PALETTE.length
  readonly property int govBase: brightBase + Model.BRIGHTNESS_STEPS.length
  readonly property int actionCount: govBase + Model.GOVERNORS.length

  function reading(value, decimals) { return Commons.I18n.formatNumber(value, decimals) }

  function refresh() {
    if (!fanProc.running) fanProc.running = true
    if (!zoneProc.running) zoneProc.running = true
    if (!brightProc.running) brightProc.running = true
    if (!govProc.running) govProc.running = true
    if (!writableProc.running) writableProc.running = true
    if (!agentProc.running) agentProc.running = true
  }

  // pkexec needs a polkit agent; a stock Omarchy runs none, and then it fails
  // with no window at all. With an agent we run it ourselves and can report
  // progress; without one we hand over to a terminal, where sudo can prompt
  // but the output is no longer ours to show.
  function runSetup() {
    if (root.setupRunning) return
    // The privileged half only. install.sh refuses to run as root, because it
    // also copies the plugin into $HOME; calling that one under sudo would
    // exit immediately and close the terminal before anything was read.
    var script = root.pluginDir + "/setup-root.sh"
    root.setupRunning = true
    if (root.polkitAgent) {
      root.setupStatus = "Authorising\u2026"
      setupProc.command = ["pkexec", script]
    } else {
      root.setupStatus = "Continue in the terminal window."
      // Hold the window open, or a failure vanishes before it can be read.
      var inner = 'sudo "' + script + '" || echo "*** setup failed ***"; ' +
                  'echo; read -r -p "Press enter to close..." _'
      setupProc.command = ["sh", "-c", 'exec "${TERMINAL:-foot}" -e sh -c "$1"',
                           "sh", inner]
    }
    setupProc.running = true
  }

  function setFanOverride(mode) {
    if (!mode || actionProc.running) return
    // The mode file belongs to the user's group; omen-fand reads it next poll.
    actionProc.command = ["sh", "-c", "echo \"$1\" > /etc/omen-fan/mode", "sh", mode]
    actionProc.running = true
  }

  function selectZone(index) { root.selectedZone = index }

  // Writable thanks to the udev rule shipped with this plugin; no root code runs.
  function setZoneColor(index, hex) {
    if (actionProc.running) return
    if (!root.rgbWritable) { runSetup(); return }
    actionProc.command = ["sh", "-c", "echo \"$1\" > \"$2/zone0$3\"", "sh",
                          hex, root.zonePath, String(index)]
    actionProc.running = true
  }

  function setBrightness(value) {
    if (actionProc.running) return
    // max_brightness is 100, so the raw value is also the percentage.
    actionProc.command = ["brightnessctl", "-d", "hp::kbd_backlight", "-q",
                          "set", String(value)]
    actionProc.running = true
  }

  function setGovernor(mode) {
    if (!mode || actionProc.running) return
    // Passwordless root helper with the two modes whitelisted in sudoers.
    actionProc.command = ["sudo", "-n", "cpu-gov", mode]
    actionProc.running = true
  }

  function selectByDelta(delta) { cursor = Model.clampIndex(cursor + delta, actionCount) }

  function activateSelected() {
    if (cursor >= govBase)
      setGovernor(Model.GOVERNORS[cursor - govBase])
    else if (cursor >= brightBase)
      setBrightness(Model.BRIGHTNESS_STEPS[cursor - brightBase])
    else if (cursor >= paletteBase)
      setZoneColor(root.selectedZone, Model.PALETTE[cursor - paletteBase].hex)
    else if (cursor >= zoneBase)
      selectZone(cursor - zoneBase)
    else
      setFanOverride(Model.FAN_OVERRIDES[cursor])
  }

  onOpenedChanged: {
    if (opened) { refresh(); cursor = 0; cursorActive = false; hoverZone = -1 }
  }
  onAnyAvailableChanged: if (!anyAvailable) close()

  visible: anyAvailable
  implicitWidth: anyAvailable ? button.implicitWidth : 0
  implicitHeight: anyAvailable ? button.implicitHeight : 0

  Process {
    id: fanProc
    command: ["cat", "/run/omen-fan/status.json"]
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: root.fanStatus = Model.parseFanStatus(text) }
  }

  Process {
    id: zoneProc
    command: ["sh", "-c", "cat " + root.zonePath + "/zone00 " + root.zonePath + "/zone01 "
              + root.zonePath + "/zone02 " + root.zonePath + "/zone03 2>/dev/null"]
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: root.zones = Model.parseZones(text) }
  }

  Process {
    id: brightProc
    command: ["sh", "-c", "cat " + root.ledPath + "/brightness 2>/dev/null"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var b = Model.parseBrightness(text)
        root.brightness = (b === null) ? -1 : b
      }
    }
  }

  Process {
    id: govProc
    command: ["cat", "/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.governor = Model.parseGovernor(text) || ""
    }
  }

  Process {
    id: writableProc
    command: ["sh", "-c", "test -w " + root.zonePath + "/zone00 && echo yes || echo no"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.rgbWritable = (String(text).trim() === "yes")
    }
  }

  Process {
    id: agentProc
    command: ["sh", "-c", "pgrep -f 'polkit.*[aA]gent' >/dev/null 2>&1 && echo yes || echo no"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.polkitAgent = (String(text).trim() === "yes")
    }
  }

  // install.sh prints one "==> step" line per stage, so the last line read is
  // a usable progress report for a build that takes about half a minute.
  Process {
    id: setupProc
    stdout: SplitParser { onRead: function(line) { if (line.trim()) root.setupStatus = line.trim() } }
    stderr: SplitParser { onRead: function(line) { if (line.trim()) root.setupStatus = line.trim() } }
    onExited: function(code) {
      root.setupRunning = false
      if (code === 0)
        root.setupStatus = root.polkitAgent ? "Setup finished." : "Terminal closed \u2014 rechecking\u2026"
      else if (code === 126 || code === 127)
        root.setupStatus = "Could not start the setup (no polkit agent?)."
      else
        root.setupStatus = "Setup failed (exit " + code + ")."
      root.refresh()
    }
  }

  Process {
    id: actionProc
    onExited: settleTimer.restart()
  }

  // Give the daemon and the EC a moment before trusting a fresh read.
  Timer { id: settleTimer; interval: 700; repeat: false; onTriggered: root.refresh() }

  Timer {
    interval: root.opened ? 2000 : 10000
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: root.refresh()
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: Model.barIcon(root.fanStatus)
    tooltipText: Model.barTooltip(root.fanStatus, root.brightness >= 0 ? root.brightness : null,
                                  Commons.I18n.formatNumber)
    onPressed: root.toggle()
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened && root.anyAvailable
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Style.space(340))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight)

    content: PanelKeyCatcher {
      anchors.fill: parent
      implicitHeight: column.implicitHeight
      onMoveRequested: function(dx, dy) {
        if (!root.cursorActive) { root.cursorActive = true; return }
        root.selectByDelta(dx !== 0 ? dx : dy)
      }
      onActivateRequested: if (root.cursorActive) root.activateSelected()
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }

      Column {
        id: column
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        spacing: Style.space(14)

        // ---------------------------------------------------------- fan
        PanelSectionHeader {
          visible: root.fanAvailable
          text: "FAN CONTROL"
          foreground: root.bar.foreground
          fontFamily: root.bar.fontFamily
        }

        Row {
          id: fanRow
          visible: root.fanAvailable
          width: parent.width
          spacing: Style.space(6)
          readonly property real cellWidth:
            (width - spacing * (Model.FAN_OVERRIDES.length - 1)) / Model.FAN_OVERRIDES.length

          Repeater {
            model: Model.FAN_OVERRIDES
            Button {
              required property var modelData
              required property int index
              width: fanRow.cellWidth
              iconText: Model.fanOverrideIcon(String(modelData))
              iconSize: Style.font.title
              text: Model.fanOverrideLabel(String(modelData))
              fontSize: Style.font.bodySmall
              foreground: root.bar.foreground
              fontFamily: root.bar.fontFamily
              horizontalPadding: Style.spacing.controlPaddingX
              verticalPadding: Style.spacing.controlPaddingY + Style.space(2)
              bordered: true
              active: root.fanOverride === modelData
              hasCursor: root.cursorActive && root.cursor === index
              onClicked: root.setFanOverride(modelData)
              onHovered: function(h) { if (h) { root.cursorActive = true; root.cursor = index } }
            }
          }
        }

        Row {
          visible: root.fanAvailable
          width: parent.width
          spacing: Style.space(20)
          Column {
            width: (parent.width - parent.spacing) / 2
            spacing: Style.spacing.labelGap
            InfoPair { label: "Fan"; value: Model.fanStateLabel(root.fanStatus) }
            InfoPair { label: "Speed"; value: Model.fanRpmLabel(root.fanStatus, Commons.I18n.formatNumber) }
          }
          Column {
            width: (parent.width - parent.spacing) / 2
            spacing: Style.spacing.labelGap
            InfoPair { label: "CPU"; value: Model.fanCpuTemp(root.fanStatus, Commons.I18n.formatNumber) }
            InfoPair { label: "GPU"; value: Model.fanGpuTemp(root.fanStatus, Commons.I18n.formatNumber) }
          }
        }

        PanelSeparator { visible: root.fanAvailable && root.rgbAvailable; foreground: root.bar.foreground }

        // ---------------------------------------------------------- keyboard
        PanelSectionHeader {
          visible: root.rgbAvailable
          text: "KEYBOARD"
          foreground: root.bar.foreground
          fontFamily: root.bar.fontFamily
        }

        // Schematic keyboard, no legends: the four colour bands are shown where
        // they actually sit on the hardware, so you can see which one you edit.
        Column {
          id: keyboard
          visible: root.rgbAvailable
          width: parent.width
          spacing: Style.space(3)

          Repeater {
            model: Model.KEY_ROWS

            Row {
              id: keyRow
              required property var modelData
              width: keyboard.width
              spacing: 0
              // The gap lives inside each key's own cell rather than between
              // cells, so a key can be drawn flush against the previous one.
              readonly property real gap: Style.space(3)
              readonly property real unitWidth: width / Model.rowUnits(modelData)

              Repeater {
                model: keyRow.modelData

                Item {
                  id: cell
                  required property var modelData
                  required property int index
                  readonly property int zone: Model.keyZone(modelData)
                  readonly property bool picked:
                    root.cursorActive && root.cursor === root.zoneBase + zone
                  readonly property bool lit: root.hoverZone === zone || picked
                  readonly property bool chosen: root.selectedZone === zone

                  width: keyRow.unitWidth * Model.keyWidth(modelData)
                  height: Style.space(14)

                  Rectangle {
                    anchors.fill: parent
                    anchors.leftMargin:
                      (cell.index === 0 || Model.keyJoined(cell.modelData)) ? 0 : keyRow.gap
                    radius: Style.space(2)
                    color: Model.swatchColor(root.zones[cell.zone])
                    // Outline only the active band, so an idle keyboard reads
                    // as four colour fields rather than a grid of buttons.
                    border.width: cell.chosen ? 2 : (cell.lit ? 1 : 0)
                    border.color: root.bar.foreground
                    opacity: cell.lit ? 1.0 : (cell.chosen ? 0.95 : 0.78)
                    Behavior on opacity { NumberAnimation { duration: 90 } }

                    MouseArea {
                      anchors.fill: parent
                      hoverEnabled: true
                      onEntered: {
                        root.cursorActive = true
                        root.cursor = root.zoneBase + cell.zone
                        root.hoverZone = cell.zone
                      }
                      // Moving to another key of the same band re-enters before
                      // this clears, so the band does not flicker.
                      onExited: if (root.hoverZone === cell.zone) root.hoverZone = -1
                      onClicked: root.selectZone(cell.zone)
                    }
                  }
                }
              }
            }
          }
        }

        Text {
          visible: root.rgbAvailable && (!root.rgbWritable || root.setupRunning
                                         || root.setupStatus !== "")
          width: parent.width
          wrapMode: Text.WordWrap
          textFormat: Text.PlainText
          text: root.setupStatus !== ""
                ? root.setupStatus
                : "Colours need a one-time setup (kernel driver + udev rule). "
                  + "Brightness already works."
          color: root.bar.foreground
          opacity: root.setupRunning ? 0.9 : 0.6
          font.family: root.bar.fontFamily
          font.pixelSize: Style.font.bodySmall
        }

        Button {
          visible: root.rgbAvailable && !root.rgbWritable
          enabled: !root.setupRunning
          opacity: root.setupRunning ? 0.5 : 1.0
          width: parent.width
          text: root.setupRunning
                ? "Setting up\u2026 (builds the driver, ~30 s)"
                : "Enable colour control\u2026"
          fontSize: Style.font.bodySmall
          foreground: root.bar.foreground
          fontFamily: root.bar.fontFamily
          horizontalPadding: Style.spacing.controlPaddingX
          verticalPadding: Style.spacing.controlPaddingY
          bordered: true
          onClicked: root.runSetup()
        }

        InfoPair {
          visible: root.rgbAvailable
          label: "Editing zone " + (root.selectedZone + 1)
          value: Model.colorName(root.zones[root.selectedZone])
        }

        Row {
          id: paletteRow
          visible: root.rgbAvailable
          width: parent.width
          spacing: Style.space(4)
          readonly property real cellWidth:
            (width - spacing * (Model.PALETTE.length - 1)) / Model.PALETTE.length

          Repeater {
            model: Model.PALETTE

            Rectangle {
              id: swatch
              required property var modelData
              required property int index
              readonly property bool onCursor:
                root.cursorActive && root.cursor === root.paletteBase + index

              width: paletteRow.cellWidth
              height: Style.space(18)
              radius: Style.space(3)
              color: "#" + modelData.hex
              border.width: onCursor ? 2 : 1
              border.color: root.bar.foreground
              opacity: swatchArea.containsMouse || onCursor ? 1.0 : 0.85

              MouseArea {
                id: swatchArea
                anchors.fill: parent
                hoverEnabled: true
                onEntered: {
                  root.cursorActive = true
                  root.cursor = root.paletteBase + swatch.index
                }
                onClicked: root.setZoneColor(root.selectedZone, swatch.modelData.hex)
              }
            }
          }
        }

        // Anything the palette does not cover: click the spectrum for that hue.
        Rectangle {
          id: hueStrip
          visible: root.rgbAvailable
          width: parent.width
          height: Style.space(14)
          radius: Style.space(3)
          border.width: 1
          border.color: root.bar.foreground
          opacity: 0.9
          gradient: Gradient {
            orientation: Gradient.Horizontal
            GradientStop { position: 0.0000; color: "#FF0000" }
            GradientStop { position: 0.1667; color: "#FFFF00" }
            GradientStop { position: 0.3333; color: "#00FF00" }
            GradientStop { position: 0.5000; color: "#00FFFF" }
            GradientStop { position: 0.6667; color: "#0000FF" }
            GradientStop { position: 0.8333; color: "#FF00FF" }
            GradientStop { position: 1.0000; color: "#FF0000" }
          }

          MouseArea {
            anchors.fill: parent
            onClicked: function (mouse) {
              root.setZoneColor(root.selectedZone, Model.hueHex(mouse.x / hueStrip.width))
            }
          }
        }

        Row {
          id: brightRow
          visible: root.rgbAvailable
          width: parent.width
          spacing: Style.space(6)
          readonly property real cellWidth:
            (width - spacing * (Model.BRIGHTNESS_STEPS.length - 1)) / Model.BRIGHTNESS_STEPS.length

          Repeater {
            model: Model.BRIGHTNESS_STEPS
            Button {
              required property var modelData
              required property int index
              width: brightRow.cellWidth
              text: String(modelData) + "%"
              fontSize: Style.font.bodySmall
              foreground: root.bar.foreground
              fontFamily: root.bar.fontFamily
              horizontalPadding: Style.spacing.controlPaddingX
              verticalPadding: Style.spacing.controlPaddingY
              bordered: true
              active: root.brightness === modelData
              hasCursor: root.cursorActive && root.cursor === root.brightBase + index
              onClicked: root.setBrightness(modelData)
              onHovered: function(h) { if (h) { root.cursorActive = true; root.cursor = root.brightBase + index } }
            }
          }
        }

        PanelSeparator { visible: root.rgbAvailable && root.govAvailable; foreground: root.bar.foreground }

        // ---------------------------------------------------------- governor
        PanelSectionHeader {
          visible: root.govAvailable
          text: "CPU GOVERNOR"
          foreground: root.bar.foreground
          fontFamily: root.bar.fontFamily
        }

        Row {
          id: govRow
          visible: root.govAvailable
          width: parent.width
          spacing: Style.space(6)
          readonly property real cellWidth:
            (width - spacing * (Model.GOVERNORS.length - 1)) / Model.GOVERNORS.length

          Repeater {
            model: Model.GOVERNORS
            Button {
              required property var modelData
              required property int index
              width: govRow.cellWidth
              text: Model.governorLabel(String(modelData))
              fontSize: Style.font.bodySmall
              foreground: root.bar.foreground
              fontFamily: root.bar.fontFamily
              horizontalPadding: Style.spacing.controlPaddingX
              verticalPadding: Style.spacing.controlPaddingY
              bordered: true
              active: root.governor === modelData
              hasCursor: root.cursorActive && root.cursor === root.govBase + index
              onClicked: root.setGovernor(modelData)
              onHovered: function(h) { if (h) { root.cursorActive = true; root.cursor = root.govBase + index } }
            }
          }
        }
      }
    }
  }

  component InfoPair: Row {
    property string label: ""
    property string value: ""
    width: parent.width
    spacing: Style.space(8)
    InfoLabel { text: label }
    Item {
      width: Math.max(0, parent.width - parent.children[0].implicitWidth
                         - parent.children[2].implicitWidth - parent.spacing * 2)
      height: 1
    }
    InfoValue { text: value }
  }

  component InfoLabel: Text {
    textFormat: Text.PlainText
    color: root.bar.foreground
    opacity: 0.6
    font.family: root.bar.fontFamily
    font.pixelSize: Style.font.bodySmall
  }

  component InfoValue: Text {
    textFormat: Text.PlainText
    color: root.bar.foreground
    font.family: root.bar.fontFamily
    font.pixelSize: Style.font.bodySmall
  }
}
