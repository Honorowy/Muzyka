#!/usr/bin/env python3
"""Odświeża songs.json w jednym przebiegu.

Co robi:
  1. dopisuje nowe pliki z songs/ (tagi ID3), usuwa wpisy bez pliku,
     wykonawcę bierze z tagów, a gdy ich brak - z nazwy pliku "Wykonawca - Tytuł.mp3",
  2. stosuje poprawki wykonawców z artists.json,
  3. dopisuje czas trwania (`dur`, w sekundach) i datę dodania (`added`),
  4. szuka okładek: najpierw w tagach MP3, potem w iTunes i Deezer;
     z tego samego dopasowania uzupełnia nazwę albumu, jeśli jest tylko "Album",
  5. dopisuje do adresu okładki wersję (`covers/x.jpg?v=<hash>`), żeby
     po podmianie pliku przeglądarka nie pokazywała starej z cache.

Użycie:  python scripts/update_songs.py [--no-online]
Wymaga:  pip install mutagen pillow
"""
import hashlib
import json
import os
import re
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
DONE_JSON = f"{COVERS_DIR}/_done.json"  # sprawdzone kombinacje plik|wykonawca|tytuł
REPORT = "covers_report.txt"
DONE_VER = "v3"  # zmiana wersji = ponowne sprawdzenie utworów (np. pod kątem albumu)
ONLY_KNOWN_ARTIST = True  # dopasowanie po samym tytule bywa błędne
EXTS = (".mp3",)
KEY_ORDER = ["file", "title", "artist", "album", "dur", "added", "cover"]
ONLINE = "--no-online" not in sys.argv
GENERIC_ALBUM = ("", "Album")

os.makedirs(COVERS_DIR, exist_ok=True)


def load_json(path, default):
    try:
        with open(path, encoding="utf-8") as f:
            return json.load(f)
    except (FileNotFoundError, json.JSONDecodeError):
        return default


def stem(path):
    return os.path.splitext(os.path.basename(path))[0]


def split_name(title, artist):
    """Brak wykonawcy w tagach: "Wykonawca - Tytuł" z nazwy pliku -> (tytuł, wykonawca)."""
    if artist in ("", "Unknown") and " - " in title:
        a, t = [p.strip() for p in title.split(" - ", 1)]
        if a and t:
            return t, a
    return title, artist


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


def main_artist(a):
    return re.split(r",|&|/|\s+(?:feat|ft)\.?\s", a, maxsplit=1, flags=re.I)[0].strip()


def get(url):
    req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0"})
    with urllib.request.urlopen(req, timeout=20) as r:
        return r.read()


def itunes(term):
    q = urllib.parse.urlencode({"term": term, "media": "music", "entity": "song",
                                "limit": 25, "country": "PL"})
    res = json.loads(get("https://itunes.apple.com/search?" + q))["results"]
    time.sleep(3)  # limit API: ok. 20 zapytań na minutę
    return [{"title": r["trackName"], "artist": r["artistName"], "src": "iTunes",
             "album": r.get("collectionName"),
             "art": r["artworkUrl100"].replace("100x100bb", "300x300bb")} for r in res]


