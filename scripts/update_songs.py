import json
import os
import re
import time
import unicodedata
import urllib.parse
import urllib.request
from io import BytesIO

from mutagen.easyid3 import EasyID3
from mutagen.id3 import ID3
from PIL import Image

SONGS_DIR = "songs"
COVERS_DIR = "covers"
OUT = "songs.json"
CHECKED = f"{COVERS_DIR}/_checked.json"  # utwory, dla których online nic nie znaleziono
EXTS = (".mp3",)

os.makedirs(COVERS_DIR, exist_ok=True)


def load_json(path, default):
    try:
        with open(path, encoding="utf-8") as f:
            return json.load(f)
    except (FileNotFoundError, json.JSONDecodeError):
        return default


def save_cover_image(data, out):
    img = Image.open(BytesIO(data)).convert("RGB")
    img.thumbnail((300, 300))
    img.save(out, "JPEG", quality=80)


def extract_cover(path):
    """Okładka z tagów MP3 -> covers/<nazwa>.jpg (max 300 px)."""
    stem = os.path.splitext(os.path.basename(path))[0]
    out = f"{COVERS_DIR}/{stem}.jpg"
    if os.path.exists(out):
        return out
    try:
        pics = ID3(path).getall("APIC")
        if not pics:
            return None
        save_cover_image(pics[0].data, out)
        return out
    except Exception:
        return None


# ---------- okładki z internetu (Deezer, bez klucza API) ----------
def norm(s):
    s = unicodedata.normalize("NFD", s).replace("ł", "l").replace("Ł", "L")
    s = "".join(c for c in s if not unicodedata.combining(c))
    return re.sub(r"[^a-z0-9]+", "", s.lower())


def clean_title(t):
    t = re.sub(r"\((?:feat|ft|prod)[^)]*\)", "", t, flags=re.I)
    t = re.sub(r"\s+(?:feat|ft)\.?\s.*$", "", t, flags=re.I)
    return t.strip()


def main_artist(a):
    return re.split(r",|&|/|\s+(?:feat|ft)\.?\s", a, maxsplit=1, flags=re.I)[0].strip()


def title_ok(want, got):
    nw, ng = norm(want), norm(got)
    if not nw or not ng:
        return False
    if nw == ng:
        return True
    return len(nw) >= 5 and (nw in ng or ng in nw)


def find_online_cover(artist, title):
    """Zwraca URL okładki tylko przy pewnym dopasowaniu wykonawcy i tytułu."""
    a, t = main_artist(artist), clean_title(title)
    q = f'artist:"{a}" track:"{t}"'
    url = "https://api.deezer.com/search?limit=5&q=" + urllib.parse.quote(q)
    req = urllib.request.Request(url, headers={"User-Agent": "muzyka-covers"})
    with urllib.request.urlopen(req, timeout=15) as r:
        items = json.load(r).get("data", [])
    na = norm(a)
    for it in items:
        got_artist = norm(it["artist"]["name"])
        if title_ok(t, it["title"]) and (na in got_artist or got_artist in na):
            alb = it.get("album", {})
            return alb.get("cover_big") or alb.get("cover_medium")
    return None


def download(url):
    req = urllib.request.Request(url, headers={"User-Agent": "muzyka-covers"})
    with urllib.request.urlopen(req, timeout=20) as r:
        return r.read()


def build_entry(path):
    name = os.path.splitext(os.path.basename(path))[0]
    title, artist, album = name, "Unknown", "Album"
    try:
        tags = EasyID3(path)
        title = tags.get("title", [title])[0]
        artist = tags.get("artist", [artist])[0]
        album = tags.get("album", [album])[0]
    except Exception:
        pass
    return {"file": path.replace("\\", "/"), "title": title,
            "artist": artist, "album": album}


existing = {s["file"]: s for s in load_json(OUT, [])}
result = []

# zachowaj istniejące wpisy (z Twoimi poprawkami), usuń te bez pliku
for file, entry in existing.items():
    if os.path.exists(file):
        result.append(entry)

# dodaj nowe pliki
known = {e["file"] for e in result}
for fname in sorted(os.listdir(SONGS_DIR)):
    if fname.lower().endswith(EXTS):
        path = f"{SONGS_DIR}/{fname}"
        if path not in known:
            result.append(build_entry(path))

# wykonawcy z artists.json (tylko tam, gdzie jest jeszcze "Unknown")
overrides = load_json("artists.json", {})
for entry in result:
    ov = overrides.get(entry["file"])
    if not ov or "artist" not in ov:
        continue
    if entry.get("artist", "Unknown") in ("", "Unknown"):
        stem = os.path.splitext(os.path.basename(entry["file"]))[0]
        entry["artist"] = ov["artist"]
        if "title" in ov and entry.get("title") == stem:
            entry["title"] = ov["title"]

# okładki: najpierw z tagów MP3
for entry in result:
    if "cover" not in entry:
        cover = extract_cover(entry["file"])
        if cover:
            entry["cover"] = cover

# okładki: potem z internetu, tylko dla znanych wykonawców
checked = set(load_json(CHECKED, []))
found = tried = 0
for entry in result:
    if "cover" in entry or entry.get("artist", "Unknown") in ("", "Unknown"):
        continue
    key = f'{entry["file"]}|{entry["artist"]}|{entry["title"]}'
    if key in checked:
        continue
    tried += 1
    try:
        url = find_online_cover(entry["artist"], entry["title"])
        if url:
            stem = os.path.splitext(os.path.basename(entry["file"]))[0]
            out = f"{COVERS_DIR}/{stem}.jpg"
            save_cover_image(download(url), out)
            entry["cover"] = out
            found += 1
        else:
            checked.add(key)
    except Exception as e:  # błąd sieci: spróbuje przy następnym uruchomieniu
        print("Pominięto", entry["file"], "-", e)
    time.sleep(0.3)

with open(CHECKED, "w", encoding="utf-8") as f:
    json.dump(sorted(checked), f, ensure_ascii=False, indent=1)

print(f"Okładki z internetu: znaleziono {found} z {tried} sprawdzonych")
print(f"Okładki łącznie: {sum('cover' in e for e in result)} z {len(result)} utworów")

with open(OUT, "w", encoding="utf-8") as f:
    json.dump(result, f, ensure_ascii=False, indent=2)
    f.write("\n")
