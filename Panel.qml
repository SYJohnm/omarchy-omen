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
  readonly property int brightBase: zoneBase + Model.ZONE_COUNT
  readonly property int govBase: brightBase + Model.BRIGHTNESS_STEPS.length
  readonly property int actionCount: govBase + Model.GOVERNORS.length

  function reading(value, decimals) { return Commons.I18n.formatNumber(value, decimals) }

  function refresh() {
    if (!fanProc.running) fanProc.running = true
    if (!zoneProc.running) zoneProc.running = true
    if (!brightProc.running) brightProc.running = true
    if (!govProc.running) govProc.running = true
    if (!writableProc.running) writableProc.running = true
  }

  // No polkit agent runs on a stock Omarchy, so pkexec would fail with no
  // window at all. Use it only when an agent is actually there, otherwise run
  // the setup in a terminal where sudo can prompt for real.
  function runSetup() {
    if (actionProc.running) return
    actionProc.command = ["sh", "-c",
      "if pgrep -f 'polkit.*(agent|Agent)' >/dev/null 2>&1; then exec pkexec \"$1\"; " +
      "else exec \"${TERMINAL:-foot}\" -e sudo \"$1\"; fi",
      "sh", root.pluginDir + "/install.sh"]
    actionProc.running = true
  }

  function setFanOverride(mode) {
    if (!mode || actionProc.running) return
    // The mode file belongs to the user's group; omen-fand reads it next poll.
    actionProc.command = ["sh", "-c", "echo \"$1\" > /etc/omen-fan/mode", "sh", mode]
    actionProc.running = true
  }

  // Writable thanks to the udev rule shipped with this plugin; no root code runs.
  function cycleZone(index) {
    if (actionProc.running) return
    if (!root.rgbWritable) { runSetup(); return }
    var next = Model.nextColor(root.zones[index])
    actionProc.command = ["sh", "-c", "echo \"$1\" > \"$2/zone0$3\"", "sh",
                          next, root.zonePath, String(index)]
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
    if (cursor < govBase && cursor >= brightBase)
      setBrightness(Model.BRIGHTNESS_STEPS[cursor - brightBase])
    else if (cursor >= govBase)
      setGovernor(Model.GOVERNORS[cursor - govBase])
    else if (cursor >= zoneBase)
      cycleZone(cursor - zoneBase)
    else
      setFanOverride(Model.FAN_OVERRIDES[cursor])
  }

  onOpenedChanged: {
    if (opened) { refresh(); cursor = 0; cursorActive = false }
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
              spacing: Style.space(3)
              // Each row is scaled to the full width on its own, so the rows
              // need not sum to the same number of key units.
              readonly property real unitWidth:
                (width - spacing * (modelData.length - 1)) / Model.rowUnits(modelData)

              Repeater {
                model: keyRow.modelData

                Rectangle {
                  required property var modelData
                  required property int index
                  readonly property int zone: Model.zoneForKey(keyRow.modelData, index)
                  readonly property bool picked:
                    root.cursorActive && root.cursor === root.zoneBase + zone

                  width: keyRow.unitWidth * modelData
                  height: Style.space(14)
                  radius: Style.space(2)
                  color: Model.swatchColor(root.zones[zone])
                  border.width: picked ? 2 : 1
                  border.color: root.bar.foreground
                  opacity: keyArea.containsMouse ? 0.75 : (picked ? 1.0 : 0.92)

                  MouseArea {
                    id: keyArea
                    anchors.fill: parent
                    hoverEnabled: true
                    onEntered: {
                      root.cursorActive = true
                      root.cursor = root.zoneBase + parent.zone
                    }
                    onClicked: root.cycleZone(parent.zone)
                  }
                }
              }
            }
          }
        }

        Text {
          visible: root.rgbAvailable && !root.rgbWritable
          width: parent.width
          wrapMode: Text.WordWrap
          textFormat: Text.PlainText
          text: "Colours need a one-time setup (kernel driver + udev rule). " +
                "Brightness already works."
          color: root.bar.foreground
          opacity: 0.6
          font.family: root.bar.fontFamily
          font.pixelSize: Style.font.bodySmall
        }

        Button {
          visible: root.rgbAvailable && !root.rgbWritable
          width: parent.width
          text: "Enable colour control\u2026"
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
          label: "Zones"
          value: Model.colorName(root.zones[0]) + " · " + Model.colorName(root.zones[1])
                 + " · " + Model.colorName(root.zones[2]) + " · " + Model.colorName(root.zones[3])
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
