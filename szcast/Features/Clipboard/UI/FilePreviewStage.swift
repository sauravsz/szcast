import SwiftUI

struct FilePreviewStage: View {
    @Environment(\.metrics) private var metrics
    let path: String

    /// One stat, off the render path: `body` re-runs per keystroke and must not touch the disk.
    struct Probe: Equatable, Sendable {
        var exists = false
        var isDirectory = false
    }

    @State private var probe: Probe?

    private var url: URL { URL(filePath: path, directoryHint: .inferFromPath) }

    var body: some View {
        stage.task(id: path) {
            let loaded = await Self.probe(path)
            guard !Task.isCancelled else { return }
            probe = loaded
        }
    }

    @ViewBuilder private var stage: some View {
        let kind = ClipboardFileKind.of(path: path, isDirectory: probe?.isDirectory ?? false)
        switch probe {
        case .some(let probe) where !probe.exists: MissingFileStage()
        case .some where kind.isPlayable:
            FileSearchMediaPlayer(url: url)
                .background { if kind == .audio { AudioPoster(url: url) } }
                // A cap, not a height: a fixed one outgrows the pane and pushes the panel taller.
                .frame(maxHeight: metrics.size.clipboardMediaHeight)
                .clipShape(RoundedRectangle(cornerRadius: metrics.radius.card, style: .continuous))
        default:
            FileThumbnailStage(
                url: url, maxPixel: metrics.size.clipboardPreviewPixel, glyph: kind.systemImage)
        }
    }

    nonisolated private static func probe(_ path: String) async -> Probe {
        await Task.detached {
            let url = URL(fileURLWithPath: path)
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey])
            return Probe(
                exists: FileManager.default.fileExists(atPath: path),
                isDirectory: values?.isDirectory == true)
        }.value
    }
}

/// The recorded path is still the answer to "where was it?", so the row keeps it and says this.
private struct MissingFileStage: View {
    @Environment(\.metrics) private var metrics
    var body: some View {
        VStack(spacing: metrics.spacing.sm) {
            Image(systemName: "doc.badge.exclamationmark")
                .font(.system(.largeTitle))
                .symbolRenderingMode(.hierarchical)
            Text("File is no longer available")
                .font(metrics.typography.rowTrailing)
        }
        .foregroundStyle(.tertiary)
        .frame(maxWidth: .infinity)
    }
}

/// A still, framed exactly as the image preview is, so every preview kind is one shape.
private struct FileThumbnailStage: View {
    @Environment(\.metrics) private var metrics
    let url: URL
    let maxPixel: CGFloat
    let glyph: String

    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: metrics.radius.card, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: metrics.radius.card, style: .continuous)
                            .strokeBorder(Theme.Colors.cardStroke, lineWidth: 1)
                    )
            } else {
                Image(systemName: glyph)
                    .font(.system(.largeTitle))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.tertiary)
            }
        }
        .task(id: url) {
            if let hit = FilePreviewThumbnail.cached(url, maxPixel: maxPixel) {
                image = hit
                return
            }
            image = nil
            let loaded = await FilePreviewThumbnail.loadAsync(url, maxPixel: maxPixel)
            guard !Task.isCancelled else { return }
            image = loaded
        }
    }
}

/// An audio asset draws nothing of its own, so its artwork sits behind the transport.
private struct AudioPoster: View {
    let url: URL

    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: "waveform")
                    .font(.system(.largeTitle))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.tertiary)
            }
        }
        .task(id: url) {
            let loaded = await FilePreviewThumbnail.loadAsync(url, maxPixel: 300)
            guard !Task.isCancelled else { return }
            image = loaded
        }
    }
}
