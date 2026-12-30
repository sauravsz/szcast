import AppKit
import UniformTypeIdentifiers

@MainActor
final class StatsProcessIconCache {
    static let shared = StatsProcessIconCache()

    private let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 96
        cache.totalCostLimit = 8 * 1024 * 1024
        return cache
    }()

    private lazy var fallbackIcon: NSImage = {
        let icon = NSWorkspace.shared.icon(for: .unixExecutable)
        icon.size = NSSize(width: 16, height: 16)
        return icon
    }()

    func clearMemory() {
        cache.removeAllObjects()
    }

    func icon(forPID pid: Int32, executablePath: String?) -> NSImage {
        let key = "\(pid):\(executablePath ?? "")" as NSString
        if let hit = cache.object(forKey: key) {
            return hit
        }

        var resolved: NSImage?
        if let app = NSRunningApplication(processIdentifier: pid), let appIcon = app.icon {
            resolved = appIcon
        } else if let executablePath, !executablePath.isEmpty {
            if let bundleURL = appBundleURL(from: executablePath) {
                resolved = NSWorkspace.shared.icon(forFile: bundleURL.path)
            } else {
                resolved = NSWorkspace.shared.icon(forFile: executablePath)
            }
        }

        let finalIcon = (resolved?.copy() as? NSImage) ?? fallbackIcon
        finalIcon.size = NSSize(width: 16, height: 16)

        let repBytes = finalIcon.representations.reduce(0) { sum, rep in
            if let bitmap = rep as? NSBitmapImageRep {
                return sum + max(0, bitmap.bytesPerRow * bitmap.pixelsHigh)
            }
            return sum
        }
        cache.setObject(finalIcon, forKey: key, cost: max(1, repBytes > 0 ? repBytes : 16 * 16 * 4))
        return finalIcon
    }

    private func appBundleURL(from executablePath: String) -> URL? {
        var url = URL(fileURLWithPath: executablePath)
        while url.pathComponents.count > 1 {
            if url.pathExtension == "app" {
                return url
            }
            url.deleteLastPathComponent()
        }
        return nil
    }
}
