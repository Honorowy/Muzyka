#!/usr/bin/env python3
"""Odświeża songs.json w jednym przebiegu.

Utwory MP3 leżą w WYDANIACH (Releases) tego repozytorium - bez limitu 1 GB.
Workflow zapisuje listę plików z wydań do assets.json, a ten skrypt:
  1. dopisuje nowe pliki z wydań (tagi ID3) i usuwa wpisy bez pliku;
     starsze pliki z folderu songs/ nadal działają (stary sposób),
  2. wykonawcę bierze z tagów, a gdy ich brak - z nazwy pliku "Wykonawca - Tytuł.mp3",
  3. stosuje poprawki z artists.json (artist/title/album) - zawsze wygrywają;
     skrypt sam dopisuje tam zgadnięte utwory i miejsca do uzupełnienia (nie rusza istniejących wpisów),
  4. dopisuje czas trwania (`dur`) i datę dodania (`added`),
  5. szuka okładek: najpierw w tagach MP3, potem w iTunes i Deezer;
     z tego samego dopasowania uzupełnia nazwę albumu, jeśli jest tylko "Album",
  6. dopisuje do adresu okładki wersję (`covers/x.jpg?v=<hash>`).
  7. utwory bez wykonawcy rozpoznaje po odcisku dźwięku (AcoustID, gdy jest klucz ACOUSTID_KEY),
     a potem po tytule i czasie trwania (iTunes, Deezer); w songs.json dostają "auto": true,
     dzięki czemu aplikacja pokazuje je w widoku "Do sprawdzenia";
     takie dopasowania trafiają do covers_report.txt jako ZGADNIĘTO - warto je przejrzeć.

Użycie:  python scripts/update_songs.py [--no-online]
Wymaga:  pip install mutagen pillow
"""
import datetime
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import time
import unicodedata
import urllib.parse
import urllib.request
from io import BytesIO

try:
    from mutagen.easyid3 import EasyID3
    from mutagen.id3 import ID3
    from mutagen.mp3 import MP3
except ImportError:
    EasyID3 = ID3 = MP3 = None
    print("UWAGA: brak biblioteki mutagen - pomijam tagi, okładki z tagów i czas trwania")
try:
    from PIL import Image
except ImportError:
    Image = None
    print("UWAGA: brak biblioteki pillow - okładki zapisuję bez zmniejszania")

SONGS_DIR = "songs"
COVERS_DIR = "covers"
SONGS_JSON = "songs.json"
ARTISTS_JSON = "artists.json"
ASSETS_JSON = "assets.json"      # lista plików z wydań (robi ją workflow)
CACHE_DIR = ".asset_cache"       # tu lądują pobrane nowe pliki (nie trafia do repozytorium)
DONE_JSON = f"{COVERS_DIR}/_done.json"  # sprawdzone kombinacje plik|wykonawca|tytuł
REPORT = "covers_report.txt"
DONE_VER = "v6"  # zmiana wersji = ponowne sprawdzenie utworów (np. pod kątem albumu)
ONLY_KNOWN_ARTIST = True  # dopasowanie po samym tytule bywa błędne
EXTS = (".mp3",)
KEY_ORDER = ["file", "title", "artist", "album", "dur", "added", "cover"]
ONLINE = "--no-online" not in sys.argv
GENERIC_ALBUM = ("", "Album")
ACOUSTID_KEY = os.environ.get("ACOUSTID_KEY", "")  # darmowy klucz z acoustid.org (opcjonalny)

os.makedirs(COVERS_DIR, exist_ok=True)
os.makedirs(CACHE_DIR, exist_ok=True)


def load_json(path, default):
    try:
        with open(path, encoding="utf-8") as f:
            return json.load(f)
    except (FileNotFoundError, json.JSONDecodeError):
        return default


def stem(path):
    return os.path.splitext(os.path.basename(path))[0]


def is_url(f):
    return f.startswith(("http://", "https://"))


def entry_name(file):
    """Nazwa pliku bez rozszerzenia - także dla adresów z wydań."""
    if is_url(file):
        base = urllib.parse.unquote(os.path.basename(urllib.parse.urlparse(file).path))
        return os.path.splitext(base)[0]
    return stem(file)


