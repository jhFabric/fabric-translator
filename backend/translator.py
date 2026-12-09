#!/usr/bin/env python3
"""fabric-translator backend: offline dictionary + neural machine translation.

Words and set phrases come from WikDict (Wiktionary, CC BY-SA), with
inflected forms mapped to their lemma ("lief" -> "laufen") and a typo
correction over the dictionary's headwords. Everything longer, or anything
the dictionary does not know, goes through an OPUS-MT model from the Argos
Translate index, run by CTranslate2 (int8 on the CPU): a sentence takes tens
of milliseconds, and beam search hands back several ranked alternatives,
which the UI's cycle button walks through. Pairs without a direct model
pivot through English.

Everything is local after a pair is installed; nothing leaves the machine
while translating.

  translator.py serve                    JSON lines on stdin/stdout (the UI)
  translator.py translate FROM TO TEXT   one translation, for the terminal
  translator.py install FROM TO          download and build a language pair
  translator.py remove FROM TO           delete a pair's dictionary and models
  translator.py langs                    languages, as JSON

Data:   ${XDG_DATA_HOME:-~/.local/share}/fabric-translator/
          models/<from>_<to>/   CTranslate2 model + sentencepiece.model
          dict/<from>-<to>.db   headwords, translations, trigram index
          forms/<lang>.db       inflected form -> lemma
          index.json            the Argos model index (cached)
"""

from __future__ import annotations

import json
import os
import re
import shutil
import sqlite3
import sys
import tempfile
import time
import unicodedata
import urllib.request
import zipfile
from pathlib import Path

DATA = Path(os.environ.get("XDG_DATA_HOME") or Path.home() / ".local/share") / "fabric-translator"
ARGOS_INDEX = "https://raw.githubusercontent.com/argosopentech/argospm-index/main/index.json"
WIKDICT = "https://download.wikdict.com/dictionaries/sqlite/2/"
MAX_CHARS = 250
ALTERNATIVES = 6          # most alternatives the cycle button walks through
IDLE_EXIT = 15 * 60       # `serve` ends after this long without a request

# The languages both sources cover, with an English and a native name for
# the picker's search. A code missing here still works; it just shows bare.
NAMES = {
    "ar": ("Arabic", "العربية"), "bg": ("Bulgarian", "Български"),
    "ca": ("Catalan", "Català"), "cs": ("Czech", "Čeština"),
    "da": ("Danish", "Dansk"), "de": ("German", "Deutsch"),
    "el": ("Greek", "Ελληνικά"), "en": ("English", "English"),
    "eo": ("Esperanto", "Esperanto"), "es": ("Spanish", "Español"),
    "et": ("Estonian", "Eesti"), "eu": ("Basque", "Euskara"),
    "fa": ("Persian", "فارسی"), "fi": ("Finnish", "Suomi"),
    "fr": ("French", "Français"), "ga": ("Irish", "Gaeilge"),
    "gl": ("Galician", "Galego"), "he": ("Hebrew", "עברית"),
    "hi": ("Hindi", "हिन्दी"), "hu": ("Hungarian", "Magyar"),
    "id": ("Indonesian", "Bahasa Indonesia"), "it": ("Italian", "Italiano"),
    "ja": ("Japanese", "日本語"), "ko": ("Korean", "한국어"),
    "ku": ("Kurdish", "Kurdî"), "la": ("Latin", "Latina"),
    "lt": ("Lithuanian", "Lietuvių"), "lv": ("Latvian", "Latviešu"),
    "mg": ("Malagasy", "Malagasy"), "ms": ("Malay", "Bahasa Melayu"),
    "nb": ("Norwegian", "Norsk bokmål"), "no": ("Norwegian", "Norsk"),
    "nl": ("Dutch", "Nederlands"), "pl": ("Polish", "Polski"),
    "pt": ("Portuguese", "Português"), "ro": ("Romanian", "Română"),
    "ru": ("Russian", "Русский"), "sk": ("Slovak", "Slovenčina"),
    "sl": ("Slovenian", "Slovenščina"), "sq": ("Albanian", "Shqip"),
    "sv": ("Swedish", "Svenska"), "th": ("Thai", "ไทย"),
    "tl": ("Tagalog", "Tagalog"), "tr": ("Turkish", "Türkçe"),
    "uk": ("Ukrainian", "Українська"), "ur": ("Urdu", "اردو"),
    "vi": ("Vietnamese", "Tiếng Việt"), "zh": ("Chinese", "中文"),
    "zt": ("Chinese (traditional)", "繁體中文"),
}
# WikDict says "no" where the Argos index says "nb".
WIKDICT_CODE = {"nb": "no"}


