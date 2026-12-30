"""Testy skryptu scripts/update_songs.py (bez internetu).

Uruchomienie:  python -m unittest discover -s tests -v
"""
import functools
import http.server
import json
import os
import subprocess
import sys
import tempfile
import threading
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SCRIPT = os.path.join(ROOT, "scripts", "update_songs.py")
B = "https://github.com/Honorowy/Muzyka/releases/download/muzyka-1/"


def load_functions():
    """Wczytuje same funkcje pomocnicze skryptu (część wykonawcza zaczyna się od 'existing =')."""
    src = open(SCRIPT, encoding="utf-8").read().split("existing = {s[")[0]
    ns = {"__name__": "update_songs_test"}
    old = os.getcwd()
    os.chdir(tempfile.mkdtemp())
    try:
        exec(compile(src, SCRIPT, "exec"), ns)
    finally:
        os.chdir(old)
    return ns


NS = load_functions()


def cand(title, artist, album, dur, src="Deezer", rank=0):
    return {"title": title, "artist": artist, "album": album, "dur": dur,
            "art": "x", "src": src, "rank": rank}


class TitleTests(unittest.TestCase):
    def test_youtube_id_removed(self):
        f = B + "10.Freaky.Girls._uDadBkO78ZA_.mp3"
        self.assertEqual(NS["default_title"](f), "10 Freaky Girls")

    def test_id_with_underscores_and_dash(self):
        self.assertEqual(NS["default_title"](B + "Alles.nach.Plan._ONpU_W1_Qeo_.mp3"), "Alles nach Plan")
        self.assertEqual(NS["default_title"](B + "Safari._-UHHJxtkVeA_.mp3"), "Safari")

    def test_only_id_keeps_something(self):
        self.assertTrue(NS["default_title"](B + "_7wDkrVU8qlE_.mp3"))

    def test_split_artist_from_name(self):
        self.assertEqual(NS["split_name"]("Malik - Nowy Utwór", "Unknown"), ("Nowy Utwór", "Malik"))
        self.assertEqual(NS["split_name"]("Botoks", "Unknown"), ("Botoks", "Unknown"))
        self.assertEqual(NS["split_name"]("A - B", "Taco"), ("A - B", "Taco"))

    def test_loose_matches_github_renamed_files(self):
        loose = NS["loose"]
        self.assertEqual(loose("Czarno Biały Świat"), loose("Czarno.Bialy.Swiat"))
        self.assertEqual(loose("Stuku Puku (feat. Suzan)"), loose("Stuku.Puku.feat.Suzan"))


class RecognitionTests(unittest.TestCase):
    def setUp(self):
        self.fake_deezer = {}
        self.fake_itunes = {}
        NS["deezer"] = lambda t: self.fake_deezer.get(t, [])
        NS["itunes"] = lambda t: self.fake_itunes.get(t, [])

    def test_most_popular_original_wins(self):
        self.fake_deezer["Lucid Dreams"] = [
            cand("Lucid Dreams", "Obscure Cover Guy", "Covers", 240, rank=1200),
            cand("Lucid Dreams", "Juice WRLD", "GGR", 239.5, rank=880000)]
        r = NS["find_by_duration"]("Lucid Dreams", 240)
        self.assertEqual(r["artist"], "Juice WRLD")

    def test_covers_and_instrumentals_skipped(self):
        self.fake_deezer["Fuck Love"] = [
            cand("Fuck Love (Piano Arrangement)", "The Theorist", "Piano", 147, rank=999999),
            cand("Fuck Love", "XXXTENTACION", "17", 147, rank=500000)]
        self.assertEqual(NS["find_by_duration"]("Fuck Love", 147)["artist"], "XXXTENTACION")

    def test_duration_must_match(self):
        self.fake_deezer["Solo"] = [cand("Solo", "Frank Ocean", "Blonde", 257)]
        self.assertIsNone(NS["find_by_duration"]("Solo", 266))

    def test_feat_suffix_in_file_title(self):
        self.fake_deezer["FATHER feat Travis Scott"] = []
        self.fake_deezer["FATHER"] = [cand("FATHER (feat. Travis Scott)", "Kanye West", "Donda", 168.5)]
        self.assertEqual(NS["find_by_duration"]("FATHER feat Travis Scott", 169)["artist"], "Kanye West")

    def test_itunes_is_fallback(self):
        self.fake_itunes["Nowa Piosenka"] = [cand("Nowa Piosenka", "Ktos", "Album", 200, src="iTunes")]
        self.assertEqual(NS["find_by_duration"]("Nowa Piosenka", 200)["src"], "iTunes")


