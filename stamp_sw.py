#!/usr/bin/env python3
"""Podstawia do sw.js wersję cache liczoną z hasha plików aplikacji.

Gdy zmieni się index.html, manifest, ikony albo sam sw.js, zmienia się
nazwa cache (muzyka-<hash>), więc przeglądarka pobiera świeże pliki,
a użytkownik widzi toast „Dostępna nowa wersja”.
"""
import hashlib
import pathlib
import re

ROOT = pathlib.Path(__file__).resolve().parent.parent
FILES = ["index.html", "manifest.json", "icon-192.png", "icon-512.png", "apple-touch-icon.png"]
PAT = re.compile(r"const V='muzyka-[^']*'")

sw_path = ROOT / "sw.js"
sw = sw_path.read_bytes().decode("utf-8")
if not PAT.search(sw):
    raise SystemExit("sw.js: nie znaleziono linii const V='muzyka-...'")

h = hashlib.sha256()
for name in FILES:
    h.update(name.encode())
    h.update((ROOT / name).read_bytes())
h.update(PAT.sub("const V='muzyka-'", sw).encode())  # sw.js bez samej wersji
version = "muzyka-" + h.hexdigest()[:8]

new = PAT.sub(f"const V='{version}'", sw)
if new != sw:
    sw_path.write_bytes(new.encode("utf-8"))
    print("sw.js ->", version)
else:
    print("sw.js bez zmian:", version)
