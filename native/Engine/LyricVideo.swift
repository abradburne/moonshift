import AVFoundation
import CoreImage
import CoreText
import Foundation

/// A take as a lyric video: its cover image blurred behind, the image itself, the
/// cover's name, and each line of the words as it is sung, with the lines before and
/// after it dimmed. Written as H.264 video with AAC audio.
struct LyricVideo {
    enum Format: String, CaseIterable, Identifiable {
        case landscape, square, vertical
        var id: String { rawValue }
        var name: String {
            switch self {
            case .landscape: "Landscape 16:9"
            case .square: "Square"
            case .vertical: "Vertical 9:16"
            }
        }
        var size: CGSize {
            switch self {
            case .landscape: CGSize(width: 1920, height: 1080)
            case .square: CGSize(width: 1080, height: 1080)
            case .vertical: CGSize(width: 1080, height: 1920)
            }
        }
    }

    var audio: URL
    var duration: Double
    var cues: [LyricTiming.Cue]
    var title: String
    var subtitle: String
    var artwork: CGImage?
    var format: Format
    var fps = 30

    private var size: CGSize { format.size }

    // MARK: Layout

    /// Where the image, the title and the lyrics go. In CoreGraphics' coordinates, from the bottom left.
    private struct Layout {
        var art: CGRect
        var titleOrigin: CGPoint
        var titleWidth: CGFloat
        var lyrics: CGRect
        var centred: Bool
        var current: CGFloat
        var neighbour: CGFloat
    }

    private var layout: Layout {
        let (w, h) = (size.width, size.height)
        switch format {
        case .landscape:
            let art = CGRect(x: 130, y: (h - 560) / 2 + 40, width: 560, height: 560)
            return Layout(art: art, titleOrigin: CGPoint(x: art.minX, y: art.minY - 40), titleWidth: art.width,
                          lyrics: CGRect(x: 790, y: 140, width: w - 790 - 130, height: h - 280), centred: false, current: 68, neighbour: 40)
        case .square:
            let art = CGRect(x: (w - 380) / 2, y: h - 110 - 380, width: 380, height: 380)
            return Layout(art: art, titleOrigin: CGPoint(x: 90, y: art.minY - 36), titleWidth: w - 180,
                          lyrics: CGRect(x: 90, y: 90, width: w - 180, height: art.minY - 230), centred: true, current: 58, neighbour: 34)
        case .vertical:
            let art = CGRect(x: (w - 640) / 2, y: h - 220 - 640, width: 640, height: 640)
            return Layout(art: art, titleOrigin: CGPoint(x: 90, y: art.minY - 44), titleWidth: w - 180,
                          lyrics: CGRect(x: 90, y: 260, width: w - 180, height: art.minY - 480), centred: true, current: 66, neighbour: 38)
        }
    }

    // MARK: Drawing

    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    private func bitmap(_ width: Int, _ height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: Self.colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    }

    private static func font(_ size: CGFloat, bold: Bool) -> CTFont {
        let base = CTFontCreateUIFontForLanguage(bold ? .emphasizedSystem : .system, size, nil) ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        return base
    }

