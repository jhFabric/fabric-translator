import QtQuick
import qs

// Tabs 3 and 4: a search field over the languages. Languages that are ready
// for the current pair come first and carry a tick; the others a download
// mark (choosing one makes the translate tab offer the download).
Column {
  id: picker

  property var langs: []
  property string selected: ""
  property var readyFor: code => false
  property var keyHandler: event => false
  signal chosen(string code)

  spacing: 10

  function open(which) {
    search.text = ""
    list.currentIndex = Math.max(0, filtered.findIndex(l => l.code === selected))
    search.forceActiveFocus()
  }

  readonly property var filtered: {
    const q = search.text.trim().toLowerCase()
    const hit = l => !q || l.name.toLowerCase().includes(q) || l.native.toLowerCase().includes(q) || l.code === q
    const all = langs.filter(hit)
    return all.filter(l => readyFor(l.code)).concat(all.filter(l => !readyFor(l.code)))
  }
  onFilteredChanged: list.currentIndex = 0

  Rectangle {
    width: parent.width
    height: 38
    color: Theme.surface
    border.color: Theme.base02
    border.width: 1

    TextInput {
      id: search
      anchors { fill: parent; leftMargin: 12; rightMargin: 12 }
      verticalAlignment: TextInput.AlignVCenter
      color: Theme.foreground
      font.family: Theme.fontFamily
      font.pixelSize: Theme.textSize
      Keys.onPressed: event => {
        if (picker.keyHandler(event)) return
        if (event.key === Qt.Key_Down) { list.incrementCurrentIndex(); event.accepted = true }
        else if (event.key === Qt.Key_Up) { list.decrementCurrentIndex(); event.accepted = true }
        else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
          const l = picker.filtered[list.currentIndex]
          if (l) picker.chosen(l.code)
          event.accepted = true
        }
      }
    }
    Text {
      visible: search.text === ""
      anchors { left: parent.left; leftMargin: 12; verticalCenter: parent.verticalCenter }
      text: picker.langs.length ? "Search a language …" : "Loading languages …"
      color: Theme.muted
      font.family: Theme.fontFamily
      font.pixelSize: Theme.textSize
    }
  }

  ListView {
    id: list
    width: parent.width
    height: 30 * Math.max(1, Math.min(8, count))
    clip: true
    model: picker.filtered
    boundsBehavior: Flickable.StopAtBounds
    highlightMoveDuration: 0

    delegate: Rectangle {
      id: row
      required property var modelData
      required property int index
      readonly property bool isReady: picker.readyFor(modelData.code)
      width: list.width
      height: 30
      color: ListView.isCurrentItem ? Theme.hover : (ma.containsMouse ? Theme.hover : "transparent")

      Text {
        anchors { left: parent.left; leftMargin: 10; verticalCenter: parent.verticalCenter }
        text: Theme.glyph(row.isReady ? 0xF012C : 0xF01DA)
        color: row.isReady ? Theme.base0B : Theme.muted
        font.family: Theme.fontFamily
        font.pixelSize: Theme.fontSize + 2
      }
      Text {
        anchors { left: parent.left; leftMargin: 36; verticalCenter: parent.verticalCenter }
        text: row.modelData.native + (row.modelData.native !== row.modelData.name ? "   " + row.modelData.name : "")
        color: row.modelData.code === picker.selected ? Theme.base0B : Theme.foreground
        font.family: Theme.fontFamily
        font.pixelSize: Theme.fontSize + 1
        font.bold: row.modelData.code === picker.selected
      }
      Text {
        anchors { right: parent.right; rightMargin: 10; verticalCenter: parent.verticalCenter }
        text: row.modelData.code
        color: Theme.base03
        font.family: Theme.fontFamily
        font.pixelSize: Theme.fontSize - 1
      }
      MouseArea {
        id: ma
        anchors.fill: parent
        hoverEnabled: true
        onClicked: picker.chosen(row.modelData.code)
      }
    }
  }

  Text {
    width: parent.width
    text: "↑ ↓ choose · Enter selects · Tab next tab · Esc back"
    color: Theme.base03
    font.family: Theme.fontFamily
    font.pixelSize: Theme.fontSize - 2
    horizontalAlignment: Text.AlignRight
  }
}