# --------------------------------------------------------------------- utils

def log(*a):
    print(*a, file=sys.stderr, flush=True)


def fold(s: str) -> str:
    """The lookup key: case-folded, NFC, single spaces."""
    return " ".join(unicodedata.normalize("NFC", s).casefold().split())


def same(a: str, b: str) -> bool:
    """Two alternatives that differ only in quotes, case or a final stop."""
    def k(s):
        s = s.replace("’", "'").replace("‘", "'").replace("“", '"').replace("”", '"')
        return fold(s).strip(" .,;:!?…'\"«»„")
    return k(a) == k(b)


def osa(a: str, b: str, limit: int) -> int:
    """Optimal-string-alignment distance (Levenshtein + swaps), capped."""
    if abs(len(a) - len(b)) > limit:
        return limit + 1
    prev2, prev = None, list(range(len(b) + 1))
    for i in range(1, len(a) + 1):
        cur = [i] + [0] * len(b)
        best = cur[0]
        for j in range(1, len(b) + 1):
            cost = a[i - 1] != b[j - 1]
            cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost)
            if i > 1 and j > 1 and a[i - 1] == b[j - 2] and a[i - 2] == b[j - 1]:
                cur[j] = min(cur[j], prev2[j - 2] + 1)
            best = min(best, cur[j])
        if best > limit:
            return limit + 1
        prev2, prev = prev, cur
    return prev[-1]


def download(url: str, dest: Path, what: str, progress) -> None:
    tmp = dest.with_suffix(dest.suffix + ".part")
    req = urllib.request.Request(url, headers={"User-Agent": "fabric-translator"})
    with urllib.request.urlopen(req, timeout=60) as r, open(tmp, "wb") as f:
        total = int(r.headers.get("Content-Length") or 0)
        done, last = 0, 0.0
        while chunk := r.read(1 << 20):
            f.write(chunk)
            done += len(chunk)
            if time.monotonic() - last > 0.5:
                last = time.monotonic()
                pct = f" {done * 100 // total}%" if total else ""
                progress(f"{what}{pct} ({done >> 20} MB)")
    tmp.rename(dest)


# ----------------------------------------------------------------- the index

def argos_index(refresh=False) -> list[dict]:
    path = DATA / "index.json"
    if refresh or not path.exists() or time.time() - path.stat().st_mtime > 30 * 86400:
        DATA.mkdir(parents=True, exist_ok=True)
        try:
            req = urllib.request.Request(ARGOS_INDEX, headers={"User-Agent": "fabric-translator"})
            with urllib.request.urlopen(req, timeout=30) as r:
                path.write_bytes(r.read())
        except OSError as e:
            if not path.exists():
                raise
            log("index refresh failed, using the cached one:", e)
    return [p for p in json.loads(path.read_text()) if p.get("type", "translate") == "translate"]


def model_dir(a: str, b: str) -> Path:
    return DATA / "models" / f"{a}_{b}"


def route(a: str, b: str, index: list[dict] | None = None) -> list[tuple[str, str]] | None:
    """The model hops from a to b: direct, or through English."""
    if index is None:
        have = {tuple(p.name.split("_", 1)) for p in (DATA / "models").glob("*_*")}
    else:
        have = {(p["from_code"], p["to_code"]) for p in index}
    if (a, b) in have:
        return [(a, b)]
    if (a, "en") in have and ("en", b) in have:
        return [(a, "en"), ("en", b)]
    return None


def installed_pairs() -> set[tuple[str, str]]:
    return {tuple(p.name.split("_", 1)) for p in (DATA / "models").glob("*_*") if (p / "model").is_dir()}


def langs() -> dict:
    try:
        index = argos_index()
    except OSError:
        index = []
    codes = {p["from_code"] for p in index} | {p["to_code"] for p in index}
    have = installed_pairs()
    have_codes = {c for pair in have for c in pair}
    codes |= have_codes
    out = []
    for c in sorted(codes, key=lambda c: NAMES.get(c, (c,))[0]):
        en, native = NAMES.get(c, (c, c))
        out.append({"code": c, "name": en, "native": native, "installed": c in have_codes})
    return {"langs": out, "pairs": sorted(f"{a}-{b}" for a, b in have)}


