import QtQuick
import qs

// The function bar of a Fabric app: its modes as tabs glued to the top edge
// of the app's card. Tab and Shift+Tab move between the view tabs; action
// tabs (swap, refresh, …) sit in the same row but only fire on a click or
// their own shortcut, so cycling with Tab never triggers anything.
//
// Canonical copy: fabric-os shell/components/FunctionBar.qml. Apps that ship
// standalone (fabric-translator) carry a copy; keep them identical. It needs
// only the Theme roles every Fabric app has (background, surface,
// foreground, muted, hover, base0B, fontFamily, fontSize).
//
//   Column {
//     spacing: -fbar.overlap            // tabs sit on the card's border
//     FunctionBar {
//       id: fbar
//       tabs: [ { key: "main", label: "DE → EN", icon: "" },
//               { key: "swap", icon: "⇄", action: true, tip: "Swap" },
//               { key: "settings", label: "Settings" } ]
//       current: "main"
//       onTriggered: key => …       // an action tab was clicked
//     }
//     Rectangle { /* the card: border.color Theme.base0B, border.width 2 */ }
//   }
//
// Keys: call fbar.cycle(+1) / fbar.cycle(-1) from the app's Tab / Backtab
// handlers (text fields swallow Tab otherwise).
Item {
  id: fbar

  property var tabs: []
  property string current: tabs.length ? tabs[0].key : ""
  property int borderWidth: 2
  readonly property int overlap: borderWidth
  signal triggered(string key)

  z: 1                     // over the card that follows it in the Column
  implicitHeight: 30
  implicitWidth: row.implicitWidth

  function views() { return tabs.filter(t => !t.action) }

  function cycle(step) {
    const v = views()
    if (!v.length) return
    const i = v.findIndex(t => t.key === current)
    current = v[((i < 0 ? 0 : i) + step + v.length) % v.length].key
  }

  function select(key) {
    const t = tabs.find(t => t.key === key)
    if (!t) return
    if (t.action) triggered(key); else current = key
  }

  Row {
    id: row
    height: parent.height
    spacing: 4

    Repeater {
      model: fbar.tabs

      delegate: Item {
        id: tab
        required property var modelData
        readonly property bool active: !modelData.action && modelData.key === fbar.current
        width: content.implicitWidth + 24
        height: row.height

        // The tab body: an open box whose bottom edge is the card's border,
        // cut away under the active tab so it reads as part of the card.
        Rectangle {
          anchors.fill: parent
          // The bar's last borderWidth pixels lie on the card's top border:
          // the active tab reaches into that line, the others stop above it.
          anchors.bottomMargin: tab.active ? 0 : fbar.borderWidth
          color: tab.active ? Theme.background : (area.containsMouse ? Theme.hover : Theme.surface)
          border.color: tab.active ? Theme.base0B : Theme.surface
          border.width: fbar.borderWidth
        }
        Rectangle {        // hides the card's border line under the active tab
          visible: tab.active
          x: fbar.borderWidth; width: parent.width - 2 * fbar.borderWidth
          y: parent.height - fbar.borderWidth; height: fbar.borderWidth
          color: Theme.background
        }

        Row {
          id: content
          anchors.centerIn: parent
          anchors.verticalCenterOffset: tab.active ? 0 : fbar.borderWidth / 2
          spacing: 6
          Text {
            visible: !!tab.modelData.icon
            text: tab.modelData.icon || ""
            color: tab.active ? Theme.base0B : Theme.foreground
            font.family: Theme.fontFamily
            font.pixelSize: Theme.fontSize + 2
            anchors.verticalCenter: parent.verticalCenter
          }
          Text {
            visible: !!tab.modelData.label
            text: tab.modelData.label || ""
            color: tab.active ? Theme.foreground : Theme.muted
            font.family: Theme.fontFamily
            font.pixelSize: Theme.fontSize
            font.bold: tab.active
            anchors.verticalCenter: parent.verticalCenter
          }
        }

        MouseArea {
          id: area
          anchors.fill: parent
          hoverEnabled: true
          cursorShape: Qt.PointingHandCursor
          onClicked: fbar.select(tab.modelData.key)
        }
      }
    }
  }
}