def deezer(term):
    q = urllib.parse.urlencode({"q": term, "limit": 25})
    res = json.loads(get("https://api.deezer.com/search?" + q)).get("data", [])
    time.sleep(0.3)
    return [{"title": r["title"], "artist": r["artist"]["name"], "src": "Deezer",
             "album": r["album"].get("title"),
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


def find(title, artist):
    clean = re.sub(r"\(.*?\)|\[.*?\]", "", title).strip()
    queries = [f"{main_artist(artist)} {clean}", clean] if artist else [clean]
    for source in (itunes, deezer):
        for term in queries:
            c = pick(source(term), title, artist)
            if c:
                return c


# ---------- wpisy ----------
def build_entry(path):
    title, artist, album = stem(path), "Unknown", "Album"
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
    return {"file": path.replace("\\", "/"), "title": title, "artist": artist,
            "album": album, "added": int(time.time())}


def duration(path):
    if MP3 is None:
        return None
    try:
        return int(round(MP3(path).info.length))
    except Exception:
        return None


existing = {s["file"]: s for s in load_json(SONGS_JSON, [])}
artists = load_json(ARTISTS_JSON, {})
done = set(load_json(DONE_JSON, []))

# zachowaj istniejące wpisy (z Twoimi poprawkami), usuń te bez pliku
songs = [e for f, e in existing.items() if os.path.exists(f)]

# dodaj nowe pliki
known = {e["file"] for e in songs}
for fname in sorted(os.listdir(SONGS_DIR)):
    path = f"{SONGS_DIR}/{fname}"
    if fname.lower().endswith(EXTS) and path not in known:
        songs.append(build_entry(path))
        print("Nowy utwór:", path)

# wykonawcy z artists.json (tylko tam, gdzie jest jeszcze "Unknown")
for e in songs:
    ov = artists.get(e["file"])
    if ov and "artist" in ov and e.get("artist", "Unknown") in ("", "Unknown"):
        e["artist"] = ov["artist"]
        if "title" in ov and e.get("title") == stem(e["file"]):
            e["title"] = ov["title"]

# nadal bez wykonawcy, a nazwa pliku to "Wykonawca - Tytuł": rozdziel
for e in songs:
    if e.get("artist", "Unknown") in ("", "Unknown") and e.get("title") == stem(e["file"]):
        e["title"], e["artist"] = split_name(e["title"], e.get("artist", "Unknown"))

# adresy okładek bez ?v= (nazwy plików); brakujące pliki odpadają
for e in songs:
    if e.get("cover"):
        p = cover_path(e["cover"])
        if os.path.exists(p):
            e["cover"] = p
        else:
            e.pop("cover")

# czas trwania
for e in songs:
    if not e.get("dur"):
        d = duration(e["file"])
        if d:
            e["dur"] = d

# okładki: najpierw z tagów MP3
for e in songs:
    if "cover" not in e:
        c = extract_cover(e["file"])
        if c:
            e["cover"] = c

# okładki i albumy: potem z internetu
report = []
if ONLINE:
    for e in songs:
        title, artist = guess(e)
        ov = artists.get(e["file"])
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
            out = f"{COVERS_DIR}/{stem(e['file'])}.jpg"
            if r:
                if not has or ov:  # istniejącej okładki (np. z tagów) nie nadpisuj
                    save_cover_image(get(r["art"]), out)
                    e["cover"] = out
                if need_album and r.get("album"):
                    e["album"] = r["album"]
                report.append(f"OK       {e['file']}  ->  {r['artist']} - {r['title']}"
                              f"  [{r['src']}]  album: {e['album']}")
            elif has and ov and ov.get("reset_cover"):
                os.remove(e["cover"])
                e.pop("cover", None)
                report.append(f"USUNIĘTO {e['file']}  (stara okładka była błędna, nowej nie znaleziono)")
            elif has:
                report.append(f"ZOSTAWIONO {e['file']}  (nie znaleziono dopasowania w sieci)")
            else:
                report.append(f"BRAK     {e['file']}")
            done.add(key)
        except Exception as ex:  # błąd sieci: spróbuje przy następnym uruchomieniu
            report.append(f"BŁĄD     {e['file']}  ({ex})")
            time.sleep(5)
        print(report[-1])

# wersje okładek i stała kolejność pól
out = []
for e in songs:
    if e.get("cover"):
        e["cover"] = cover_url(e["cover"])
    out.append({k: e[k] for k in KEY_ORDER if k in e} |
               {k: v for k, v in e.items() if k not in KEY_ORDER})

with open(SONGS_JSON, "w", encoding="utf-8") as f:
    json.dump(out, f, ensure_ascii=False, indent=2)
    f.write("\n")
with open(DONE_JSON, "w", encoding="utf-8") as f:
    json.dump(sorted(done), f, ensure_ascii=False, indent=1)
if report:  # pusty raport nie nadpisuje poprzedniego
    with open(REPORT, "w", encoding="utf-8") as f:
        f.write("\n".join(report) + "\n")

unknown = [e["file"] for e in out if e.get("artist", "Unknown") in ("", "Unknown")]
if unknown:
    print("\nBez wykonawcy (uzupełnij tagi albo artists.json):")
    for f in unknown:
        print("  ", f)

print(f"Utwory: {len(out)}, z okładką: {sum('cover' in e for e in out)}, "
      f"z czasem trwania: {sum('dur' in e for e in out)}, bez wykonawcy: {len(unknown)}")
