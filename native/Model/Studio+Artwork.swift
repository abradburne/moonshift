import AppKit
import UniformTypeIdentifiers

/// Each cover's image: made in Image Playground, or any picture you choose or drop.
extension Studio {
    /// Images a cover can take.
    static let imageTypes: [UTType] = [.png, .jpeg, .heic, .tiff, .gif, .webP, .bmp]

    func chooseArtwork() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = Self.imageTypes
        panel.message = "Choose an image for this cover"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await setArtwork(url) }
    }

    /// Draws the image square, at most 1024 pixels a side, and makes it the open cover's.
    func setArtwork(_ url: URL) async {
        guard isReady else { return }
        do {
            guard let image = NSImage(contentsOf: url), let png = Artwork.square(image) else {
                throw ServiceError("This image could not be read.")
            }
            await applyArtwork(png)
        } catch { report(error, title: "This image could not be used") }
    }

    func applyArtwork(_ png: Data) async {
        do {
            let relative = try service.saveArtwork(png)
            let replaced = project.artwork
            project.artwork = relative
            guard await save() else { return }
            if !replaced.isEmpty { service.releaseArtwork(replaced) }
        } catch {
            report(error, title: "This image could not be used")
        }
    }

    func removeArtwork() async {
        let replaced = project.artwork
        guard !replaced.isEmpty else { return }
        project.artwork = ""
        guard await save() else { return }
        service.releaseArtwork(replaced)
    }

    func artworkURL(of cover: Project) -> URL? { cover.artwork.isEmpty ? nil : service.file(cover.artwork) }

    /// What Image Playground is asked to picture: the cover's name, its sound, and its words.
    var artworkIdeas: (title: String, style: String, lyrics: String) {
        (name(of: project), project.cover_preset.isEmpty ? String(project.style.prefix(120)) : project.cover_preset, project.lyrics)
    }
}

enum Artwork {
    /// The image cropped to a centred square and drawn as PNG, at most `side` pixels across.
    static func square(_ image: NSImage, side limit: Int = 1024) -> Data? {
        guard let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let edge = min(source.width, source.height)
        let crop = CGRect(x: (source.width - edge) / 2, y: (source.height - edge) / 2, width: edge, height: edge)
        guard let cropped = source.cropping(to: crop) else { return nil }
        let side = min(edge, limit)
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(cropped, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let drawn = context.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: drawn).representation(using: .png, properties: [:])
    }

    private static let cache = NSCache<NSString, NSImage>()

    /// A cover image, read once.
    static func image(at url: URL) -> NSImage? {
        if let known = cache.object(forKey: url.path as NSString) { return known }
        guard let image = NSImage(contentsOf: url) else { return nil }
        cache.setObject(image, forKey: url.path as NSString)
        return image
    }
}
