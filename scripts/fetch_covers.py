import json, os, re, time, unicodedata
import urllib.parse, urllib.request

SONGS_JSON = "songs.json"
ARTISTS_JSON = "artists.json"
DONE_JSON = "covers/_done.json"  # sprawdzone kombinacje plik|wykonawca|tytuł
COVERS_DIR = "covers"
DONE_VER = "v2"  # zmiana wersji = ponowne sprawdzenie utworów bez okładki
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


def itunes(term):
    q = urllib.parse.urlencode({"term": term, "media": "music", "entity": "song",
                                "limit": 25, "country": "PL"})
    res = json.loads(get("https://itunes.apple.com/search?" + q))["results"]
    time.sleep(3)  # limit API: ok. 20 zapytań na minutę
    return [{"title": r["trackName"], "artist": r["artistName"], "src": "iTunes",
             "art": r["artworkUrl100"].replace("100x100bb", "300x300bb")} for r in res]


def deezer(term):
    q = urllib.parse.urlencode({"q": term, "limit": 25})
    res = json.loads(get("https://api.deezer.com/search?" + q)).get("data", [])
    time.sleep(0.3)
    return [{"title": r["title"], "artist": r["artist"]["name"], "src": "Deezer",
             "art": r["album"].get("cover_big") or r["album"].get("cover_medium")}
            for r in res if r.get("album")]


def guess(e):
    title, artist = e["title"], e.get("artist", "Unknown")
    if artist == "Unknown" and " - " in title:
        artist, title = [p.strip() for p in title.split(" - ", 1)]
    return title, (None if artist == "Unknown" else artist)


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
    key = f'{DONE_VER}|{e["file"]}|{artist}|{title}'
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
                f.write(get(r["art"]))
            e["cover"] = out
            report.append(f"OK       {e['file']}  ->  {r['artist']} - {r['title']}  [{r['src']}]")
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
