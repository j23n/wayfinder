import CoreGraphics
import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// The pictures in reviews. Some are as large as a camera makes them.
enum Pictures {
    /// The longest side of a picture that the person adds, as on Mangrove's website.
    static let side = 1000

    private static func read(_ data: Data, side: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: side] as CFDictionary)
    }

    /// The picture as a small JPEG, upright, and without what the camera wrote into it, such as where it was taken.
    @concurrent static func reduced(_ data: Data) async -> Data? {
        let out = NSMutableData()
        guard let image = read(data, side: side), let file = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(file, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(file) ? out as Data : nil
    }

    /// The same for a picture right from the camera.
    @concurrent static func reduced(_ image: UIImage) async -> Data? {
        guard let data = image.jpegData(compressionQuality: 0.95) else { return nil }
        return await reduced(data)
    }

    /// Gets a picture. The system keeps it for the next time, if its server allows that.
    @concurrent static func load(_ url: URL, side: Int) async -> CGImage? {
        if url.isFileURL { return (try? Data(contentsOf: url)).flatMap { read($0, side: side) } }
        guard let (data, response) = try? await URLSession.shared.data(from: url), (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return read(data, side: side)
    }
}
