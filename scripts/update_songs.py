import json
import os
from io import BytesIO

from mutagen.easyid3 import EasyID3
from mutagen.id3 import ID3
from PIL import Image

SONGS_DIR = "songs"
COVERS_DIR = "covers"
OUT = "songs.json"
EXTS = (".mp3",)

os.makedirs(COVERS_DIR, exist_ok=True)


def load_existing():
    try:
        with open(OUT, encoding="utf-8") as f:
            return {s["file"]: s for s in json.load(f)}
    except (FileNotFoundError, json.JSONDecodeError):
        return {}


def extract_cover(path):
    """Zapisuje okładkę z tagów MP3 jako covers/<nazwa>.jpg (max 300 px)."""
    stem = os.path.splitext(os.path.basename(path))[0]
    out = f"{COVERS_DIR}/{stem}.jpg"
    if os.path.exists(out):
        return out
    try:
        pics = ID3(path).getall("APIC")
        if not pics:
            return None
        img = Image.open(BytesIO(pics[0].data)).convert("RGB")
        img.thumbnail((300, 300))
        img.save(out, "JPEG", quality=80)
        return out
    except Exception:
        return None


def build_entry(path):
    name = os.path.splitext(os.path.basename(path))[0]
    title, artist, album = name, "Unknown", "Album"
    if " - " in name:
        artist, title = [p.strip() for p in name.split(" - ", 1)]
    try:
        tags = EasyID3(path)
        title = tags.get("title", [title])[0]
        artist = tags.get("artist", [artist])[0]
        album = tags.get("album", [album])[0]
    except Exception:
        pass
    return {"file": path.replace("\\", "/"), "title": title,
            "artist": artist, "album": album}


existing = load_existing()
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

# uzupełnij okładki tam, gdzie ich jeszcze nie ma
for entry in result:
    if "cover" not in entry:
        cover = extract_cover(entry["file"])
        if cover:
            entry["cover"] = cover

with open(OUT, "w", encoding="utf-8") as f:
    json.dump(result, f, ensure_ascii=False, indent=2)
    f.write("\n")

print(f"Okładki: {sum('cover' in e for e in result)} z {len(result)} utworów")
