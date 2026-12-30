import AppKit
import ImageIO
import UniformTypeIdentifiers

extension Preset {
    // Store only the thumbnail, without a file reference or the source metadata.
    static func thumbnail(_ source: CGImageSource) -> Data? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 48
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    var menuImage: NSImage? {
        guard !builtIn, icon == "custom", let iconPNG, let image = NSImage(data: iconPNG),
              image.size.width > 0, image.size.height > 0 else { return nil }
        let scale = min(21 / image.size.width, 18 / image.size.height)
        image.size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        image.isTemplate = false
        return image
    }
}