class AcoustIdTests(unittest.TestCase):
    def test_parses_best_recording(self):
        import io
        response = {"results": [
            {"score": 0.5, "recordings": [{"title": "Zły", "artists": [{"name": "Nie ten"}]}]},
            {"score": 0.97, "recordings": [{
                "title": "SICKO MODE",
                "artists": [{"name": "Travis Scott", "joinphrase": " feat. "}, {"name": "Drake"}],
                "releasegroups": [{"title": "Single", "type": "Single"}, {"title": "ASTROWORLD", "type": "Album"}]}]}]}

        class FakeResp(io.BytesIO):
            def __enter__(self): return self
            def __exit__(self, *a): return False

        NS["ACOUSTID_KEY"] = "klucz"
        NS["fingerprint"] = lambda path: (312, "AQADtE")
        NS["time"].sleep = lambda *a, **k: None
        orig = NS["urllib"].request.urlopen
        NS["urllib"].request.urlopen = lambda req, timeout=0: FakeResp(json.dumps(response).encode())
        try:
            r = NS["acoustid_lookup"]("plik.mp3")
        finally:
            NS["urllib"].request.urlopen = orig
        self.assertEqual(r["title"], "SICKO MODE")
        self.assertEqual(r["artist"], "Travis Scott feat. Drake")
        self.assertEqual(r["album"], "ASTROWORLD")

    def test_no_key_means_no_lookup(self):
        NS["ACOUSTID_KEY"] = ""
        NS["fingerprint"] = lambda path: (100, "x")
        self.assertIsNone(NS["acoustid_lookup"]("plik.mp3"))


