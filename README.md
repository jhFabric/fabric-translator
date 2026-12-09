# fabric-translator

A lightweight offline translator for Linux, in the style of a Hyprland pad:
a card that drops over the desktop with the keyboard already in the input
field, translates while you type, and is gone again with Escape. Part of the
Fabric OS feature list, but standalone: it needs Quickshell, Python 3 and a
Wayland compositor with layer-shell (Hyprland, Sway, niri, KDE …).

```
┌ 󰗊 Deutsch → English ┐┌ ⇄ English → Deutsch ┐┌ From ┐┌ To ┐
│ ┌──────────────────────────────────────┐ │
│ │ Das ist nicht mein Bier.       24/250│ │   input, focused on open
│ └──────────────────────────────────────┘ │
│ ┌──────────────────────────────────────┐ │
│ │ This is not my beer.                 │ │   output
│ │ 1/4 · model                ←  󰑓  󰆏  │ │   back · cycle · copy
│ └──────────────────────────────────────┘ │
└──────────────────────────────────────────┘
```

## Use

| Key | |
|---|---|
| typing | translates live (up to 250 characters) |
| Enter | copies the translation and closes |
| Shift+Enter | new line |
| Tab / Shift+Tab | next / previous tab of the function bar |
| Ctrl+N / Ctrl+P | next / previous alternative (the cycle and back buttons) |
| Ctrl+S | switch between the two directions |
| Escape | back to the translate tab, or close |

The function bar has four tabs: language 1 → language 2, the same pair the
other way round (switching between the two moves the last translation into the
input), **From** and **To**
(a search over the languages; ✓ marks those ready for the other side,
a download mark those that are not — choosing one offers the download).

`fabric-translator` toggles the card; bind it to a key. On Fabric OS it is
META+SHIFT+T (jh-desktop-kit). The first call starts a resident Quickshell
instance, every later one only toggles it over IPC.

## How it translates

Everything runs locally once a pair is installed.

- **Words and set phrases** come from [WikDict](https://www.wikdict.com/)
  (Wiktionary data, CC BY-SA), ranked; the cycle button walks through the
  alternatives ("Bank" → bank, bench, …; "ins Gras beißen" → bite the dust,
  kick the bucket).
- **Inflected forms** map to their lemma first ("lief" → laufen, "Häuser" →
  Haus) from WikDict's form tables; English, which WikDict has no forms for,
  uses built-in rules and a table of irregular verbs and plurals.
- **Typos** in a single word are corrected against the dictionary's
  headwords (trigram index, edit distance 1–2, first letter kept): "Did you
  mean: Schmetterling".
- **Sentences** (and anything the dictionary lacks) go through an OPUS-MT
  model from the [Argos Translate](https://www.argosopentech.com/) index, run
  by CTranslate2 (int8, CPU): tens of milliseconds per sentence after a
  ~0.3 s first load. Beam search returns several ranked alternatives, which
  the cycle button walks through. Pairs without a direct model pivot through
  English. Deterministic: the same input always gives the same output.

The backend (`backend/translator.py serve`) is started by the card and quits
by itself after 15 idle minutes.

## Install

```bash
./install.sh                 # code, Python env, German ⇄ English
./install.sh --pair fr-de    # other pairs (repeatable); or From/To in the app
./install.sh --uninstall     # keeps downloaded pairs;  --purge removes them too
```

Installs per user, no root: code, a virtualenv (`ctranslate2`,
`sentencepiece`) and the data in `~/.local/share/fabric-translator`, the
command in `~/.local/bin`, a desktop entry. Disk use: about 150 MB per model,
10–20 MB per dictionary, up to 100 MB per language's word forms (a one-time
download of up to 1.2 GB that is reduced to that). German ⇄ English is about
600 MB in all, the Python environment included.

From a terminal:

```bash
fabric-translator translate de en "Kannst du mir helfen?"
fabric-translator install it en
fabric-translator langs
```

## Files

| Path | |
|---|---|
| `ui/shell.qml` | Quickshell entry, IPC `translator` (toggle, show, hide) |
| `ui/Translator.qml` | the card: function bar, input, output, buttons, keys |
| `ui/FunctionBar.qml` | Fabric's function bar (tabs on the card's top edge); copy of fabric-os `shell/components/FunctionBar.qml` |
| `ui/LangPicker.qml` | the From/To language search |
| `ui/Theme.qml` | colours: Fabric OS's Base16 palette when present, else jhplateau |
| `backend/translator.py` | dictionary, word forms, typo correction, MT, installer |
| `bin/fabric-translator` | launcher and CLI |
| `install.sh` | per-user install |

Config: `~/.config/fabric-translator/config.json` (the last pair).