# --------------------------------------------------------- installing a pair

def install(a: str, b: str, progress=log) -> None:
    index = argos_index(refresh=True)
    hops = route(a, b, index)
    if not hops:
        raise SystemExit(f"No model path from {a} to {b} (not even through English).")
    byp = {(p["from_code"], p["to_code"]): p for p in index}
    for x, y in hops:
        if (model_dir(x, y) / "model").is_dir():
            continue
        pkg = byp[(x, y)]
        with tempfile.TemporaryDirectory(dir=DATA) as tmp:
            zpath = Path(tmp) / "m.argosmodel"
            download(pkg["links"][0], zpath, f"Model {x}→{y}", progress)
            progress(f"Unpacking model {x}→{y}")
            with zipfile.ZipFile(zpath) as z:
                z.extractall(tmp)
            root = next(p.parent for p in Path(tmp).rglob("sentencepiece.model"))
            dest = model_dir(x, y)
            dest.mkdir(parents=True, exist_ok=True)
            shutil.move(str(root / "model"), dest / "model")
            shutil.move(str(root / "sentencepiece.model"), dest / "sentencepiece.model")
            meta = {k: pkg.get(k) for k in ("from_code", "to_code", "package_version", "links")}
            (dest / "package.json").write_text(json.dumps(meta, indent=1))
    # The dictionary is a bonus: a pair works without one.
    try:
        build_dict(a, b, progress)
    except OSError as e:
        progress(f"No dictionary for {a}-{b} ({e}); sentences only")
    try:
        build_forms(a, progress)
    except OSError as e:
        progress(f"No word forms for {a} ({e})")
    progress("Ready")


def build_dict(a: str, b: str, progress) -> None:
    dest = DATA / "dict" / f"{a}-{b}.db"
    if dest.exists():
        return
    dest.parent.mkdir(parents=True, exist_ok=True)
    wa, wb = WIKDICT_CODE.get(a, a), WIKDICT_CODE.get(b, b)
    with tempfile.TemporaryDirectory(dir=DATA) as tmp:
        raw = Path(tmp) / "raw.sqlite3"
        download(f"{WIKDICT}{wa}-{wb}.sqlite3", raw, f"Dictionary {a}→{b}", progress)
        progress(f"Indexing dictionary {a}→{b}")
        part = Path(tmp) / "dict.db"
        db = sqlite3.connect(part)
        db.executescript("""
            CREATE TABLE entry(key TEXT, written TEXT, trans TEXT, score REAL);
            CREATE VIRTUAL TABLE words USING fts5(key, tokenize='trigram');
        """)
        db.execute("ATTACH ? AS raw", (str(raw),))
        rows = db.execute("SELECT written_rep, trans_list, coalesce(rel_importance, 0) FROM raw.simple_translation")
        db.executemany("INSERT INTO entry VALUES (?,?,?,?)",
                       ((fold(w), w, t, s) for w, t, s in rows if w and t))
        db.execute("INSERT INTO words(key) SELECT DISTINCT key FROM entry")
        db.execute("CREATE INDEX entry_key ON entry(key)")
        db.commit()
        db.execute("DETACH raw")
        db.execute("VACUUM")
        db.close()
        shutil.move(part, dest)


def build_forms(lang: str, progress) -> None:
    dest = DATA / "forms" / f"{lang}.db"
    if dest.exists():
        return
    dest.parent.mkdir(parents=True, exist_ok=True)
    w = WIKDICT_CODE.get(lang, lang)
    with tempfile.TemporaryDirectory(dir=DATA) as tmp:
        raw = Path(tmp) / "raw.sqlite3"
        download(f"{WIKDICT}{w}.sqlite3", raw, f"Word forms {lang}", progress)
        progress(f"Indexing word forms {lang}")
        part = Path(tmp) / "forms.db"
        db = sqlite3.connect(part)
        db.execute("CREATE TABLE form(key TEXT, lemma TEXT, PRIMARY KEY(key, lemma)) WITHOUT ROWID")
        db.execute("ATTACH ? AS raw", (str(raw),))
        rows = db.execute("SELECT DISTINCT other_written, lexentry FROM raw.form WHERE other_written != ''")
        def gen():
            for form, lex in rows:
                # lexentry looks like "deu/laufen__Verb__1"
                lemma = lex.split("/", 1)[-1].split("__", 1)[0].replace("_", " ")
                if form and lemma and fold(form) != fold(lemma):
                    yield fold(form), lemma
        db.executemany("INSERT OR IGNORE INTO form VALUES (?,?)", gen())
        db.commit()
        db.execute("DETACH raw")
        db.execute("VACUUM")
        db.close()
        shutil.move(part, dest)


