import XCTest
@testable import Muzyka

final class MuzykaTests: XCTestCase {

    // MARK: pomocnicze: budowanie pliku z tagiem ID3v2.3

    private func frame(_ id: String, _ text: String) -> Data {
        var payload = Data([0])
        payload.append(text.data(using: .isoLatin1) ?? Data())
        var d = Data(id.utf8)
        let n = UInt32(payload.count)
        d.append(contentsOf: [UInt8((n >> 24) & 0xFF), UInt8((n >> 16) & 0xFF), UInt8((n >> 8) & 0xFF), UInt8(n & 0xFF)])
        d.append(contentsOf: [0, 0])
        d.append(payload)
        return d
    }

    private func syncsafe(_ n: Int) -> [UInt8] {
        [UInt8((n >> 21) & 0x7F), UInt8((n >> 14) & 0x7F), UInt8((n >> 7) & 0x7F), UInt8(n & 0x7F)]
    }

    private func tempFile(_ data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("test-\(UUID().uuidString).mp3")
        try data.write(to: url)
        return url
    }

    // MARK: ID3

    func testID3ReadsTitleArtistAlbum() throws {
        var body = Data()
        body.append(frame("TIT2", "Tytul"))
        body.append(frame("TPE1", "Wykonawca"))
        body.append(frame("TALB", "Album Testowy"))
        var file = Data("ID3".utf8)
        file.append(contentsOf: [3, 0, 0])
        file.append(contentsOf: syncsafe(body.count))
        file.append(body)
        file.append(Data(repeating: 0, count: 64))
        let url = try tempFile(file)
        defer { try? FileManager.default.removeItem(at: url) }

        let info = ID3.read(url)
        XCTAssertEqual(info.title, "Tytul")
        XCTAssertEqual(info.artist, "Wykonawca")
        XCTAssertEqual(info.album, "Album Testowy")
        XCTAssertNil(info.cover)
    }

    func testID3IgnoresFileWithoutTag() throws {
        let url = try tempFile(Data(repeating: 1, count: 128))
        defer { try? FileManager.default.removeItem(at: url) }
        let info = ID3.read(url)
        XCTAssertNil(info.title)
        XCTAssertNil(info.artist)
    }

    // MARK: wykonawcy i wyszukiwanie

    func testArtistNamesSplitting() {
        XCTAssertEqual(artistNames("A, B & C feat. D"), ["A", "B", "C", "D"])
        XCTAssertEqual(artistNames("Taco Hemingway"), ["Taco Hemingway"])
        XCTAssertEqual(artistNames(""), [unknownArtist])
    }

    func testNormRemovesPolishDiacritics() {
        XCTAssertEqual(norm("Żółć ŁÓDŹ"), "zolc lodz")
    }

    func testFuzzySearchToleratesTypos() {
        let hay = norm("Czarno Biały Świat Malik")
        XCTAssertTrue(fuzzyContains(hay, norm("czarno")))
        XCTAssertTrue(fuzzyContains(hay, norm("bialy swiat")))
        XCTAssertTrue(fuzzyContains(hay, norm("czarmo")))
        XCTAssertFalse(fuzzyContains(hay, norm("zupelnie inne")))
    }

    // MARK: teksty piosenek LRC

    func testLyricsParserReadsAndSortsTimestamps() {
        let source = """
        [00:12.50]Druga linijka
        [00:03.25]Pierwsza linijka
        [00:20.000][00:25.00]Trzecia linijka
        [ar:Wykonawca]
        """
        let lines = LyricsStore.parse(source)
        XCTAssertEqual(lines.count, 4)
        XCTAssertEqual(lines[0].text, "Pierwsza linijka")
        XCTAssertEqual(lines[0].time, 3.25, accuracy: 0.001)
        XCTAssertEqual(lines[1].time, 12.5, accuracy: 0.001)
        XCTAssertEqual(lines[2].time, 20, accuracy: 0.001)
        XCTAssertEqual(lines[3].time, 25, accuracy: 0.001)
    }

    func testLyricsParserIgnoresInvalidAndMetadataLines() {
        XCTAssertTrue(LyricsStore.parse("[ar:Artist]\n[00:xx]Niepoprawna").isEmpty)
        XCTAssertTrue(LyricsStore.parse("[00:99.00]Niepoprawny czas").isEmpty)
    }

    func testLyricsParserAppliesOffsetMetadata() {
        let lines = LyricsStore.parse("[offset:-500]\n[00:01.00]Pierwsza\n[00:02.00]Druga")
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines[0].time, 0.5, accuracy: 0.001)
        XCTAssertEqual(lines[1].time, 1.5, accuracy: 0.001)
    }

    func testLyricsParserDoesNotReturnNegativeTimesAfterOffset() {
        let lines = LyricsStore.parse("[offset:-2000]\n[00:01.00]Pierwsza")
        XCTAssertEqual(lines.first?.time ?? -1, 0, accuracy: 0.001)
    }

    // MARK: adresy i formatowanie

    func testRemoteURLEncodesSpacesAndPolishLetters() {
        let u = Config.remote("songs/Plik z spacją.mp3")
        XCTAssertNotNil(u)
        XCTAssertTrue(u?.absoluteString.contains("%20") ?? false)
    }

    func testRemoteURLKeepsFullAddresses() {
        let full = "https://github.com/Honorowy/Muzyka/releases/download/muzyka-1/Test.mp3"
        XCTAssertEqual(Config.remote(full)?.absoluteString, full)
    }

    func testCoverQueryIsPreserved() {
        let u = Config.remote("covers/x.jpg?v=abc12345")
        XCTAssertEqual(u?.query, "v=abc12345")
    }

    func testPlaylistDecodesWithoutCustomCover() throws {
        let data = Data(#"{"id":"legacy","name":"Stara","items":["a"]}"#.utf8)
        let playlist = try JSONDecoder().decode(Playlist.self, from: data)
        XCTAssertNil(playlist.coverFile)
        XCTAssertFalse(playlist.isSmart)
    }

    func testSmartPlaylistIdentification() {
        let playlist = Playlist(id: "smart:recent", name: "Ostatnio odtwarzane", items: [])
        XCTAssertTrue(playlist.isSmart)
    }

    func testFormatting() {
        XCTAssertEqual(fmt(65), "1:05")
        XCTAssertEqual(fmt(-1), "0:00")
        XCTAssertEqual(tot(3600 + 120), "1 h 2 min")
        XCTAssertEqual(nSongs(1), "1 utwór")
        XCTAssertEqual(nSongs(2), "2 utwory")
        XCTAssertEqual(nSongs(5), "5 utworów")
        XCTAssertEqual(nSongs(22), "22 utwory")
        XCTAssertEqual(nSongs(12), "12 utworów")
    }
    func testImportedAudioFilenameKeepsSupportedExtension() {
        XCTAssertEqual(importedAudioFilename("abc", extension: "M4A"), "abc.m4a")
        XCTAssertEqual(importedAudioFilename("abc", extension: ".wav"), "abc.wav")
        XCTAssertEqual(importedAudioFilename("abc", extension: "mp3"), "abc.mp3")
    }

    func testImportedAudioFilenameRejectsUnsupportedExtension() {
        XCTAssertNil(importedAudioFilename("abc", extension: ""))
        XCTAssertNil(importedAudioFilename("abc", extension: "flac"))
        XCTAssertNil(importedAudioFilename("abc", extension: "txt"))
    }
}
