import ImagePlayground
import SwiftUI

/// A cover's image, or a quiet moon where it has none.
struct ArtworkView: View {
    var url: URL?
    var size: CGFloat
    var identity = ""

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: max(4, size * 0.14), style: .continuous)
        Group {
            if let url, let image = Artwork.image(at: url) {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFill()
            } else if !identity.isEmpty {
                RecordSleeve(key: identity)
            } else {
                LinearGradient(colors: [Theme.cool.opacity(0.32), Theme.accent.opacity(0.28)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    .overlay { MoonMark(size: size * 0.5).opacity(0.85) }
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Theme.stroke))
    }
}

/// The open cover's image, with the ways to change it.
struct ArtworkWell: View {
    var studio: Studio
    var size: CGFloat
    @State private var playground = false
    @State private var local = false

    var body: some View {
        ArtworkView(url: studio.artworkURL(of: studio.project), size: size, identity: studio.project.id)
            .overlay(alignment: .bottomTrailing) {
                Menu { options } label: { Image(systemName: "pencil.circle.fill").font(.title3).symbolRenderingMode(.palette).foregroundStyle(Theme.onAccent, Theme.accent) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .offset(x: 6, y: 6)
                    .help("Change the cover's image")
            }
            .contextMenu { options }
            .sheet(isPresented: $local) { LocalArtwork(studio: studio) }
            .modifier(PlaygroundSheet(isPresented: $playground, ideas: studio.artworkIdeas) { url in Task { await studio.setArtwork(url) } })
            .accessibilityLabel("Cover image")
    }

    @ViewBuilder private var options: some View {
        Button("Generate Cover Locally…", systemImage: "photo.badge.sparkles") { local = true }
        if PlaygroundSheet.isSupported {
            Button("Create in Image Playground…", systemImage: "wand.and.sparkles") { playground = true }
        }
        Button("Choose Image…", systemImage: "photo") { studio.chooseArtwork() }
        if !studio.project.artwork.isEmpty {
            Divider()
            Button("Remove Image", systemImage: "trash", role: .destructive) { Task { await studio.removeArtwork() } }
        }
    }
}

/// Apple's Image Playground, where the system has it, seeded with the cover's name, sound and words.
private struct PlaygroundSheet: ViewModifier {
    @Binding var isPresented: Bool
    var ideas: (title: String, style: String, lyrics: String)
    var onImage: (URL) -> Void

    static var isSupported: Bool {
        if #available(macOS 15.4, *) { return ImagePlaygroundViewController.isAvailable }
        return false
    }

    func body(content: Content) -> some View {
        if #available(macOS 15.4, *) {
            var concepts: [ImagePlaygroundConcept] = [.text(ideas.title), .text(ideas.style)]
            if !ideas.lyrics.trimmed.isEmpty { concepts.append(.extracted(from: String(ideas.lyrics.prefix(2000)), title: ideas.title)) }
            return AnyView(content.imagePlaygroundSheet(isPresented: $isPresented, concepts: concepts, onCompletion: onImage))
        }
        return AnyView(content)
    }
}