def remove(a: str, b: str) -> None:
    shutil.rmtree(model_dir(a, b), ignore_errors=True)
    (DATA / "dict" / f"{a}-{b}.db").unlink(missing_ok=True)
    # Forms and shared pivot models stay: other pairs may use them.


# ----------------------------------------------------- English word forms

# WikDict's English file carries no inflected forms, so English gets the
# regular endings by rule and the irregular verbs and plurals from this
# table. Every candidate is only used when the dictionary knows it.
_IRREGULAR = """
arise arose arisen|awake awoke awoken|be was were been am is are|bear bore borne born|beat beaten|
become became|begin began begun|bend bent|bet|bind bound|bite bit bitten|bleed bled|blow blew blown|
break broke broken|breed bred|bring brought|build built|burn burnt|buy bought|catch caught|
choose chose chosen|come came|cost|creep crept|cut|deal dealt|dig dug|do did done does|draw drew drawn|
dream dreamt|drink drank drunk|drive drove driven|eat ate eaten|fall fell fallen|feed fed|feel felt|
fight fought|find found|flee fled|fly flew flown flies|forbid forbade forbidden|forget forgot forgotten|
forgive forgave forgiven|freeze froze frozen|get got gotten|give gave given|go went gone goes|
grind ground|grow grew grown|hang hung|have had has|hear heard|hide hid hidden|hit|hold held|hurt|
keep kept|kneel knelt|know knew known|lay laid|lead led|lean leant|leap leapt|learn learnt|leave left|
lend lent|let|lie lay lain|light lit|lose lost|make made|mean meant|meet met|pay paid|put|quit|
read|ride rode ridden|ring rang rung|rise rose risen|run ran|say said|see saw seen|seek sought|
sell sold|send sent|set|shake shook shaken|shine shone|shoot shot|show shown|shrink shrank shrunk|
shut|sing sang sung|sink sank sunk|sit sat|sleep slept|slide slid|speak spoke spoken|speed sped|
spend spent|spin spun|spit spat|split|spread|spring sprang sprung|stand stood|steal stole stolen|
stick stuck|sting stung|stink stank stunk|strike struck|swear swore sworn|sweep swept|swim swam swum|
swing swung|take took taken|teach taught|tear tore torn|tell told|think thought|throw threw thrown|
understand understood|wake woke woken|wear wore worn|weep wept|win won|wind wound|write wrote written|
man men|woman women|child children|foot feet|tooth teeth|mouse mice|goose geese|person people|
ox oxen|louse lice|die dice|leaf leaves|knife knives|wife wives|life lives|half halves|wolf wolves|
good better best|bad worse worst|far further furthest farther farthest|little less least|many more most
"""
_IRREG: dict[str, list[str]] = {}
for _group in _IRREGULAR.replace("\n", "").split("|"):
    _w = _group.split()
    if _w:
        for _f in _w[1:]:
            _IRREG.setdefault(_f, []).append(_w[0])


def english_lemmas(word: str) -> list[str]:
    w = word.lower()
    out = list(_IRREG.get(w, []))
    def add(x):
        if len(x) >= 2 and x not in out:
            out.append(x)
    if w.endswith("ies"): add(w[:-3] + "y")
    if w.endswith("es"): add(w[:-2])
    if w.endswith("s") and not w.endswith("ss"): add(w[:-1])
    if w.endswith("ied"): add(w[:-3] + "y")
    if w.endswith("ed"):
        add(w[:-2]); add(w[:-1])
        if len(w) > 4 and w[-3] == w[-4]: add(w[:-3])      # stopped -> stop
    if w.endswith("ing"):
        add(w[:-3]); add(w[:-3] + "e")
        if len(w) > 5 and w[-4] == w[-5]: add(w[:-4])      # running -> run
    for suf in ("er", "est"):
        if w.endswith(suf):
            add(w[: -len(suf)]); add(w[: -len(suf)] + "e")
            if w.endswith("i" + suf): add(w[: -len(suf) - 1] + "y")
    return out