# GitHub zamienia w nazwach "[kod]" na "_kod_" (kod z YouTube = 11 znaków) - obcinamy go
YT_ID = re.compile(r"[._\s]*_[A-Za-z0-9_-]{11}_$")


def legacy_title(file):
    """Tytuł wyliczany starą metodą (z kodem YouTube) - do rozpoznania wpisów, których nikt nie poprawiał."""
    n = entry_name(file)
    if is_url(file):
        n = re.sub(r"\s+", " ", n.replace(".", " ").replace("_", " ")).strip()
    return n


def default_title(file):
    """Tytuł, gdy brak tagów. GitHub zamienia spacje w nazwach plików na kropki - cofamy to."""
    n = entry_name(file)
    if is_url(file):
        cut = YT_ID.sub("", n)
        if cut.strip("._ "):
            n = cut
        n = re.sub(r"\s+", " ", n.replace(".", " ").replace("_", " ")).strip()
    return n


def split_name(title, artist):
    """Brak wykonawcy w tagach: "Wykonawca - Tytuł" z nazwy pliku -> (tytuł, wykonawca)."""
    if artist in ("", "Unknown") and " - " in title:
        a, t = [p.strip() for p in title.split(" - ", 1)]
        if a and t:
            return t, a
    return title, artist


def parse_time(s):
    try:
        return int(datetime.datetime.fromisoformat(s.replace("Z", "+00:00")).timestamp())
    except Exception:
        return int(time.time())


# ---------- okładki ----------
def save_cover_image(data, out):
    if Image is None:
        with open(out, "wb") as f:
            f.write(data)
        return
    img = Image.open(BytesIO(data)).convert("RGB")
    img.thumbnail((300, 300))
    img.save(out, "JPEG", quality=80)


def extract_cover(path):
    """Okładka z tagów MP3 -> covers/<nazwa>.jpg (max 300 px)."""
    out = f"{COVERS_DIR}/{stem(path)}.jpg"
    if os.path.exists(out):
        return out
    if ID3 is None:
        return None
    try:
        pics = ID3(path).getall("APIC")
        if not pics:
            return None
        save_cover_image(pics[0].data, out)
        return out
    except Exception:
        return None


def cover_path(url):
    return url.split("?", 1)[0]


def cover_url(path):
    """covers/x.jpg -> covers/x.jpg?v=<8 znaków md5 pliku>."""
    with open(path, "rb") as f:
        return f"{path}?v={hashlib.md5(f.read()).hexdigest()[:8]}"


# ---------- wyszukiwanie okładek online (iTunes, Deezer; bez klucza API) ----------
def norm(s):
    s = re.sub(r"\(.*?\)|\[.*?\]", " ", s)  # (feat. ...), [Official Audio]
    s = s.replace("ł", "l").replace("Ł", "L")
    s = "".join(c for c in unicodedata.normalize("NFD", s) if not unicodedata.combining(c))
    return re.sub(r"[^a-z0-9]+", " ", s.lower()).strip()


def loose(s):
    """Klucz do łączenia tego samego utworu: bez polskich znaków, spacji, kropek, nawiasów."""
    s = s.replace("ł", "l").replace("Ł", "L")
    s = "".join(c for c in unicodedata.normalize("NFD", s) if not unicodedata.combining(c))
    return re.sub(r"[^a-z0-9]+", "", s.lower())


def main_artist(a):
    return re.split(r",|&|/|\s+(?:feat|ft)\.?\s", a, maxsplit=1, flags=re.I)[0].strip()


def get(url):
    req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0"})
    with urllib.request.urlopen(req, timeout=60) as r:
        return r.read()


def itunes(term):
    q = urllib.parse.urlencode({"term": term, "media": "music", "entity": "song",
                                "limit": 25, "country": "PL"})
    res = json.loads(get("https://itunes.apple.com/search?" + q))["results"]
    time.sleep(3)  # limit API: ok. 20 zapytań na minutę
    return [{"title": r["trackName"], "artist": r["artistName"], "src": "iTunes",
             "album": r.get("collectionName"),
             "dur": (r.get("trackTimeMillis") or 0) / 1000,
             "art": r["artworkUrl100"].replace("100x100bb", "300x300bb")} for r in res]


