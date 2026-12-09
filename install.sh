#!/usr/bin/env bash
#
# Install fabric-translator for the current user — no root needed.
#
#   ./install.sh                     code, Python environment, German ⇄ English
#   ./install.sh --pair fr-de ...    other pairs instead (repeatable)
#   ./install.sh --no-pairs          code only; pairs come from the app's From/To tabs
#   ./install.sh --uninstall         remove code and environment, keep the downloaded pairs
#   ./install.sh --purge             remove everything, pairs included
#
# Puts the code and a Python virtualenv (ctranslate2, sentencepiece) in
# ${XDG_DATA_HOME:-~/.local/share}/fabric-translator, the command in
# ~/.local/bin, and a desktop entry next to the other apps. Needs Quickshell
# (qs), Python 3 and wl-clipboard; a Wayland compositor with layer-shell
# (Hyprland, Sway, niri, KDE …).

set -euo pipefail

REPO="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
DATA="${XDG_DATA_HOME:-$HOME/.local/share}/fabric-translator"
BIN="$HOME/.local/bin"
APPS="${XDG_DATA_HOME:-$HOME/.local/share}/applications"
CONF="${XDG_CONFIG_HOME:-$HOME/.config}/fabric-translator"

pairs=()
mode=install
while (($#)); do
  case "$1" in
    --pair) pairs+=("$2"); shift ;;
    --no-pairs) pairs=(none) ;;
    --uninstall) mode=uninstall ;;
    --purge) mode=purge ;;
    -h | --help) sed -n '3,16p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown option $1" >&2; exit 2 ;;
  esac
  shift
done

if [[ $mode != install ]]; then
  qs -p "$DATA/ui" ipc call translator hide >/dev/null 2>&1 || true
  pkill -f "qs -p $DATA/ui" 2>/dev/null || true
  rm -f "$BIN/fabric-translator" "$APPS/fabric-translator.desktop"
  rm -rf "$DATA/ui" "$DATA/backend" "$DATA/bin" "$DATA/venv" "$DATA/install.sh"
  [[ $mode == purge ]] && rm -rf "$DATA" "$CONF"
  echo "fabric-translator removed${mode/uninstall/ (downloaded pairs kept in $DATA)}"
  exit 0
fi

for c in qs python3; do
  command -v "$c" >/dev/null || { echo "Missing: $c" >&2; exit 1; }
done
command -v wl-copy >/dev/null || echo "Note: wl-clipboard (wl-copy) is missing; the copy button needs it." >&2

echo ":: Code → $DATA"
mkdir -p "$DATA" "$BIN" "$APPS" "$CONF"
for d in ui backend bin; do
  rm -rf "${DATA:?}/$d"
  cp -r "$REPO/$d" "$DATA/$d"
done
cp "$REPO/install.sh" "$DATA/install.sh"     # so --uninstall works without the checkout
chmod +x "$DATA/bin/fabric-translator" "$DATA/install.sh"
ln -sfn "$DATA/bin/fabric-translator" "$BIN/fabric-translator"

echo ":: Python environment → $DATA/venv"
if [[ ! -x "$DATA/venv/bin/python" ]]; then
  if command -v uv >/dev/null; then uv venv -q "$DATA/venv"; else python3 -m venv "$DATA/venv"; fi
fi
if command -v uv >/dev/null; then
  uv pip install -q --python "$DATA/venv/bin/python" -U ctranslate2 sentencepiece
else
  "$DATA/venv/bin/pip" install -q -U ctranslate2 sentencepiece
fi

cat >"$APPS/fabric-translator.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=Translator
GenericName=Offline translator
Comment=Words, phrases and sentences, offline
Exec=$BIN/fabric-translator
Icon=accessories-dictionary
Terminal=false
Categories=Utility;Office;Dictionary;
Keywords=translate;translation;dictionary;übersetzen;übersetzer;wörterbuch;
EOF

# A running instance would keep the old code.
pkill -f "qs -p $DATA/ui" 2>/dev/null || true

[[ ${#pairs[@]} -eq 0 ]] && pairs=(de-en en-de)
if [[ ${pairs[0]} != none ]]; then
  for p in "${pairs[@]}"; do
    echo ":: Language pair $p (model, dictionary, word forms — the first one takes a while)"
    "$DATA/bin/fabric-translator" install "${p%-*}" "${p#*-}" | awk '!/%/'
  done
fi

echo ":: Done. Run fabric-translator (or bind it to a key)."