# --------------------------------------------------------------- translating

class Translator:
    def __init__(self):
        self.models: dict[tuple[str, str], tuple] = {}
        self.dicts: dict[tuple[str, str], sqlite3.Connection | None] = {}
        self.forms: dict[str, sqlite3.Connection | None] = {}

    def model(self, a, b):
        if (a, b) not in self.models:
            import ctranslate2
            import sentencepiece
            d = model_dir(a, b)
            tr = ctranslate2.Translator(str(d / "model"), device="cpu", compute_type="int8",
                                        inter_threads=1, intra_threads=min(4, os.cpu_count() or 1))
            sp = sentencepiece.SentencePieceProcessor(model_file=str(d / "sentencepiece.model"))
            self.models[(a, b)] = (tr, sp)
        return self.models[(a, b)]

    def _db(self, cache, key, path):
        if key not in cache:
            cache[key] = sqlite3.connect(f"file:{path}?mode=ro", uri=True, check_same_thread=False) if path.exists() else None
        return cache[key]

    def dict(self, a, b):
        return self._db(self.dicts, (a, b), DATA / "dict" / f"{a}-{b}.db")

    def formdb(self, a):
        return self._db(self.forms, a, DATA / "forms" / f"{a}.db")

    # -- dictionary

    def lookup(self, db, key: str, typed: str) -> list[str]:
        rows = db.execute("SELECT written, trans, score FROM entry WHERE key = ? ORDER BY score DESC", (key,)).fetchall()
        # The spelling as typed first ("Essen" the noun before "essen" the verb).
        rows.sort(key=lambda r: (r[0] != typed, -(r[2] or 0)))
        out: list[str] = []
        for _, trans, _ in rows:
            for t in trans.split(" | "):
                t = t.strip()
                if t and not any(same(t, o) for o in out):
                    out.append(t)
        return out

    def lemmas(self, a, key) -> list[str]:
        out: list[str] = []
        db = self.formdb(a)
        if db:
            out = [r[0] for r in db.execute("SELECT lemma FROM form WHERE key = ? LIMIT 4", (key,))]
        # WikDict has no inflection data for English: rules and the irregulars.
        if a == "en" and not out:
            out = english_lemmas(key)
        return out

    def correct(self, db, key: str) -> str | None:
        """The closest headword to a misspelt single word, or None."""
        if len(key) < 4 or " " in key:
            return None
        # Typos rarely hit the first letter; requiring it keeps a correct word
        # of the other language ("running" in German) from being "corrected".
        limit = 1 if len(key) <= 7 else 2
        grams = {key[i:i + 3] for i in range(len(key) - 2)}
        q = " OR ".join('"' + g.replace('"', '""') + '"' for g in grams)
        try:
            cands = db.execute("SELECT key FROM words WHERE words MATCH ? ORDER BY rank LIMIT 300", (q,)).fetchall()
        except sqlite3.OperationalError:
            return None
        best = None
        for (c,) in cands:
            if " " in c or c[0] != key[0]:
                continue
            d = osa(key, c, limit)
            if d <= limit:
                imp = db.execute("SELECT max(score) FROM entry WHERE key = ?", (c,)).fetchone()[0] or 0
                rank = (d, -imp)
                if best is None or rank < best[0]:
                    best = (rank, c)
        return best[1] if best else None

    # -- machine translation

    def mt(self, a, b, text, n=ALTERNATIVES) -> list[str]:
        hops = route(a, b)
        if not hops:
            return []
        parts = [p for p in re.split(r"(?<=[.!?…])\s+", text) if p]
        for i, (x, y) in enumerate(hops):
            tr, sp = self.model(x, y)
            last = i == len(hops) - 1
            res = tr.translate_batch([sp.encode(p, out_type=str) for p in parts],
                                     beam_size=max(4, n if last else 1),
                                     num_hypotheses=n if last else 1,
                                     max_decoding_length=512)
            if last:
                per = [[sp.decode(h) for h in r.hypotheses] for r in res]
            else:
                parts = [sp.decode(r.hypotheses[0]) for r in res]
        # Alternative k: every sentence's k-th hypothesis (its best where it has fewer).
        out: list[str] = []
        for k in range(n):
            s = " ".join(h[min(k, len(h) - 1)] for h in per)
            if not any(same(s, o) for o in out):
                out.append(s)
        return out

    # -- the entry point

    def translate(self, a: str, b: str, text: str) -> dict:
        text = " ".join(text.split())[:MAX_CHARS]
        if not text:
            return {"results": [], "source": "", "note": ""}
        if a == b:
            return {"results": [text], "source": "same", "note": ""}
        if not route(a, b):
            return {"results": [], "source": "", "note": f"{a}→{b} is not installed", "missing": True}

        results: list[str] = []
        note, source, mt_text = "", "mt", text
        db = self.dict(a, b)
        bare = text.strip(" .!?¿¡,;:\"'«»„“”")
        words = bare.split()
        if db and bare and len(words) <= 5:
            key = fold(bare)
            results = self.lookup(db, key, bare)
            if results:
                source = "dict"
            elif len(words) == 1:
                for lemma in self.lemmas(a, key):
                    hits = self.lookup(db, fold(lemma), lemma)
                    if hits:
                        results += [h for h in hits if not any(same(h, o) for o in results)]
                        note = f"{bare} → {lemma}"
                        source = "dict"
                if not results:
                    fixed = self.correct(db, key)
                    if fixed:
                        # The headword as the dictionary spells it, not its key.
                        written = db.execute("SELECT written FROM entry WHERE key = ? ORDER BY score DESC LIMIT 1",
                                             (fixed,)).fetchone()[0]
                        results = self.lookup(db, fixed, written)
                        if results:
                            note = f"Did you mean: {written}"
                            source, mt_text = "dict", written

        # The model's alternatives follow the dictionary's; alone for sentences.
        # After a dictionary hit only the model's best guess: it adds what a
        # dictionary of lemmas lacks ("lief" -> "ran"); its further beams for
        # a single word are mostly noise.
        n_dict = len(results)
        try:
            hyps = self.mt(a, b, mt_text)
            for h in hyps[:1] if source == "dict" else hyps:
                if not any(same(h, o) for o in results):
                    results.append(h)
        except Exception as e:  # a broken model must not take the dictionary down
            log("mt failed:", e)
            if not results:
                return {"results": [], "source": "", "note": f"Translation failed: {e}"}
        if source != "dict":
            results = results[:ALTERNATIVES]
        # Per alternative where it came from, for the UI's footer.
        origins = ["dictionary" if i < n_dict else "model" for i in range(len(results))]
        return {"results": results, "origins": origins, "source": source, "note": note}


