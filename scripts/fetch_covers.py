import json, os, re, time, unicodedata
import urllib.parse, urllib.request

SONGS_JSON = "songs.json"
ARTISTS_JSON = "artists.json"
DONE_JSON = "covers/_done.json"  # sprawdzone kombinacje plik|wykonawca|tytuł
COVERS_DIR = "covers"
ONLY_KNOWN_ARTIST = True  # pomija utwory bez wykonawcy (dopasowanie po samym tytule bywa błędne)
os.makedirs(COVERS_DIR, exist_ok=True)


def load(path, default):
    try:
        with open(path, encoding="utf-8") as f:
            return json.load(f)
    except (FileNotFoundError, json.JSONDecodeError):
        return default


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


def search(term):
    q = urllib.parse.urlencode({"term": term, "media": "music", "entity": "song",
                                "limit": 10, "country": "PL"})
    return json.loads(get("https://itunes.apple.com/search?" + q))["results"]


def guess(e):
    title, artist = e["title"], e.get("artist", "Unknown")
    if artist == "Unknown" and " - " in title:
        artist, title = [p.strip() for p in title.split(" - ", 1)]
    return title, (None if artist == "Unknown" else artist)


def find(title, artist):
    t = norm(title)
    clean = re.sub(r"\(.*?\)|\[.*?\]", "", title).strip()
    a = norm(main_artist(artist)) if artist else None
    for r in search(f"{main_artist(artist)} {clean}" if artist else clean):
        if norm(r["trackName"]) != t:
            continue
        if a:
            b = norm(r["artistName"])
            if a not in b and b not in a:
                continue
        return r


songs = load(SONGS_JSON, [])
artists = load(ARTISTS_JSON, {})
done = set(load(DONE_JSON, []))

# wykonawcy z artists.json (tylko tam, gdzie jest jeszcze "Unknown")
for e in songs:
    ov = artists.get(e["file"])
    if ov and "artist" in ov and e.get("artist", "Unknown") in ("", "Unknown"):
        stem = os.path.splitext(os.path.basename(e["file"]))[0]
        e["artist"] = ov["artist"]
        if "title" in ov and e.get("title") == stem:
            e["title"] = ov["title"]

report = []
for e in songs:
    title, artist = guess(e)
    ov = artists.get(e["file"])
    has = bool(e.get("cover")) and os.path.exists(e["cover"])
    key = f'{e["file"]}|{artist}|{title}'
    if key in done:
        continue
    if has and not ov:
        continue  # okładka jest, a wykonawca nie był korygowany
    if ONLY_KNOWN_ARTIST and not artist:
        continue
    try:
        r = find(title, artist)
        time.sleep(3)  # limit API: ok. 20 zapytań na minutę
        stem = os.path.splitext(os.path.basename(e["file"]))[0]
        out = f"{COVERS_DIR}/{stem}.jpg"
        if r:
            with open(out, "wb") as f:
                f.write(get(r["artworkUrl100"].replace("100x100bb", "300x300bb")))
            e["cover"] = out
            report.append(f"OK       {e['file']}  ->  {r['artistName']} - {r['trackName']}")
        elif has and ov and ov.get("reset_cover"):
            os.remove(e["cover"])
            e.pop("cover", None)
            report.append(f"USUNIĘTO {e['file']}  (stara okładka była błędna, nowej nie znaleziono)")
        elif has:
            report.append(f"ZOSTAWIONO {e['file']}  (nie znaleziono nowej, zostaje stara)")
        else:
            report.append(f"BRAK     {e['file']}")
        done.add(key)
    except Exception as ex:
        report.append(f"BŁĄD     {e['file']}  ({ex})")
        time.sleep(5)
    print(report[-1])

with open(SONGS_JSON, "w", encoding="utf-8") as f:
    json.dump(songs, f, ensure_ascii=False, indent=2)
    f.write("\n")
with open(DONE_JSON, "w", encoding="utf-8") as f:
    json.dump(sorted(done), f, ensure_ascii=False, indent=1)
with open("covers_report.txt", "w", encoding="utf-8") as f:
    f.write("\n".join(report) + "\n")