    /// Text set in a box of the given width, as an image as tall as it needs.
    private func textImage(_ text: String, size: CGFloat, bold: Bool, width: CGFloat, centred: Bool, white: CGFloat = 1) -> CGImage? {
        var alignment: CTTextAlignment = centred ? .center : .left
        let style = withUnsafePointer(to: &alignment) { pointer -> CTParagraphStyle in
            var setting = CTParagraphStyleSetting(spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size, value: pointer)
            return CTParagraphStyleCreate(&setting, 1)
        }
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): Self.font(size, bold: bold),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: white, alpha: 1),
            NSAttributedString.Key(kCTParagraphStyleAttributeName as String): style,
        ]
        let string = NSAttributedString(string: text, attributes: attributes)
        let setter = CTFramesetterCreateWithAttributedString(string)
        let fitted = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(location: 0, length: 0), nil,
                                                                  CGSize(width: width, height: .greatestFiniteMagnitude), nil)
        let height = Int(ceil(fitted.height)) + 4
        guard let context = bitmap(Int(width), height) else { return nil }
        let frame = CTFramesetterCreateFrame(setter, CFRange(location: 0, length: 0), CGPath(rect: CGRect(x: 0, y: 0, width: width, height: CGFloat(height)), transform: nil), nil)
        CTFrameDraw(frame, context)
        return context.makeImage()
    }

    /// Everything that does not move: the blurred image, the image, the name and the song.
    private func background() -> CGImage? {
        let (w, h) = (Int(size.width), Int(size.height))
        guard let context = bitmap(w, h) else { return nil }
        let full = CGRect(origin: .zero, size: size)
        if let artwork, let blurred = Self.blurred(artwork, filling: size) {
            context.draw(blurred, in: full)
        } else {
            let colors = [CGColor(red: 0.10, green: 0.12, blue: 0.22, alpha: 1), CGColor(red: 0.20, green: 0.13, blue: 0.08, alpha: 1)]
            let gradient = CGGradient(colorsSpace: Self.colorSpace, colors: colors as CFArray, locations: [0, 1])!
            context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: size.height), end: CGPoint(x: size.width, y: 0), options: [])
        }
        context.setFillColor(CGColor(gray: 0, alpha: 0.45))
        context.fill(full)

        let place = layout
        if let artwork = artwork ?? placeholder(side: Int(place.art.width)), let rounded = rounded(artwork, side: Int(place.art.width)) {
            // The shadow follows the image itself, so a picture with clear corners keeps them.
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: -12), blur: 40, color: CGColor(gray: 0, alpha: 0.6))
            context.draw(rounded, in: place.art)
            context.restoreGState()
        }
        let centred = format != .landscape
        var y = place.titleOrigin.y
        if let name = textImage(title, size: format == .landscape ? 40 : 44, bold: true, width: place.titleWidth, centred: centred) {
            y -= CGFloat(name.height)
            context.draw(name, in: CGRect(x: place.titleOrigin.x, y: y, width: CGFloat(name.width), height: CGFloat(name.height)))
        }
        if !subtitle.isEmpty, let line = textImage(subtitle, size: format == .landscape ? 26 : 30, bold: false, width: place.titleWidth, centred: centred, white: 0.75) {
            y -= CGFloat(line.height) + 6
            context.draw(line, in: CGRect(x: place.titleOrigin.x, y: y, width: CGFloat(line.width), height: CGFloat(line.height)))
        }
        return context.makeImage()
    }

    /// For a cover with no image: moonlight on a night sky, as the app shows it.
    private func placeholder(side: Int) -> CGImage? {
        guard let context = bitmap(side, side) else { return nil }
        let size = CGFloat(side)
        let colors = [CGColor(red: 0.30, green: 0.38, blue: 0.62, alpha: 1), CGColor(red: 0.55, green: 0.40, blue: 0.24, alpha: 1)]
        let gradient = CGGradient(colorsSpace: Self.colorSpace, colors: colors as CFArray, locations: [0, 1])!
        context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: size), end: CGPoint(x: size, y: 0), options: [])
        // A crescent: a disc with a second, offset disc taken out of it.
        let moon = CGRect(x: size * 0.28, y: size * 0.28, width: size * 0.44, height: size * 0.44)
        context.addEllipse(in: moon)
        context.addEllipse(in: moon.offsetBy(dx: size * 0.13, dy: size * 0.08))
        context.setFillColor(CGColor(red: 1.0, green: 0.76, blue: 0.42, alpha: 1))
        context.fillPath(using: .evenOdd)
        return context.makeImage()
    }

    private func rounded(_ image: CGImage, side: Int) -> CGImage? {
        guard let context = bitmap(side, side) else { return nil }
        let box = CGRect(x: 0, y: 0, width: side, height: side)
        context.addPath(CGPath(roundedRect: box, cornerWidth: 28, cornerHeight: 28, transform: nil))
        context.clip()
        context.interpolationQuality = .high
        context.draw(image, in: box)
        return context.makeImage()
    }

    private static func blurred(_ image: CGImage, filling size: CGSize) -> CGImage? {
        let source = CIImage(cgImage: image)
        let scale = max(size.width / source.extent.width, size.height / source.extent.height)
        let scaled = source.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let offset = CGAffineTransform(translationX: -(scaled.extent.width - size.width) / 2, y: -(scaled.extent.height - size.height) / 2)
        let blurred = scaled.transformed(by: offset).clampedToExtent().applyingGaussianBlur(sigma: 60)
        return CIContext().createCGImage(blurred, from: CGRect(origin: .zero, size: size))
    }

    private struct Line {
        var cue: LyricTiming.Cue
        var current: CGImage?
        var neighbour: CGImage?
    }

    /// One frame: the background, the line being sung, and its neighbours.
    private func draw(_ time: Double, background: CGImage?, lines: [Line], into context: CGContext) {
        let full = CGRect(origin: .zero, size: size)
        if let background { context.draw(background, in: full) }
        let place = layout
        let now = lines.lastIndex { $0.cue.start <= time }
        func put(_ image: CGImage?, centreY: CGFloat, alpha: CGFloat) {
            guard let image, alpha > 0.01 else { return }
            let height = CGFloat(image.height)
            context.setAlpha(alpha)
            context.draw(image, in: CGRect(x: place.lyrics.minX, y: centreY - height / 2, width: CGFloat(image.width), height: height))
            context.setAlpha(1)
        }
        let middle = place.lyrics.midY
        if let now {
            let line = lines[now]
            // Fades in when it is sung, and out after it ends if nothing follows soon.
            let fadeIn = min(1, (time - line.cue.start) / 0.25)
            let fadeOut = time > line.cue.end ? max(0, 1 - (time - line.cue.end) / 0.4) : 1
            let shown = CGFloat(fadeIn * fadeOut)
            let currentHeight = CGFloat(line.current?.height ?? 0)
            put(line.current, centreY: middle, alpha: shown)
            if now > 0 {
                let above = lines[now - 1].neighbour
                put(above, centreY: middle + currentHeight / 2 + 26 + CGFloat(above?.height ?? 0) / 2, alpha: 0.35 * shown)
            }
            if now + 1 < lines.count {
                let below = lines[now + 1].neighbour
                put(below, centreY: middle - currentHeight / 2 - 26 - CGFloat(below?.height ?? 0) / 2, alpha: 0.5)
            }
        } else if let first = lines.first {
            // Before the singing starts, the first line waits below.
            put(first.neighbour, centreY: middle, alpha: 0.5)
        }
        // How far through the song.
        let bar = CGRect(x: place.lyrics.minX, y: format == .landscape ? 70 : 110, width: format == .landscape ? place.lyrics.width : size.width - 180, height: 6)
        context.setFillColor(CGColor(gray: 1, alpha: 0.18))
        context.fill(bar)
        context.setFillColor(CGColor(red: 1.0, green: 0.76, blue: 0.42, alpha: 1))
        context.fill(CGRect(x: bar.minX, y: bar.minY, width: bar.width * CGFloat(min(1, time / max(duration, 0.1))), height: bar.height))
    }

    // MARK: Writing

    /// Draws and encodes every frame, with the take's audio. `progress` is told how far it has got, from 0 to 1.
    func write(to output: URL, isCancelled: @escaping () -> Bool, progress: @escaping (Double) -> Void) async throws {
        try? FileManager.default.removeItem(at: output)
        let place = layout
        let backdrop = background()
        let lines = cues.map { cue in
            Line(cue: cue, current: textImage(cue.text, size: place.current, bold: true, width: place.lyrics.width, centred: place.centred),
                 neighbour: textImage(cue.text, size: place.neighbour, bold: false, width: place.lyrics.width, centred: place.centred))
        }

        let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 8_000_000, AVVideoExpectedSourceFrameRateKey: fps],
        ])
        video.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(size.width), kCVPixelBufferHeightKey as String: Int(size.height),
        ])
        let sound = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 256_000,
        ])
        sound.expectsMediaDataInRealTime = false
        guard writer.canAdd(video), writer.canAdd(sound) else { throw ServiceError("The video could not be set up.") }
        writer.add(video)
        writer.add(sound)

        let asset = AVURLAsset(url: audio)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw ServiceError("The take has no audio.") }
        let reader = try AVAssetReader(asset: asset)
        let samples = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2,
        ])
        reader.add(samples)
        reader.timeRange = CMTimeRange(start: .zero, duration: CMTime(seconds: duration, preferredTimescale: 48000))
        guard reader.startReading(), writer.startWriting() else {
            throw writer.error ?? reader.error ?? ServiceError("The video could not be started.")
        }
        writer.startSession(atSourceTime: .zero)

        let frames = Int((duration * Double(fps)).rounded(.up))
        // Each input is only touched on its own queue.
        let (frameInput, pixels, soundInput, reading) = (Unchecked(video), Unchecked(adaptor), Unchecked(sound), Unchecked(samples))
        let group = DispatchGroup()
        group.enter(); group.enter()
        var frame = 0
        frameInput.value.requestMediaDataWhenReady(on: DispatchQueue(label: "Moonshift.video")) { [self] in
            while frameInput.value.isReadyForMoreMediaData {
                if frame >= frames || isCancelled() {
                    frameInput.value.markAsFinished()
                    group.leave()
                    return
                }
                guard let pool = pixels.value.pixelBufferPool else { break }
                var buffer: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
                guard let buffer else { break }
                CVPixelBufferLockBaseAddress(buffer, [])
                if let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: Int(size.width), height: Int(size.height),
                                           bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: Self.colorSpace,
                                           bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
                    draw(Double(frame) / Double(fps), background: backdrop, lines: lines, into: context)
                }
                CVPixelBufferUnlockBaseAddress(buffer, [])
                pixels.value.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps)))
                frame += 1
                if frame % fps == 0 { progress(Double(frame) / Double(max(frames, 1))) }
            }
        }
        soundInput.value.requestMediaDataWhenReady(on: DispatchQueue(label: "Moonshift.audio")) {
            while soundInput.value.isReadyForMoreMediaData {
                if isCancelled() { soundInput.value.markAsFinished(); group.leave(); return }
                guard let sample = reading.value.copyNextSampleBuffer() else {
                    soundInput.value.markAsFinished()
                    group.leave()
                    return
                }
                soundInput.value.append(sample)
            }
        }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in group.notify(queue: .global()) { done.resume() } }
        if isCancelled() {
            writer.cancelWriting()
            reader.cancelReading()
            try? FileManager.default.removeItem(at: output)
            throw CancellationError()
        }
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? ServiceError("The video could not be finished.") }
        progress(1)
    }
}

/// A value handed to another queue that only that queue uses.
private struct Unchecked<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}