def deezer(term):
    q = urllib.parse.urlencode({"q": term, "limit": 25})
    res = json.loads(get("https://api.deezer.com/search?" + q)).get("data", [])
    time.sleep(0.3)
    return [{"title": r["title"], "artist": r["artist"]["name"], "src": "Deezer",
             "album": r["album"].get("title"),
             "dur": r.get("duration") or 0, "rank": r.get("rank") or 0,
             "art": r["album"].get("cover_big") or r["album"].get("cover_medium")}
            for r in res if r.get("album")]


def guess(e):
    title, artist = e["title"], e.get("artist", "Unknown")
    if artist == "Unknown" and " - " in title:
        artist, title = [p.strip() for p in title.split(" - ", 1)]
    return title, (None if artist in ("", "Unknown") else artist)


ALT = re.compile(r"remix|live|na żywo|akustycz|acoustic|radio edit|version|wersja|instrumental", re.I)


def pick(cands, title, artist):
    """Tytuł musi się zgadzać, wykonawca też (jeśli znany). Oryginał ma pierwszeństwo przed remiksem/live."""
    t = norm(title)
    a = norm(main_artist(artist)) if artist else None
    best = None
    for c in cands:
        if not c["art"] or norm(c["title"]) != t:
            continue
        if a:
            b = norm(c["artist"])
            if a not in b and b not in a:
                continue
        raw = c["title"]
        penalty = 2 if ALT.search(raw) else (1 if re.search(r"[(\[]", raw) else 0)
        if best is None or penalty < best[0]:
            best = (penalty, c)
    return best[1] if best else None


# dopiski z YouTube, które nie są częścią tytułu
NOISE = re.compile(r"\b(?:official\s+(?:music\s+)?(?:audio|video|lyric\s+video)|explicit\s+version|"
                   r"bonus\s+track|remastered|lyrics?|hd|audio)\b", re.I)
# wersje, których nie chcemy (covery, instrumentale, przeróbki)
BAD = re.compile(r"instrumental|karaoke|8[- ]?bit|piano|nightcore|slowed|sped up|speed up|tribute|"
                 r"originally performed|made famous|lullaby|meditation|arrangement|\b8d\b|chiptune|"
                 r"gamechops|cover|remix|\blive\b|acoustic|radio edit|workout|study|relax|orchestra", re.I)


def strip_noise(t):
    return re.sub(r"\s+", " ", NOISE.sub(" ", t)).strip()


def fingerprint(path):
    """(czas trwania, odcisk) z fpcalc (pakiet libchromaprint-tools) albo None."""
    try:
        out = subprocess.run(["fpcalc", "-json", path], capture_output=True, text=True, timeout=90)
        j = json.loads(out.stdout)
        return int(j["duration"]), j["fingerprint"]
    except Exception:
        return None


def acoustid_lookup(path, min_score=0.85):
    """Rozpoznanie utworu po odcisku dźwięku. Zwraca słownik jak z iTunes/Deezer albo None."""
    fp = fingerprint(path)
    if not fp or not ACOUSTID_KEY:
        return None
    dur, fing = fp
    data = urllib.parse.urlencode({"client": ACOUSTID_KEY, "meta": "recordings releasegroups",
                                   "duration": dur, "fingerprint": fing}).encode()
    req = urllib.request.Request("https://api.acoustid.org/v2/lookup", data=data,
                                 headers={"User-Agent": "Mozilla/5.0"})
    with urllib.request.urlopen(req, timeout=40) as r:
        res = json.loads(r.read())
    time.sleep(0.4)  # limit API: 3 zapytania na sekundę
    best = None
    for r in res.get("results", []):
        score = r.get("score", 0)
        if score < min_score:
            continue
        for rec in r.get("recordings", []):
            artists_ = rec.get("artists") or []
            if not rec.get("title") or not artists_:
                continue
            parts = []
            for i, a in enumerate(artists_):
                parts.append(a["name"])
                if i < len(artists_) - 1:
                    parts.append(a.get("joinphrase") or ", ")
            groups = rec.get("releasegroups") or []
            albums = [g for g in groups if g.get("type") == "Album"] or groups
            cand = {"title": rec["title"], "artist": "".join(parts), "src": "AcoustID",
                    "album": albums[0].get("title") if albums else None, "score": score}
            if best is None or cand["score"] > best["score"]:
                best = cand
    return best


