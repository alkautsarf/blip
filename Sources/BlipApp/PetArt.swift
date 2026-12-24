// The pet's drawings: every animation as a list of pictures and how long
// each one stays. The data itself is packed into PetArtData.swift.
import CoreGraphics
import Foundation

@MainActor
final class PetArt {
    /// Every picture has this size: the pet on the left, its props on the
    /// right. One pixel of the drawing is one point.
    nonisolated static let size = CGSize(width: 48, height: 24)
    /// The part the pet itself stands in.
    nonisolated static let bodyWidth: CGFloat = 28

    struct Step: Equatable {
        let frame: Int
        let seconds: TimeInterval
    }

    static let shared = PetArt()

    let clips: [String: [Step]]
    let frameCount: Int
    private let palette: [UInt8: (UInt8, UInt8, UInt8)]
    private let frames: [[String]]
    private var images: [Int: CGImage] = [:]

    private struct File: Decodable {
        struct Clip: Decodable { let steps: [Step] }
        struct Step: Decodable { let f: String; let ms: Double }
        let palette: [String: String]
        let frames: [String: [String]]
        let animations: [String: Clip]
    }

    private init() {
        guard let packed = Data(base64Encoded: petArtData),
              let json = try? (packed as NSData).decompressed(using: .zlib) as Data,
              let file = try? JSONDecoder().decode(File.self, from: json)
        else { fatalError("the pet's drawings are damaged") }
        frameCount = file.frames.count
        frames = (0..<file.frames.count).map { file.frames[String($0)] ?? [] }
        clips = file.animations.mapValues { $0.steps.map { Step(frame: Int($0.f) ?? 0, seconds: $0.ms / 1000) } }
        palette = file.palette.reduce(into: [:]) { result, color in
            guard let key = color.key.utf8.first, let rgb = UInt32(color.value.dropFirst(), radix: 16) else { return }
            result[key] = (UInt8(rgb >> 16 & 255), UInt8(rgb >> 8 & 255), UInt8(rgb & 255))
        }
    }

    /// Drawn on first use, then kept: all of them together are 4 MB.
    func image(_ frame: Int) -> CGImage? {
        if let known = images[frame] { return known }
        let width = Int(Self.size.width), height = Int(Self.size.height)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for (y, row) in frames[frame].enumerated() {
            for (x, key) in row.utf8.enumerated() {
                guard let (r, g, b) = palette[key] else { continue }
                let i = (y * width + x) * 4
                pixels[i] = r; pixels[i + 1] = g; pixels[i + 2] = b; pixels[i + 3] = 255
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let image = CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )
        images[frame] = image
        return image
    }
}
