import QtQuick
import Quickshell
import Quickshell.Io

// fabric-translator: a resident Quickshell instance. The first call starts
// it with the card open; later calls only toggle it, so it opens instantly:
//   qs -p <this folder> ipc call translator toggle   (what `fabric-translator` does)
ShellRoot {
  id: root

  property bool shown: true

  IpcHandler {
    target: "translator"
    function toggle(): void { root.shown = !root.shown }
    function show(): void { root.shown = true }
    function hide(): void { root.shown = false }
  }

  Translator {
    visible: root.shown
    onCloseRequested: root.shown = false
  }
}