def core(t):
    """Tytuł bez dopisku feat., nawiasów i dopisków z YouTube, do porównań."""
    t = re.sub(r"\s+(?:feat|ft)\.?\s.*$", "", strip_noise(t), flags=re.I)
    return norm(t)


def find_by_duration(title, dur, tol=3):
    """Wykonawca nieznany: tytuł musi się zgadzać, a czas trwania różnić o najwyżej `tol` s.
    Covery, instrumentale i przeróbki odpadają. Z pasujących Deezer daje najpopularniejszy
    (oryginał, nie cover), a dopiero gdy go brak, szukamy wśród najlepszych trafień iTunes."""
    clean = re.sub(r"\(.*?\)|\[.*?\]", "", strip_noise(title)).strip()
    want = core(title)
    if len(want) < 3:
        return None
    stripped = re.sub(r"\s+(?:feat|ft)\.?\s.*$", "", clean, flags=re.I).strip()
    queries = [clean] + ([stripped] if stripped and stripped != clean else [])
    file_bad = bool(BAD.search(title))

    def ok(c):
        if not c["art"] or not c.get("dur") or core(c["title"]) != want:
            return False
        if abs(c["dur"] - dur) > tol:
            return False
        if not file_bad and BAD.search(f"{c['title']} {c.get('album') or ''} {c['artist']}"):
            return False
        return True

    best = None
    for term in queries:
        for c in deezer(term):
            if ok(c) and (best is None or c.get("rank", 0) > best.get("rank", 0)):
                best = c
        if best:
            return best
    for term in queries:
        for c in itunes(term)[:5]:
            if ok(c):
                return c


def find(title, artist):
    clean = re.sub(r"\(.*?\)|\[.*?\]", "", title).strip()
    queries = [f"{main_artist(artist)} {clean}", clean] if artist else [clean]
    for source in (itunes, deezer):
        for term in queries:
            c = pick(source(term), title, artist)
            if c:
                return c


# ---------- wpisy ----------
def build_entry(path, file=None, added=None):
    """path - plik na dysku (do tagów), file - wartość pola "file" w songs.json."""
    file = file or path
    title, artist, album = default_title(file), "Unknown", "Album"
    if EasyID3 is not None:
        try:
            tags = EasyID3(path)
            title = tags.get("title", [title])[0]
            # kilku wykonawców w tagu (ID3v2.4) -> "A, B, C"
            artist = ", ".join(a for a in tags.get("artist", []) if a) or artist
            album = tags.get("album", [album])[0]
        except Exception:
            pass
    title, artist = split_name(title, artist)
    return {"file": file.replace("\\", "/"), "title": title, "artist": artist,
            "album": album, "added": added or int(time.time())}


def duration(path):
    if MP3 is None:
        return None
    try:
        return int(round(MP3(path).info.length))
    except Exception:
        return None


existing = {s["file"]: s for s in load_json(SONGS_JSON, [])}
artists = load_json(ARTISTS_JSON, {})
if not isinstance(artists, dict):
    artists = {}
auto_found = {}  # file -> (artist, title) zgadnięte w tym przebiegu
artists_dirty = False
done = set(load_json(DONE_JSON, []))
assets = load_json(ASSETS_JSON, [])
asset_by_url = {a["url"]: a for a in assets}


def local_file(file):
    """Plik na dysku runnera (z repozytorium albo z pamięci podręcznej wydań) lub None."""
    if is_url(file):
        a = asset_by_url.get(file)
        if a:
            p = f"{CACHE_DIR}/{a['name']}"
            return p if os.path.exists(p) else None
        return None
    return file if os.path.exists(file) else None


def ensure_local(e):
    """Plik utworu na dysku runnera; dla plików z wydań pobiera go, jeśli jeszcze go nie ma."""
    lf = local_file(e["file"])
    if lf:
        return lf
    a = asset_by_url.get(e["file"])
    if not a:
        return None
    p = f"{CACHE_DIR}/{a['name']}"
    try:
        with open(p, "wb") as f:
            f.write(get(a["url"]))
        return p
    except Exception as ex:
        print("Nie udało się pobrać", a["name"], ex)
        return None


