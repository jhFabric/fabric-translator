pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io

// Colours and sizes. On Fabric OS the colours follow the desktop's Base16
// palette (~/.config/fabric/palette.yaml, live); anywhere else the values
// below (Fabric's jhplateau) stay. Same reader as fabric-os shell/Theme.qml.
Singleton {
  id: theme

  property color base00: "#1b1818"
  property color base01: "#292424"
  property color base02: "#585050"
  property color base03: "#655d5d"
  property color base04: "#7e7777"
  property color base05: "#8a8585"
  property color base06: "#e7dfdf"
  property color base07: "#f4ecec"
  property color base08: "#ca4949"
  property color base09: "#b45a3c"
  property color base0A: "#a06e3b"
  property color base0B: "#4b8b8b"
  property color base0C: "#5485b6"
  property color base0D: "#7272ca"
  property color base0E: "#8464c4"
  property color base0F: "#bd5187"

  readonly property color background: base00
  readonly property color surface: base01
  readonly property color foreground: base06
  readonly property color muted: base04
  readonly property color accent: base09
  readonly property color border: base0B
  readonly property color hover: Qt.rgba(base06.r, base06.g, base06.b, 0.10)
  readonly property color pressed: Qt.rgba(base06.r, base06.g, base06.b, 0.18)

  readonly property string fontFamily: "JetBrainsMono Nerd Font"
  readonly property int fontSize: 12
  readonly property int textSize: 15
  readonly property int borderWidth: 2

  function glyph(cp) { return String.fromCodePoint(cp) }

  FileView {
    path: Quickshell.env("HOME") + "/.config/fabric/palette.yaml"
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: theme.applyPalette(text())
  }

  function applyPalette(yaml) {
    const re = /^\s*(base0[0-9A-Fa-f])\s*:\s*"?#?([0-9A-Fa-f]{6})"?/
    for (const line of yaml.split("\n")) {
      const m = line.match(re)
      if (!m) continue
      const slot = "base0" + m[1].slice(5).toUpperCase()
      if (slot in theme) theme[slot] = "#" + m[2]
    }
  }
}
