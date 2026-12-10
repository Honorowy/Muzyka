import Foundation

struct ID3Info {
    var title: String?
    var artist: String?
    var album: String?
    var cover: Data?
}

/// Odczyt tagów ID3v2.3/2.4: tytuł, wykonawca, album, okładka.
enum ID3 {
    static func read(_ url: URL) -> ID3Info {
        var info = ID3Info()
        guard let fh = try? FileHandle(forReadingFrom: url) else { return info }
        defer { try? fh.close() }
        guard let head = try? fh.read(upToCount: 10), head.count == 10 else { return info }
        let h = [UInt8](head)
        guard h[0] == 0x49, h[1] == 0x44, h[2] == 0x33, h[3] >= 3 else { return info }
        let ver = h[3]
        let size = syncsafe(h[6], h[7], h[8], h[9])
        guard size > 0, let body = try? fh.read(upToCount: size) else { return info }
        let b = [UInt8](body)
        var p = 0
        while p + 10 <= b.count {
            let idb = Array(b[p..<(p + 4)])
            let valid = idb.allSatisfy { ($0 >= 65 && $0 <= 90) || ($0 >= 48 && $0 <= 57) }
            if !valid { break }
            let fid = String(decoding: idb, as: UTF8.self)
            let n: Int
            if ver == 4 {
                n = syncsafe(b[p + 4], b[p + 5], b[p + 6], b[p + 7])
            } else {
                n = be32(b[p + 4], b[p + 5], b[p + 6], b[p + 7])
            }
            let start = p + 10
            let end = min(start + n, b.count)
            p = start + n
            if start > end { break }
            let d = Array(b[start..<end])
            switch fid {
            case "TIT2": info.title = text(d)
            case "TPE1": info.artist = text(d)
            case "TALB": info.album = text(d)
            case "APIC": if info.cover == nil { info.cover = picture(d) }
            default: break
            }
        }
        return info
    }

    private static func syncsafe(_ a: UInt8, _ b: UInt8, _ c: UInt8, _ d: UInt8) -> Int {
        let x = Int(a) << 21
        let y = Int(b) << 14
        let z = Int(c) << 7
        return x | y | z | Int(d)
    }

    private static func be32(_ a: UInt8, _ b: UInt8, _ c: UInt8, _ d: UInt8) -> Int {
        let x = Int(a) << 24
        let y = Int(b) << 16
        let z = Int(c) << 8
        return x | y | z | Int(d)
    }

    private static func text(_ d: [UInt8]) -> String {
        guard let e = d.first else { return "" }
        let data = Data(d.dropFirst())
        let enc: String.Encoding
        switch e {
        case 0: enc = .windowsCP1252
        case 1: enc = .utf16
        case 2: enc = .utf16BigEndian
        default: enc = .utf8
        }
        let s = String(data: data, encoding: enc) ?? String(decoding: data, as: UTF8.self)
        return s.replacingOccurrences(of: "\u{0}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func picture(_ d: [UInt8]) -> Data? {
        guard d.count > 4 else { return nil }
        var i = 1
        while i < d.count && d[i] != 0 { i += 1 }   // typ MIME
        i += 2                                       // zero + typ obrazka
        if d[0] == 1 || d[0] == 2 {
            while i + 1 < d.count && !(d[i] == 0 && d[i + 1] == 0) { i += 2 }
            i += 2
        } else {
            while i < d.count && d[i] != 0 { i += 1 }
            i += 1
        }
        guard i < d.count else { return nil }
        return Data(d[i...])
    }
}