def serve() -> None:
    import select
    t = Translator()
    while True:
        ready, _, _ = select.select([sys.stdin], [], [], IDLE_EXIT)
        if not ready:
            return
        line = sys.stdin.readline()
        if not line:
            return
        try:
            req = json.loads(line)
        except json.JSONDecodeError:
            continue
        rid = req.get("id")
        try:
            op = req.get("op")
            if op == "translate":
                out = t.translate(req["from"], req["to"], req.get("text", ""))
            elif op == "langs":
                out = langs()
            elif op == "reload":
                t = Translator()
                out = {}
            else:
                out = {"error": f"unknown op {op!r}"}
        except Exception as e:
            out = {"error": str(e)}
        out["id"] = rid
        print(json.dumps(out, ensure_ascii=False), flush=True)


def main(argv: list[str]) -> int:
    if not argv or argv[0] in ("-h", "--help"):
        print(__doc__)
        return 0
    cmd, args = argv[0], argv[1:]
    if cmd == "serve":
        serve()
    elif cmd == "translate" and len(args) >= 3:
        r = Translator().translate(args[0], args[1], " ".join(args[2:]))
        print(json.dumps(r, ensure_ascii=False, indent=1))
    elif cmd == "install" and len(args) == 2:
        DATA.mkdir(parents=True, exist_ok=True)
        install(args[0], args[1], progress=lambda m: print(m, flush=True))
    elif cmd == "remove" and len(args) == 2:
        remove(*args)
    elif cmd == "langs":
        print(json.dumps(langs(), ensure_ascii=False, indent=1))
    else:
        print(__doc__, file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
