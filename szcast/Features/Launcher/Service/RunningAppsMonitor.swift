import AppKit

@MainActor
@Observable
final class RunningAppsMonitor {
    private(set) var runningBundleIDs: Set<String> = []
    private var runningAppPaths: Set<String> = []
    @ObservationIgnored private var observers: [NotificationToken] = []
    @ObservationIgnored private let matchQueue = DispatchQueue(
        label: "com.sauravsz.szcast.running-apps", qos: .utility)
    @ObservationIgnored private var snapshotGeneration: UInt64 = 0

    init() {
        refresh()
        // Avoid NSWorkspace.runningApplications KVO (crashes on macOS 27.3 under concurrent reads).
        let center = NSWorkspace.shared.notificationCenter
        let names: [Notification.Name] = [
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification,
            NSWorkspace.didActivateApplicationNotification
        ]
        observers = names.map { name in
            NotificationToken(
                center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { [weak self] in
                        self?.refresh()
                    }
                }, center: center)
        }
    }

    func isRunning(_ app: AppEntry) -> Bool {
        app.kind == .application && app.bundleID != nil && runningAppPaths.contains(app.id)
    }

    /// Snapshot on main; resolve LaunchServices IDs and symlink paths off main in snapshot order.
    private func refresh() {
        snapshotGeneration &+= 1
        let generation = snapshotGeneration
        let apps = NSWorkspace.shared.runningApplications
        matchQueue.async { [weak self] in
            var bundleIDs = Set<String>()
            var paths = Set<String>()
            bundleIDs.reserveCapacity(apps.count)
            paths.reserveCapacity(apps.count)
            for app in apps {
                if let bundleID = app.bundleIdentifier {
                    bundleIDs.insert(bundleID)
                }
                if let url = app.bundleURL {
                    paths.insert(url.resolvingSymlinksInPath().standardizedFileURL.path)
                }
            }
            let resolvedIDs = bundleIDs
            let resolvedPaths = paths
            Task { @MainActor [weak self] in
                guard let self, generation == self.snapshotGeneration else { return }
                if resolvedIDs != self.runningBundleIDs { self.runningBundleIDs = resolvedIDs }
                if resolvedPaths != self.runningAppPaths { self.runningAppPaths = resolvedPaths }
            }
        }
    }
}