def alive(f):
    if is_url(f):
        return f in asset_by_url or not asset_by_url  # brak listy wydań: nie kasuj wpisów
    return os.path.exists(f)


def base_name(file):
    return urllib.parse.unquote(os.path.basename(urllib.parse.urlparse(file).path))


def override(e):
    """Wpis z artists.json: obsługuje adres, nazwę pliku i dawną ścieżkę songs/nazwa.mp3."""
    name = base_name(e["file"])
    return artists.get(e["file"]) or artists.get(name) or artists.get(f"{SONGS_DIR}/{name}")


# zachowaj istniejące wpisy (z Twoimi poprawkami), usuń te bez pliku
songs = [e for f, e in existing.items() if alive(f)]
known = {e["file"] for e in songs}
asset_keys = {loose(entry_name(a["url"])) for a in assets}

# nowe pliki z folderu songs/ (stary sposób)
if os.path.isdir(SONGS_DIR):
    for fname in sorted(os.listdir(SONGS_DIR)):
        path = f"{SONGS_DIR}/{fname}"
        if fname.lower().endswith(EXTS) and path not in known and loose(stem(fname)) not in asset_keys:
            songs.append(build_entry(path))
            print("Nowy utwór:", path)

# nowe pliki z wydań: pobierz do pamięci podręcznej (tylko nowe), odczytaj tagi
for a in assets:
    if a["url"] in known:
        continue
    p = f"{CACHE_DIR}/{a['name']}"
    try:
        if not os.path.exists(p):
            with open(p, "wb") as f:
                f.write(get(a["url"]))
    except Exception as ex:
        print("Nie udało się pobrać", a["name"], ex)
        continue
    songs.append(build_entry(p, a["url"], parse_time(a.get("added"))))
    print("Nowy utwór (wydanie):", a["name"])

# migracja: ten sam utwór jest w songs/ i w wydaniu -> zostaje wpis z wydania,
# ale z tytułem, wykonawcą, albumem i okładką ze starego wpisu (stary znika)
by_key = {loose(entry_name(e["file"])): e for e in songs if is_url(e["file"])}
drop = set()
for e in songs:
    if is_url(e["file"]):
        continue
    u = by_key.get(loose(entry_name(e["file"])))
    if u is None:
        continue
    if e.get("title"):
        u["title"] = e["title"]
    if e.get("artist", "Unknown") not in ("", "Unknown"):
        u["artist"] = e["artist"]
    if e.get("album", "") not in GENERIC_ALBUM:
        u["album"] = e["album"]
    if e.get("cover"):
        u["cover"] = e["cover"]
    if e.get("dur") and not u.get("dur"):
        u["dur"] = e["dur"]
    drop.add(id(e))
if drop:
    print(f"Połączono z wydaniem (usunięto duplikaty): {len(drop)}")
songs = [e for e in songs if id(e) not in drop]

# wpisy z wydań, których nikt nie poprawiał, a mają w tytule kod YouTube: wylicz tytuł od nowa
for e in songs:
    if is_url(e["file"]) and (e.get("title"), e.get("artist")) == split_name(legacy_title(e["file"]), "Unknown"):
        e["title"], e["artist"] = split_name(default_title(e["file"]), "Unknown")

# jednorazowo: wpisy zgadnięte starszą, mniej dokładną wersją wracają do "bez wykonawcy"
RESET_MARK = "v6|reset"
if RESET_MARK not in done:
    guessed = set()
    try:
        with open(REPORT, encoding="utf-8") as f:
            for line in f:
                if line.startswith("ZGADNIĘTO "):
                    guessed.add(line[len("ZGADNIĘTO "):].split("  ->")[0].strip())
    except FileNotFoundError:
        pass
    n_reset = 0
    for e in songs:
        if entry_name(e["file"]) not in guessed:
            continue
        okey = base_name(e["file"])
        oldov = artists.get(okey)
        if oldov and oldov.get("artist") == e.get("artist"):  # dopisany automatycznie, nie poprawiany
            del artists[okey]
            artists_dirty = True
        e.pop("auto", None)
        e["title"], e["artist"] = split_name(default_title(e["file"]), "Unknown")
        e["album"] = "Album"
        c = e.pop("cover", None)
        if c and cover_path(c) == f"{COVERS_DIR}/{entry_name(e['file'])}.jpg" and os.path.exists(cover_path(c)):
            os.remove(cover_path(c))
        n_reset += 1
    done.add(RESET_MARK)
    print(f"Zresetowano wcześniej zgadnięte wpisy: {n_reset}")

