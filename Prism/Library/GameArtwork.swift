//
//  GameArtwork.swift
//  Prism
//
//  Generates a 512x512 tile per imported title. Real box art lives inside the
//  ROM (3DS: SMDH 'icon' in ExeFS; Switch: control.nacp + icon_NN.jpg in RomFS)
//  and is best extracted by the core, not the UI process. Once your adapter can
//  produce a cover, write it here under the same file name and the grid picks it
//  up with no other changes.
//

import UIKit

enum GameArtwork {
    static func makeIcon(title: String, platform: GamePlatform, id: UUID) -> String? {
        let size = CGSize(width: 512, height: 512)
        let renderer = UIGraphicsImageRenderer(size: size)

        let image = renderer.image { context in
            let cg = context.cgContext
            let colours = gradientColours(for: platform)
            let locations: [CGFloat] = [0, 1]
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                         colors: colours as CFArray,
                                         locations: locations) {
                cg.drawLinearGradient(gradient,
                                      start: .zero,
                                      end: CGPoint(x: size.width, y: size.height),
                                      options: [])
            }

            // Soft vignette so the monogram stays readable.
            cg.setFillColor(UIColor.black.withAlphaComponent(0.22).cgColor)
            cg.fill(CGRect(origin: .zero, size: size))

            let initials = monogram(from: title)
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 190, weight: .heavy),
                .foregroundColor: UIColor.white.withAlphaComponent(0.92),
                .paragraphStyle: paragraph,
                .kern: -6
            ]
            let textSize = (initials as NSString).size(withAttributes: attributes)
            let rect = CGRect(x: 0,
                              y: (size.height - textSize.height) / 2,
                              width: size.width,
                              height: textSize.height)
            (initials as NSString).draw(in: rect, withAttributes: attributes)
        }

        guard let data = image.pngData() else { return nil }
        let fileName = "\(id.uuidString).png"
        let url = AppPaths.icons.appendingPathComponent(fileName)
        do {
            try data.write(to: url, options: [.atomic])
            return fileName
        } catch {
            return nil
        }
    }

    // MARK: - Grid thumbnails

    /// Decoded, downscaled covers. `UIImage(contentsOfFile:)` in a SwiftUI body
    /// decodes a 512 px PNG on the main thread for every card, every time the
    /// grid re-renders -- the biggest scroll hitch in the library. One cache
    /// entry per game fixes that; NSCache gives it back under memory pressure.
    private static let thumbnailCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 96
        return cache
    }()

    static func cachedImage(for game: GameTitle) -> UIImage? {
        guard let url = game.iconURL else { return nil }
        let key = url.lastPathComponent as NSString
        if let cached = thumbnailCache.object(forKey: key) {
            return cached
        }
        guard let image = UIImage(contentsOfFile: url.path) else { return nil }
        // Cards are at most ~240 pt wide, so 256 px is already more than enough.
        let thumbnail = image.preparingThumbnail(of: CGSize(width: 256, height: 256)) ?? image
        thumbnailCache.setObject(thumbnail, forKey: key)
        return thumbnail
    }

    private static func gradientColours(for platform: GamePlatform) -> [CGColor] {
        switch platform {
        case .nintendo3DS:
            return [UIColor(red: 0.42, green: 0.10, blue: 0.22, alpha: 1).cgColor,
                    UIColor(red: 0.90, green: 0.28, blue: 0.30, alpha: 1).cgColor]
        case .nintendoSwitch:
            return [UIColor(red: 0.05, green: 0.22, blue: 0.28, alpha: 1).cgColor,
                    UIColor(red: 0.20, green: 0.78, blue: 0.70, alpha: 1).cgColor]
        case .nintendoDS:
            return [UIColor(red: 0.16, green: 0.18, blue: 0.24, alpha: 1).cgColor,
                    UIColor(red: 0.55, green: 0.66, blue: 0.82, alpha: 1).cgColor]
        }
    }

    private static func monogram(from title: String) -> String {
        let words = title
            .replacingOccurrences(of: "_", with: " ")
            .split(separator: " ")
            .prefix(2)
        let letters = words.compactMap { $0.first.map(String.init) }
        let monogram = letters.joined().uppercased()
        return monogram.isEmpty ? "?" : monogram
    }
}
