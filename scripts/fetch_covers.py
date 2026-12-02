import json, os, re, time, unicodedata
import urllib.parse, urllib.request

SONGS_JSON = "songs.json"
COVERS_DIR = "covers"
ONLY_KNOWN_ARTIST = False  # True = pomija utwory z wykonawcą "Unknown"
os.makedirs(COVERS_DIR, exist_ok=True)


def norm(s):
    s = re.sub(r"\(.*?\)|\[.*?\]", " ", s)  # (feat. ...), [Official Audio]
    s = s.replace("ł", "l").replace("Ł", "L")
    s = "".join(c for c in unicodedata.normalize("NFD", s) if not unicodedata.combining(c))
    return re.sub(r"[^a-z0-9]+", " ", s.lower()).strip()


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
    for r in search(f"{artist} {title}" if artist else title):
        if norm(r["trackName"]) != t:
            continue
        if artist:
            a, b = norm(artist), norm(r["artistName"])
            if a not in b and b not in a:
                continue
        return r


with open(SONGS_JSON, encoding="utf-8") as f:
    songs = json.load(f)

report = []
for e in songs:
    if e.get("cover") and os.path.exists(e["cover"]):
        continue
    title, artist = guess(e)
    if ONLY_KNOWN_ARTIST and not artist:
        continue
    try:
        r = find(title, artist)
        time.sleep(3)  # limit API: ok. 20 zapytań na minutę
        if not r:
            report.append(f"BRAK     {e['file']}")
            continue
        stem = os.path.splitext(os.path.basename(e["file"]))[0]
        out = f"{COVERS_DIR}/{stem}.jpg"
        with open(out, "wb") as f:
            f.write(get(r["artworkUrl100"].replace("100x100bb", "300x300bb")))
        e["cover"] = out
        flag = "OK      " if artist else "SPRAWDŹ "
        report.append(f"{flag} {e['file']}  ->  {r['artistName']} - {r['trackName']}")
    except Exception as ex:
        report.append(f"BŁĄD     {e['file']}  ({ex})")
        time.sleep(5)
    print(report[-1])

with open(SONGS_JSON, "w", encoding="utf-8") as f:
    json.dump(songs, f, ensure_ascii=False, indent=2)
    f.write("\n")
with open("covers_report.txt", "w", encoding="utf-8") as f:
    f.write("\n".join(report) + "\n")