# poprawki ręczne z artists.json zawsze wygrywają (także nad zgadniętymi automatycznie)
for e in songs:
    ov = override(e)
    if ov:
        changed = False
        for k in ("artist", "title", "album"):
            if ov.get(k):
                if e.get(k) != ov[k]:
                    changed = True
                e[k] = ov[k]
        if changed:
            e.pop("auto", None)  # ręcznie poprawione = zatwierdzone

# nadal bez wykonawcy, a nazwa pliku to "Wykonawca - Tytuł": rozdziel
for e in songs:
    if e.get("artist", "Unknown") in ("", "Unknown") and e.get("title") == default_title(e["file"]):
        e["title"], e["artist"] = split_name(e["title"], e.get("artist", "Unknown"))

# adresy okładek bez ?v= (nazwy plików); brakujące pliki odpadają
for e in songs:
    if e.get("cover"):
        p = cover_path(e["cover"])
        if os.path.exists(p):
            e["cover"] = p
        else:
            e.pop("cover")

# czas trwania (tylko gdy plik jest pod ręką; reszta uzupełni się w aplikacji)
for e in songs:
    if not e.get("dur"):
        lf = local_file(e["file"])
        d = duration(lf) if lf else None
        if d:
            e["dur"] = d

# okładki: najpierw z tagów MP3
for e in songs:
    if "cover" not in e:
        lf = local_file(e["file"])
        c = extract_cover(lf) if lf else None
        if c:
            e["cover"] = c

# okładki i albumy: potem z internetu
report = []
if ONLINE and ACOUSTID_KEY and shutil.which("fpcalc"):
    # 0) bez wykonawcy: rozpoznaj po odcisku dźwięku (najdokładniejsze)
    for e in songs:
        if e.get("artist", "Unknown") not in ("", "Unknown"):
            continue
        key = f'{DONE_VER}|F|{e["file"]}'
        if key in done:
            continue
        lf = ensure_local(e)
        if not lf:
            continue
        try:
            r = acoustid_lookup(lf)
            if r:
                e["artist"], e["title"] = r["artist"], r["title"]
                if r.get("album") and e.get("album", "") in GENERIC_ALBUM:
                    e["album"] = r["album"]
                e["auto"] = True
                auto_found[e["file"]] = (e["artist"], e["title"])
                report.append(f"ZGADNIĘTO {entry_name(e['file'])}  ->  {r['artist']} - {r['title']}"
                              f"  [AcoustID, zgodność {r['score']:.2f}]")
            done.add(key)
        except Exception as ex:
            report.append(f"BŁĄD     {entry_name(e['file'])}  (AcoustID: {ex})")
            time.sleep(5)
        if report:
            print(report[-1])

