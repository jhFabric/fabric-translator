import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import qs

// The translator: a centred overlay card with the function bar on top.
//   tab 1  "DE → EN"  input field (focused on open) over the output field
//   tab 2  "EN → DE"  the same the other way round; switching between the
//                     two takes the last translation into the input
//   tab 3  From       search the input language
//   tab 4  To         search the output language
// Keys: Tab / Shift+Tab between the tabs, Enter copies the translation and
// closes, Shift+Enter is a new line, Ctrl+N / Ctrl+P next / previous
// alternative, Ctrl+S switches between the two directions, Escape closes.
PanelWindow {
  id: win

  signal closeRequested()

  WlrLayershell.namespace: "fabric-translator"
  WlrLayershell.layer: WlrLayer.Overlay
  WlrLayershell.keyboardFocus: visible ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None
  exclusionMode: ExclusionMode.Ignore
  // Hung from a fixed point near the top, centred horizontally: switching
  // tabs changes the card's height, and a vertically centred card would jump.
  anchors.top: true
  margins.top: Math.round((screen ? screen.height : 1080) * 0.16)
  color: "transparent"
  implicitWidth: 640
  implicitHeight: column.implicitHeight

  readonly property int maxChars: 250
  // The launcher next to this ui/ folder (installed copy or checkout).
  readonly property string bin: Quickshell.shellDir + "/../bin/fabric-translator"

  // --- state
  // Language 1 and 2 (the From and To tabs set them); tab 1 translates
  // 1 → 2, tab 2 the other way round.
  property string lang1: "de"
  property string lang2: "en"
  property bool reversed: false
  readonly property string from: reversed ? lang2 : lang1
  readonly property string to: reversed ? lang1 : lang2
  readonly property string pairTab: reversed ? "reverse" : "forward"
  function isPairTab(key) { return key === "forward" || key === "reverse" }
  property var langList: []          // [{ code, name, native }]
  property var pairs: []             // installed model pairs, "de-en"
  property var results: []
  property var origins: []           // per result: "dictionary" or "model"
  property int index: 0
  property string note: ""
  property string source: ""
  property bool missing: false       // the pair is not installed
  property string status: ""         // install progress, "Copied", errors
  property bool installing: false
  property int lastId: 0

  function langName(code) {
    const l = langList.find(l => l.code === code)
    return l ? l.native : code.toUpperCase()
  }
  function hasPair(a, b) { return pairs.indexOf(a + "-" + b) >= 0 }
  function ready(a, b) { return a === b || hasPair(a, b) || (hasPair(a, "en") && hasPair("en", b)) }
  readonly property string current: results.length ? results[Math.min(index, results.length - 1)] : ""

  // --- the backend: one long-lived process speaking JSON lines; it quits by
  // itself after 15 idle minutes and is started again on the next request.
  property var queue: []
  Process {
    id: backend
    command: [win.bin, "serve"]
    stdinEnabled: true
    stdout: SplitParser {
      onRead: line => {
        let r
        try { r = JSON.parse(line) } catch (e) { return }
        win.reply(r)
      }
    }
    stderr: SplitParser { onRead: line => console.warn("backend:", line) }
    onStarted: { for (const m of win.queue) write(m); win.queue = [] }
  }
  function send(obj) {
    obj.id = ++lastId
    const line = JSON.stringify(obj) + "\n"
    if (backend.running) backend.write(line)
    else { queue = queue.concat([line]); backend.running = true }
    return obj.id
  }
  property int translateId: 0
  property int langsId: 0
  function reply(r) {
    if (r.id === langsId && r.langs) {
      langList = r.langs
      pairs = r.pairs || []
      return
    }
    if (r.id !== translateId) return          // an older request
    if (r.error) { status = r.error; return }
    results = r.results || []
    origins = r.origins || []
    index = 0
    note = r.note || ""
    source = r.source || ""
    missing = !!r.missing
  }

  function translate() {
    const text = input.text.trim()
    if (!text) { results = []; note = ""; source = ""; missing = false; return }
    translateId = send({ op: "translate", from: from, to: to, text: text })
  }
  Timer { id: debounce; interval: 160; onTriggered: win.translate() }

  // --- languages, remembered between runs
  FileView {
    id: config
    path: (Quickshell.env("XDG_CONFIG_HOME") || Quickshell.env("HOME") + "/.config") + "/fabric-translator/config.json"
    printErrors: false
    onLoaded: {
      try {
        const c = JSON.parse(text())
        if (c.from) win.lang1 = c.from
        if (c.to) win.lang2 = c.to
        win.reversed = !!c.reversed
        fbar.current = win.pairTab
      } catch (e) {}
    }
  }
  function save() { config.setText(JSON.stringify({ from: lang1, to: lang2, reversed: reversed }, null, 1) + "\n") }

  // The From/To tabs chose language 1 and 2.
  function setLangs(a, b) {
    lang1 = a; lang2 = b
    save()
    fbar.current = pairTab
    if (!ready(from, to)) { results = []; note = ""; missing = true; return }
    debounce.restart()
  }
  // Tab 1 ⇄ tab 2: the direction flips and the translation becomes the input.
  function setReversed(r) {
    if (r === reversed) return
    const out = current
    reversed = r
    save()
    if (out) input.text = out          // re-translates through onTextChanged
    else debounce.restart()
    if (!ready(from, to)) { results = []; note = ""; missing = true }
  }
  function swap() { fbar.current = reversed ? "forward" : "reverse" }

  // --- installing a pair, with progress lines in the status row
  Process {
    id: installer
    stdout: SplitParser { onRead: line => win.status = line }
    stderr: SplitParser { onRead: line => win.status = line }
    onExited: (code) => {
      win.installing = false
      if (code === 0) { win.status = ""; win.send({ op: "reload" }); win.loadLangs(); debounce.restart() }
      else win.status = "Download failed — " + win.status
    }
  }
  function install() {
    if (installing) return
    installing = true
    status = "Downloading " + langName(from) + " → " + langName(to) + " …"
    installer.command = [bin, "install", from, to]
    installer.running = true
  }
  function loadLangs() { langsId = send({ op: "langs" }) }

  // --- copy
  Process { id: copier }
  function copy() {
    if (!current) return false
    copier.command = ["wl-copy", "--", current]
    copier.running = true
    status = "Copied"
    clearStatus.restart()
    return true
  }
  Timer { id: clearStatus; interval: 1200; onTriggered: if (win.status === "Copied") win.status = "" }

  function next() { if (results.length > 1) index = (index + 1) % results.length }
  function prev() { if (index > 0) index-- }

  // --- opening and closing
  onVisibleChanged: if (visible) opened()
  Component.onCompleted: { loadLangs(); opened() }
  function opened() {
    fbar.current = pairTab
    status = installing ? status : ""
    input.forceActiveFocus()
    input.selectAll()
  }

  // Keys shared by every field.
  function commonKeys(event) {
    if (event.key === Qt.Key_Escape) {
      if (!isPairTab(fbar.current)) { fbar.current = pairTab; input.forceActiveFocus() }
      else win.closeRequested()
    } else if (event.key === Qt.Key_Tab) fbar.cycle(1)
    else if (event.key === Qt.Key_Backtab) fbar.cycle(-1)
    else if ((event.modifiers & Qt.ControlModifier) && event.key === Qt.Key_S) swap()
    else if ((event.modifiers & Qt.ControlModifier) && event.key === Qt.Key_N) next()
    else if ((event.modifiers & Qt.ControlModifier) && event.key === Qt.Key_P) prev()
    else return false
    event.accepted = true
    return true
  }

  // --- layout
  Column {
    id: column
    width: parent.width
    spacing: -fbar.overlap

    FunctionBar {
      id: fbar
      tabs: [
        { key: "forward", icon: Theme.glyph(0xF05CA), label: win.langName(win.lang1) + "  →  " + win.langName(win.lang2) },
        { key: "reverse", icon: Theme.glyph(0xF04E1), label: win.langName(win.lang2) + "  →  " + win.langName(win.lang1) },
        { key: "from", label: "From" },
        { key: "to", label: "To" }
      ]
      onCurrentChanged: {
        if (win.isPairTab(current)) { win.setReversed(current === "reverse"); input.forceActiveFocus() }
        else picker.open(current)
      }
    }

    Rectangle {
      id: card
      width: parent.width
      height: body.implicitHeight + 32
      color: Theme.background
      border.color: Theme.base0B
      border.width: Theme.borderWidth

      Item {
        id: body
        anchors { fill: parent; margins: 16 }
        implicitHeight: win.isPairTab(fbar.current) ? translateView.implicitHeight : picker.implicitHeight

        // ------------------------------------------------ tab 1: translate
        Column {
          id: translateView
          visible: win.isPairTab(fbar.current)
          width: parent.width
          spacing: 10

          // input
          Rectangle {
            width: parent.width
            height: Math.max(84, input.contentHeight + 24)
            color: Theme.surface
            border.color: input.activeFocus ? Theme.base02 : Theme.surface
            border.width: 1

            TextEdit {
              id: input
              anchors { fill: parent; margins: 12 }
              wrapMode: TextEdit.Wrap
              color: Theme.foreground
              selectionColor: Theme.base02
              selectedTextColor: Theme.foreground
              font.family: Theme.fontFamily
              font.pixelSize: Theme.textSize
              selectByMouse: true
              Keys.onPressed: event => {
                if (win.commonKeys(event)) return
                if ((event.key === Qt.Key_Return || event.key === Qt.Key_Enter)) {
                  if (event.modifiers & Qt.ShiftModifier) return      // a new line
                  event.accepted = true
                  if (win.missing && !win.installing) win.install()
                  else if (win.copy()) win.closeRequested()
                }
              }
              onTextChanged: {
                if (text.length > win.maxChars) {
                  const pos = cursorPosition
                  text = text.slice(0, win.maxChars)
                  cursorPosition = Math.min(pos, win.maxChars)
                }
                debounce.restart()
              }
            }
            Text {
              visible: input.text === ""
              anchors { left: parent.left; top: parent.top; margins: 12 }
              text: "Text in " + win.langName(win.from) + " …"
              color: Theme.muted
              font.family: Theme.fontFamily
              font.pixelSize: Theme.textSize
            }
            Text {
              anchors { right: parent.right; bottom: parent.bottom; margins: 6 }
              text: input.text.length + "/" + win.maxChars
              color: input.text.length >= win.maxChars ? Theme.base08 : Theme.base03
              font.family: Theme.fontFamily
              font.pixelSize: Theme.fontSize - 2
            }
          }

          // output
          Rectangle {
            width: parent.width
            height: Math.max(84, output.contentHeight + 24 + buttons.height)
            color: Theme.surface

            TextEdit {
              id: output
              anchors { left: parent.left; right: parent.right; top: parent.top; margins: 12 }
              readOnly: true
              selectByMouse: true
              wrapMode: TextEdit.Wrap
              text: win.missing
                ? win.langName(win.from) + " → " + win.langName(win.to) + " is not installed yet.\nEnter downloads it (model and dictionary, a few hundred MB)."
                : win.current
              color: win.missing ? Theme.muted : Theme.foreground
              selectionColor: Theme.base02
              font.family: Theme.fontFamily
              font.pixelSize: Theme.textSize
            }

            // bottom left: where the translation comes from, and which one
            Text {
              anchors { left: parent.left; bottom: parent.bottom; margins: 10 }
              width: parent.width - buttons.width - 30
              elide: Text.ElideRight
              text: {
                if (win.status !== "") return win.status
                const parts = []
                if (win.note) parts.push(win.note)
                if (win.results.length > 1) parts.push((win.index + 1) + "/" + win.results.length)
                if (win.current && win.origins[win.index]) parts.push(win.origins[win.index])
                return parts.join("  ·  ")
              }
              color: win.status !== "" ? Theme.accent : Theme.muted
              font.family: Theme.fontFamily
              font.pixelSize: Theme.fontSize - 1
            }

            // bottom right: back (after a cycle), cycle, copy
            Row {
              id: buttons
              anchors { right: parent.right; bottom: parent.bottom; margins: 6 }
              spacing: 2
              IconBtn { glyph: 0xF004D; tip: "Previous (Ctrl+P)"; visible: win.index > 0; onClicked: win.prev() }
              IconBtn { glyph: 0xF006A; tip: "Next alternative (Ctrl+N)"; enabled: win.results.length > 1; onClicked: win.next() }
              IconBtn { glyph: 0xF018F; tip: "Copy (Enter copies and closes)"; enabled: win.current !== ""; onClicked: win.copy() }
            }
          }
        }

        // ------------------------------------------- tabs 3 and 4: languages
        LangPicker {
          id: picker
          visible: fbar.current === "from" || fbar.current === "to"
          width: parent.width
          langs: win.langList
          selected: fbar.current === "from" ? win.lang1 : win.lang2
          readyFor: code => fbar.current === "from" ? win.ready(code, win.lang2) : win.ready(win.lang1, code)
          keyHandler: event => win.commonKeys(event)
          onChosen: code => {
            if (fbar.current === "from") win.setLangs(code, code === win.lang2 ? win.lang1 : win.lang2)
            else win.setLangs(code === win.lang1 ? win.lang2 : win.lang1, code)
            input.forceActiveFocus()
          }
        }
      }
    }
  }

  component IconBtn: Rectangle {
    id: btn
    property int glyph
    property string tip
    signal clicked()
    width: 28; height: 26
    color: !enabled ? "transparent" : ma.pressed ? Theme.pressed : ma.containsMouse ? Theme.hover : "transparent"
    opacity: enabled ? 1 : 0.35
    Text {
      anchors.centerIn: parent
      text: Theme.glyph(btn.glyph)
      color: Theme.foreground
      font.family: Theme.fontFamily
      font.pixelSize: 16
    }
    MouseArea {
      id: ma
      anchors.fill: parent
      hoverEnabled: true
      enabled: btn.enabled
      cursorShape: Qt.PointingHandCursor
      onClicked: btn.clicked()
    }
  }
}
