import Foundation
import SwiftUI
import UIKit

actor ImageCache {
    static let shared = ImageCache()

    private let mem = NSCache<NSString, UIImage>()
    private var tints: [String: UIColor] = [:]
    private let session: URLSession

    init() {
        let cfg = URLSessionConfiguration.default
        cfg.urlCache = URLCache(memoryCapacity: 16_000_000, diskCapacity: 500_000_000, diskPath: "muzyka-covers")
        cfg.requestCachePolicy = .returnCacheDataElseLoad
        session = URLSession(configuration: cfg)
        mem.totalCostLimit = 120_000_000
    }

    func image(for url: URL) async -> UIImage? {
        let key = url.absoluteString as NSString
        if let i = mem.object(forKey: key) { return i }
        var img: UIImage? = nil
        if url.isFileURL {
            img = UIImage(contentsOfFile: url.path)
        } else if let r = try? await session.data(from: url) {
            img = UIImage(data: r.0)
        }
        if let img {
            let cost = Int(img.size.width * img.size.height * img.scale * img.scale * 4)
            mem.setObject(img, forKey: key, cost: cost)
        }
        return img
    }

    func prefetch(_ urls: [URL]) async {
        for u in urls { _ = await image(for: u) }
    }

    func tint(for url: URL) async -> UIColor? {
        let key = url.absoluteString
        if let c = tints[key] { return c }
        guard let img = await image(for: url) else { return nil }
        guard let c = Self.dominant(img) else { return nil }
        tints[key] = c
        return c
    }

    private static func dominant(_ img: UIImage) -> UIColor? {
        guard let cg = img.cgImage else { return nil }
        let n = 16
        var px = [UInt8](repeating: 0, count: n * n * 4)
        let ok: Bool = px.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))
            return true
        }
        guard ok else { return nil }
        var r = 0.0, g = 0.0, b = 0.0, w = 0.0
        for i in stride(from: 0, to: px.count, by: 4) {
            let rr = Double(px[i]), gg = Double(px[i + 1]), bb = Double(px[i + 2])
            let mx = max(rr, gg, bb)
            let mn = min(rr, gg, bb)
            let s = (mx - mn) / (mx == 0 ? 1 : mx)
            let k = mx < 30 ? 0.0 : 0.05 + s * s
            r += rr * k; g += gg * k; b += bb * k; w += k
        }
        guard w > 0 else { return nil }
        return UIColor(red: r / w / 255, green: g / w / 255, blue: b / w / 255, alpha: 1)
    }
}

struct CoverView: View {
    let url: URL?
    var corner: CGFloat = 8
    var circle = false
    @State private var image: UIImage?

    var body: some View {
        Color(.secondarySystemFill)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: "music.note").foregroundStyle(.secondary)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: circle ? 1000 : corner, style: .continuous))
            .task(id: url) {
                image = nil
                if let url { image = await ImageCache.shared.image(for: url) }
            }
    }
}