if ONLINE:
    # a) bez wykonawcy: rozpoznaj po tytule + czasie trwania
    for e in songs:
        if e.get("artist", "Unknown") not in ("", "Unknown") or not e.get("dur"):
            continue
        key = f'{DONE_VER}|T|{e["file"]}|{e["title"]}'
        if key in done:
            continue
        try:
            r = find_by_duration(e["title"], e["dur"])
            if r:
                old_title = e["title"]
                e["artist"], e["title"] = r["artist"], r["title"]
                e["auto"] = True
                auto_found[e["file"]] = (e["artist"], e["title"])
                if e.get("album", "") in GENERIC_ALBUM and r.get("album"):
                    e["album"] = r["album"]
                if not e.get("cover") and r.get("art"):
                    out = f"{COVERS_DIR}/{entry_name(e['file'])}.jpg"
                    save_cover_image(get(r["art"]), out)
                    e["cover"] = out
                report.append(f"ZGADNIĘTO {entry_name(e['file'])}  ->  {r['artist']} - {r['title']}"
                              f"  [{r['src']}, różnica czasu {abs(r['dur'] - e['dur']):.0f} s]")
            else:
                report.append(f"NIE ROZPOZNANO {entry_name(e['file'])}")
            done.add(key)
        except Exception as ex:
            report.append(f"BŁĄD     {entry_name(e['file'])}  ({ex})")
            time.sleep(5)
        print(report[-1])

    # b) znany wykonawca: okładka i album
    for e in songs:
        title, artist = guess(e)
        ov = override(e)
        has = bool(e.get("cover"))
        need_album = e.get("album", "") in GENERIC_ALBUM
        key = f'{DONE_VER}|{e["file"]}|{artist}|{title}'
        if key in done:
            continue
        if has and not ov and not need_album:
            continue  # okładka i album są, a wykonawca nie był korygowany
        if ONLY_KNOWN_ARTIST and not artist:
            continue
        try:
            r = find(title, artist)
            out = f"{COVERS_DIR}/{entry_name(e['file'])}.jpg"
            if r:
                if not has or ov:  # istniejącej okładki (np. z tagów) nie nadpisuj
                    save_cover_image(get(r["art"]), out)
                    e["cover"] = out
                if need_album and r.get("album"):
                    e["album"] = r["album"]
                report.append(f"OK       {entry_name(e['file'])}  ->  {r['artist']} - {r['title']}"
                              f"  [{r['src']}]  album: {e['album']}")
            elif has and ov and ov.get("reset_cover"):
                os.remove(e["cover"])
                e.pop("cover", None)
                report.append(f"USUNIĘTO {entry_name(e['file'])}  (stara okładka była błędna, nowej nie znaleziono)")
            elif has:
                report.append(f"ZOSTAWIONO {entry_name(e['file'])}  (nie znaleziono dopasowania w sieci)")
            else:
                report.append(f"BRAK     {entry_name(e['file'])}")
            done.add(key)
        except Exception as ex:  # błąd sieci: spróbuje przy następnym uruchomieniu
            report.append(f"BŁĄD     {entry_name(e['file'])}  ({ex})")
            time.sleep(5)
        print(report[-1])

# wersje okładek i stała kolejność pól
out = []
for e in songs:
    if e.get("cover"):
        e["cover"] = cover_url(e["cover"])
    out.append({k: e[k] for k in KEY_ORDER if k in e} |
               {k: v for k, v in e.items() if k not in KEY_ORDER})

# artists.json: dopisz zgadnięte utwory oraz puste miejsca do uzupełnienia.
# Istniejących wpisów nie ruszamy - Twoje poprawki są bezpieczne.
added_ov = 0
for e in out:
    key = base_name(e["file"])
    if key in artists or e["file"] in artists:
        continue
    if e["file"] in auto_found:
        artists[key] = {"artist": e["artist"], "title": e["title"]}
        # to dopasowanie już sprawdzone - nie szukaj okładki drugi raz
        done.add(f'{DONE_VER}|{e["file"]}|{e["artist"]}|{e["title"]}')
        added_ov += 1
    elif e.get("artist", "Unknown") in ("", "Unknown"):
        artists[key] = {"artist": "", "title": e["title"]}  # uzupełnij "artist"
        added_ov += 1
if added_ov or artists_dirty:
    with open(ARTISTS_JSON, "w", encoding="utf-8") as f:
        json.dump(artists, f, ensure_ascii=False, indent=2)
        f.write("\n")
    print(f"Dopisano do {ARTISTS_JSON}: {added_ov}")

with open(SONGS_JSON, "w", encoding="utf-8") as f:
    json.dump(out, f, ensure_ascii=False, indent=2)
    f.write("\n")
with open(DONE_JSON, "w", encoding="utf-8") as f:
    json.dump(sorted(done), f, ensure_ascii=False, indent=1)
if report:  # pusty raport nie nadpisuje poprzedniego
    with open(REPORT, "w", encoding="utf-8") as f:
        f.write("\n".join(report) + "\n")

unknown = [entry_name(e["file"]) for e in out if e.get("artist", "Unknown") in ("", "Unknown")]
if unknown:
    print("\nBez wykonawcy (uzupełnij tagi albo artists.json):")
    for f in unknown:
        print("  ", f)

print(f"Utwory: {len(out)}, z okładką: {sum('cover' in e for e in out)}, "
      f"z czasem trwania: {sum('dur' in e for e in out)}, bez wykonawcy: {len(unknown)}")