class EndToEndTests(unittest.TestCase):
    """Cały skrypt na sztucznym repozytorium: pliki z 'wydania' serwuje lokalny serwer."""

    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.srv = os.path.join(self.tmp, "srv")
        self.repo = os.path.join(self.tmp, "repo")
        os.makedirs(self.srv)
        os.makedirs(os.path.join(self.repo, "songs"))
        os.makedirs(os.path.join(self.repo, "covers"))
        handler = functools.partial(http.server.SimpleHTTPRequestHandler, directory=self.srv)
        handler.log_message = lambda *a, **k: None
        self.httpd = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
        self.port = self.httpd.server_address[1]
        threading.Thread(target=self.httpd.serve_forever, daemon=True).start()

    def tearDown(self):
        self.httpd.shutdown()

    def url(self, name):
        return f"http://127.0.0.1:{self.port}/{name}"

    def run_script(self):
        r = subprocess.run([sys.executable, SCRIPT, "--no-online"], cwd=self.repo,
                           capture_output=True, text=True, timeout=120)
        self.assertEqual(r.returncode, 0, r.stderr + r.stdout)
        with open(os.path.join(self.repo, "songs.json"), encoding="utf-8") as f:
            return json.load(f)

    def write(self, name, data):
        with open(os.path.join(self.repo, name), "w", encoding="utf-8") as f:
            json.dump(data, f, ensure_ascii=False)

    def test_new_assets_get_clean_titles_and_artist_from_name(self):
        for n in ("Malik.-.Nowy.Utwor.mp3", "God.s.Plan._FrsOnNxIrg8_.mp3"):
            open(os.path.join(self.srv, n), "wb").write(b"x")
        self.write("assets.json", [{"name": n, "url": self.url(n), "added": "2026-12-01T10:00:00Z"}
                                   for n in ("Malik.-.Nowy.Utwor.mp3", "God.s.Plan._FrsOnNxIrg8_.mp3")])
        self.write("songs.json", [])
        songs = {e["title"]: e for e in self.run_script()}
        self.assertEqual(songs["Nowy Utwor"]["artist"], "Malik")
        self.assertIn("God s Plan", songs)
        self.assertEqual(songs["God s Plan"]["artist"], "Unknown")

    def test_legacy_entry_merged_with_release_entry(self):
        name = "Czarno.Bialy.Swiat.mp3"
        open(os.path.join(self.srv, name), "wb").write(b"x")
        open(os.path.join(self.repo, "songs", "Czarno Biały Świat.mp3"), "wb").write(b"x")
        self.write("assets.json", [{"name": name, "url": self.url(name), "added": "2026-12-01T10:00:00Z"}])
        self.write("songs.json", [
            {"file": "songs/Czarno Biały Świat.mp3", "title": "Czarno Biały Świat", "artist": "Malik",
             "album": "Adwokat Diabla", "dur": 137},
            {"file": self.url(name), "title": "Czarno Bialy Swiat", "artist": "Unknown",
             "album": "Album", "dur": 137, "added": 1}])
        out = self.run_script()
        self.assertEqual(len(out), 1)
        self.assertEqual(out[0]["artist"], "Malik")
        self.assertEqual(out[0]["title"], "Czarno Biały Świat")
        self.assertTrue(out[0]["file"].startswith("http"))
        out2 = self.run_script()  # drugi przebieg nie przywraca duplikatu z songs/
        self.assertEqual(len(out2), 1)

    def test_artists_json_filled_and_manual_entries_untouched(self):
        for n in ("Cos.Dziwnego._abcdefghijk_.mp3", "Reczny.mp3"):
            open(os.path.join(self.srv, n), "wb").write(b"x")
        self.write("assets.json", [{"name": n, "url": self.url(n), "added": "2026-12-01T10:00:00Z"}
                                   for n in ("Cos.Dziwnego._abcdefghijk_.mp3", "Reczny.mp3")])
        self.write("songs.json", [])
        self.write("artists.json", {"Reczny.mp3": {"artist": "Moj Wykonawca", "title": "Reczny Tytul"}})
        out = {e["file"].rsplit("/", 1)[-1]: e for e in self.run_script()}
        self.assertEqual(out["Reczny.mp3"]["artist"], "Moj Wykonawca")
        with open(os.path.join(self.repo, "artists.json"), encoding="utf-8") as f:
            artists = json.load(f)
        self.assertEqual(artists["Reczny.mp3"], {"artist": "Moj Wykonawca", "title": "Reczny Tytul"})
        self.assertIn("Cos.Dziwnego._abcdefghijk_.mp3", artists)      # miejsce do uzupełnienia
        self.assertEqual(artists["Cos.Dziwnego._abcdefghijk_.mp3"]["artist"], "")

    def test_legacy_artists_path_override_is_applied(self):
        name = "Reczny.mp3"
        open(os.path.join(self.srv, name), "wb").write(b"x")
        self.write("assets.json", [{"name": name, "url": self.url(name), "added": "2026-12-01T10:00:00Z"}])
        self.write("songs.json", [])
        self.write("artists.json", {"songs/Reczny.mp3": {"artist": "Stary Wykonawca", "title": "Poprawiony Tytul"}})
        out = self.run_script()
        self.assertEqual(len(out), 1)
        self.assertEqual(out[0]["artist"], "Stary Wykonawca")
        self.assertEqual(out[0]["title"], "Poprawiony Tytul")

    def test_missing_release_list_does_not_delete_entries(self):
        name = "Zostaje.mp3"
        open(os.path.join(self.srv, name), "wb").write(b"x")
        self.write("assets.json", [])
        self.write("songs.json", [{"file": self.url(name), "title": "Zostaje", "artist": "X", "album": "A"}])
        self.assertEqual(len(self.run_script()), 1)


if __name__ == "__main__":
    unittest.main()
