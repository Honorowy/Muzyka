import json
import os
from mutagen.easyid3 import EasyID3

SONGS_DIR = "songs"
OUT = "songs.json"
EXTS = (".mp3",)

def load_existing():
    try:
        with open(OUT, encoding="utf-8") as f:
            return {s["file"]: s for s in json.load(f)}
    except (FileNotFoundError, json.JSONDecodeError):
        return {}

def build_entry(path):
    name = os.path.splitext(os.path.basename(path))[0]
    title, artist, album = name, "Unknown", "Album"
    try:
        tags = EasyID3(path)
        title = tags.get("title", [title])[0]
        artist = tags.get("artist", [artist])[0]
        album = tags.get("album", [album])[0]
    except Exception:
        pass  # brak tagów, zostają wartości z nazwy pliku
    return {"file": path.replace("\\", "/"), "title": title,
            "artist": artist, "album": album}

existing = load_existing()
result = []

# zachowaj kolejność istniejących, usuń te, których pliku już nie ma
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

with open(OUT, "w", encoding="utf-8") as f:
    json.dump(result, f, ensure_ascii=False, indent=2)
    f.write("\n")
