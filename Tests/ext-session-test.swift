import AppKit
import Foundation
import Synchronization

extension ExtensionTests {
    private final class SessionBundleGate: @unchecked Sendable {
        private let lock = Mutex<(armed: Bool, continuations: [CheckedContinuation<String, Error>])>(
            (false, []))

        var waitingCount: Int { lock.withLock { $0.continuations.count } }

        func arm() {
            lock.withLock { $0.armed = true }
        }

        func disarm() {
            lock.withLock { $0.armed = false }
        }

        func load(_ url: URL) async throws -> String {
            let shouldHold = lock.withLock { $0.armed }
            if shouldHold {
                return try await withCheckedThrowingContinuation { continuation in
                    lock.withLock { $0.continuations.append(continuation) }
                }
            }
            return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        }

        func releaseNext(code: String) {
            let next: CheckedContinuation<String, Error>? = lock.withLock { state in
                guard !state.continuations.isEmpty else { return nil }
                return state.continuations.removeFirst()
            }
            next?.resume(returning: code)
        }

        func releaseAll(code: String) {
            let all = lock.withLock { state -> [CheckedContinuation<String, Error>] in
                let copy = state.continuations
                state.continuations.removeAll()
                return copy
            }
            for cont in all { cont.resume(returning: code) }
        }
    }

    @MainActor
    private final class HungHostAPI: ExtensionHostAPI {
        var calls = 0
        var endedCount = 0

        func perform(api: String, method: String, arguments: [RenderValue]) async throws -> String {
            calls += 1
            // Intentionally never resolves unless cancelled.
            try await Task.sleep(for: .seconds(60))
            return ""
        }

        func sessionEnded() {
            endedCount += 1
        }
    }

    @MainActor
    static func sessionOwnershipChecks() async {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("szcast-ext-session-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let extDir = dir.appendingPathComponent("extensions/demo", isDirectory: true)
        try? FileManager.default.createDirectory(at: extDir, withIntermediateDirectories: true)

        let viewACode = #"""
            const React = require("react");
            const { Detail } = require("@raycast/api");
            module.exports.default = () => {
              React.useEffect(() => {
                const id = setInterval(() => {}, 50);
                return () => clearInterval(id);
              }, []);
              return React.createElement(Detail, { markdown: "VIEW_A" });
            };
            """#
        let viewBCode = #"""
            const React = require("react");
            const { Detail } = require("@raycast/api");
            module.exports.default = () => React.createElement(Detail, { markdown: "VIEW_B" });
            """#
        let noViewFastCode = #"""
            const { showHUD } = require("@raycast/api");
            module.exports.default = async () => {
              await showHUD("fast-done");
            };
            """#
        let noViewSlowCode = #"""
            module.exports.default = async () => {
              await new Promise((resolve) => setTimeout(resolve, 600));
            };
            """#
        let menuCode = #"""
            const React = require("react");
            const { MenuBarExtra } = require("@raycast/api");
            module.exports.default = () => React.createElement(
              MenuBarExtra,
              { title: "MenuOK" },
              React.createElement(MenuBarExtra.Item, { title: "Item" })
            );
            """#

        try? Data(viewACode.utf8).write(to: extDir.appendingPathComponent("view-a.js"))
        try? Data(viewBCode.utf8).write(to: extDir.appendingPathComponent("view-b.js"))
        try? Data(noViewFastCode.utf8).write(to: extDir.appendingPathComponent("fast-bg.js"))
        try? Data(noViewSlowCode.utf8).write(to: extDir.appendingPathComponent("slow-bg.js"))
        try? Data(menuCode.utf8).write(to: extDir.appendingPathComponent("menu.js"))

        guard let manifest = ExtensionManifest(json: [
            "name": "demo",
            "title": "Demo",
            "commands": [
                ["name": "view-a", "title": "View A", "mode": "view"],
                ["name": "view-b", "title": "View B", "mode": "view"],
                ["name": "fast-bg", "title": "Fast BG", "mode": "no-view", "interval": "1m"],
                ["name": "slow-bg", "title": "Slow BG", "mode": "no-view", "interval": "1m"],
                ["name": "menu", "title": "Menu", "mode": "menu-bar", "interval": "1m"],
            ],
        ]) else {
            check("session ownership manifest parses", false)
            return
        }
        let owner = InstalledExtension(manifest: manifest, directory: extDir)
        let cmdA = owner.manifest.commands[0]
        let cmdB = owner.manifest.commands[1]
        let cmdFastBG = owner.manifest.commands[2]
        let cmdSlowBG = owner.manifest.commands[3]
        let cmdMenu = owner.manifest.commands[4]

        let bundleGate = SessionBundleGate()
        var fakeTime = Date(timeIntervalSince1970: 1_760_000_000)

        let manager = ExtensionManager(
            clipboardStore: ClipboardStore(),
            runtimeURL: runtimeURL(),
            storageDirectory: dir.appendingPathComponent("storage"),
            commandMetadataFile: dir.appendingPathComponent("commands.json"),
            storeVersionsFile: dir.appendingPathComponent("versions.json"),
            supportDirectory: dir.appendingPathComponent("support"),
            catalogScanner: { [owner] },
            bundleLoader: { url in try await bundleGate.load(url) },
            now: { fakeTime },
            backgroundTimeoutOverride: 0.25)
        let appIndex = AppIndex()
        let coordinator = ExtensionCoordinator()
        manager.start(appIndex: appIndex, coordinator: coordinator)
        await manager.setEnabled(true)

        // 1. Dismiss during bundle load / boot -> zero stale renders, zero leaks
        bundleGate.arm()
        let runATask = Task { await manager.run(owner, command: cmdA) }
        await settle(until: { bundleGate.waitingCount == 1 })
        await manager.stop()
        bundleGate.disarm()
        bundleGate.releaseAll(code: viewACode)
        await runATask.value
        await settle(until: { !manager.isDrainingSession })
        check(
            "dismiss during load leaves idle state with zero active session",
            manager.state == .idle && manager.running == nil && !manager.hasActiveForegroundSession)
        check(
            "dismiss during load leaves zero owned timers/calls/waiters",
            manager.diagnosticsRuntimeCounts == (0, 0, 0))

        // 2. Dismiss during first render & JS timer callback -> zero timers/calls/waiters after stop
        await manager.run(owner, command: cmdA)
        await settle(until: {
            if case .rendered = manager.state { return true }
            return false
        })
        await manager.stop()
        await settle(until: { !manager.isDrainingSession })
        check(
            "dismiss after render/timer clears owned resources",
            manager.diagnosticsRuntimeCounts == (0, 0, 0),
            "counts=\(manager.diagnosticsRuntimeCounts)")

        // 3. Post-teardown prewarm starts cleanly + double stop & prewarm cancellation render cleanly on next run
        let sawPrewarmArmed = manager.hasPendingPrewarmTask
        await manager.run(owner, command: cmdB)
        await settle(until: {
            if case .rendered(let tree) = manager.state {
                return tree.activeRoot?.string("markdown") == "VIEW_B"
            }
            return false
        })
        let renderedAfterPrewarm = {
            if case .rendered(let tree) = manager.state {
                return tree.activeRoot?.string("markdown") == "VIEW_B"
            }
            return false
        }()
        await manager.stop()
        await manager.stop()
        check(
            "prewarm arms after teardown and cancelling prewarm during run renders cleanly",
            sawPrewarmArmed && renderedAfterPrewarm && !manager.hasPendingPrewarmTask
                && manager.diagnosticsRuntimeCounts == (0, 0, 0),
            """
            armed=\(sawPrewarmArmed) rendered=\(renderedAfterPrewarm) prewarm=\(manager.hasPendingPrewarmTask) \
            counts=\(manager.diagnosticsRuntimeCounts)
            """
        )

        // 4. A replaced by B while A is still booting/loading -> B wins cleanly, A never clears B
        bundleGate.arm()
        let replaceA = Task { await manager.run(owner, command: cmdA) }
        await settle(until: { bundleGate.waitingCount == 1 })
        let replaceB = Task { await manager.run(owner, command: cmdB) }
        await settle(until: { bundleGate.waitingCount == 2 })
        bundleGate.disarm()
        bundleGate.releaseNext(code: viewACode)
        await replaceA.value
        bundleGate.releaseNext(code: viewBCode)
        await replaceB.value
        await settle(until: {
            if case .rendered(let tree) = manager.state {
                return tree.activeRoot?.string("markdown") == "VIEW_B"
            }
            return false
        })
        let renderedB: Bool = {
            if case .rendered(let tree) = manager.state {
                return tree.activeRoot?.string("markdown") == "VIEW_B"
            }
            return false
        }()
        check("replacing A with B during load renders only B", renderedB && manager.running?.commandName == "view-b")

        // 4b. B supersedes A while A is actively draining in tearDownRuntime -> B wins cleanly
        let stopAWhileDraining = Task { await manager.stop() }
        let startBOverDrain = Task { await manager.run(owner, command: cmdB) }
        await stopAWhileDraining.value
        await startBOverDrain.value
        await settle(until: {
            if case .rendered(let tree) = manager.state {
                return tree.activeRoot?.string("markdown") == "VIEW_B"
            }
            return false
        })
        let renderedBAfterDrain: Bool = {
            if case .rendered(let tree) = manager.state {
                return tree.activeRoot?.string("markdown") == "VIEW_B"
            }
            return false
        }()
        check("replacing A during active teardown drain renders B cleanly", renderedBAfterDrain)
        await manager.stop()

        // 5. Early completion before waitForBackgroundResult registration
        let fastEntry = manager.entry(for: cmdFastBG, in: owner)
        fakeTime = fakeTime.addingTimeInterval(10)
        manager.refreshNow(fastEntry)
        await settle(until: {
            !manager.hasActiveBackgroundSession
                && manager.backgroundInfo(extension: "demo", command: "fast-bg").lastRun != nil
        })
        let fastInfo = manager.backgroundInfo(extension: "demo", command: "fast-bg")
        check(
            "fast background command records single clean completion",
            fastInfo.lastRun != nil && fastInfo.lastError == nil && fastInfo.consecutiveFailures == 0,
            "lastRun=\(String(describing: fastInfo.lastRun)) "
                + "err=\(String(describing: fastInfo.lastError)) fails=\(fastInfo.consecutiveFailures)")

        // 6. Timeout then late success -> single terminal failure consumed, late didFinish is a no-op
        let slowEntry = manager.entry(for: cmdSlowBG, in: owner)
        fakeTime = fakeTime.addingTimeInterval(120)
        manager.refreshNow(slowEntry)
        await settle(until: {
            !manager.hasActiveBackgroundSession
                && manager.backgroundInfo(extension: "demo", command: "slow-bg").consecutiveFailures == 1
        })
        try? await Task.sleep(for: .milliseconds(500))
        let slowInfo = manager.backgroundInfo(extension: "demo", command: "slow-bg")
        check(
            "timed out background command records 1 failure and ignores late success",
            slowInfo.consecutiveFailures == 1 && slowInfo.lastError != nil
                && manager.diagnosticsRuntimeCounts == (0, 0, 0))

        // 6b. Revoking background refresh mid-run still tears down runtime cleanly
        bundleGate.arm()
        manager.refreshNow(slowEntry)
        await settle(until: { bundleGate.waitingCount == 1 })
        manager.setBackgroundEnabled(false, extension: "demo", command: "slow-bg")
        bundleGate.disarm()
        bundleGate.releaseAll(code: noViewSlowCode)
        await settle(until: { !manager.hasActiveBackgroundSession && !manager.isDrainingSession })
        check(
            "revoking in-flight background command tears down runtime with zero leaks",
            manager.diagnosticsRuntimeCounts == (0, 0, 0) && !manager.hasActiveBackgroundSession)

        // 7. Scoped ExtensionHostBridge invalidates old session tasks & refuses post-sessionEnded effects
        let bridgeRoot = ExtensionHostBridge(clipboardStore: ClipboardStore())
        final class HostCtx: ExtensionHostContext {
            var activeExtensionName: String? = "demo"
            var activeLaunchType: ExtensionLaunchType = .userInitiated
            var storage: ExtensionStorage
            var pasteTarget: NSRunningApplication?
            var applicationURLs: [URL] = []
            var hudCount = 0
            init(storage: ExtensionStorage) { self.storage = storage }
            func closeMainWindow(clearRootSearch: Bool) {}
            func reopenPalette() {}
            func popToRoot() {}
            func clearSearchBar() {}
            func openPreferences(scope: String) {}
            func updateCommandMetadata(subtitle: String?) {}
            func present(toast: ExtensionToast) -> Int { 1 }
            func update(toast id: Int, with toast: ExtensionToast) {}
            func hide(toast id: Int) {}
            func showHUD(_ text: String) { hudCount += 1 }
            func confirmAlert(_ alert: ExtensionAlert) async -> Bool { true }
            func openWithPicker(path: String) async {}
            func launch(
                command: String, extensionName: String?, arguments: [String: String],
                fallbackText: String?, launchType: ExtensionLaunchType, launchContext: [String: RenderValue]
            ) throws {}
            func launch(_ link: ExtensionDeepLink) throws {}
        }
        let ctxA = HostCtx(storage: manager.storage)
        let scopedA = bridgeRoot.scoped(to: ctxA)
        scopedA.sessionEnded()
        var rejectedAfterEnd = false
        do {
            _ = try await scopedA.perform(api: "feedback", method: "showHUD", arguments: [.string("stale")])
        } catch {
            rejectedAfterEnd = true
        }
        check(
            "ended scoped bridge rejects post-sessionEnded host calls with zero side effects",
            rejectedAfterEnd && ctxA.hudCount == 0)

        // 7b. In-flight async host call started before sessionEnded() rejects upon completion
        final class GatedAlertCtx: ExtensionHostContext {
            var activeExtensionName: String? = "demo"
            var activeLaunchType: ExtensionLaunchType = .userInitiated
            var storage: ExtensionStorage
            var pasteTarget: NSRunningApplication?
            var applicationURLs: [URL] = []
            private var cont: CheckedContinuation<Bool, Never>?
            init(storage: ExtensionStorage) { self.storage = storage }
            func closeMainWindow(clearRootSearch: Bool) {}
            func reopenPalette() {}
            func popToRoot() {}
            func clearSearchBar() {}
            func openPreferences(scope: String) {}
            func updateCommandMetadata(subtitle: String?) {}
            func present(toast: ExtensionToast) -> Int { 1 }
            func update(toast id: Int, with toast: ExtensionToast) {}
            func hide(toast id: Int) {}
            func showHUD(_ text: String) {}
            func confirmAlert(_ alert: ExtensionAlert) async -> Bool {
                await withCheckedContinuation { cont = $0 }
            }
            func resolveAlert(_ value: Bool) { cont?.resume(returning: value); cont = nil }
            func openWithPicker(path: String) async {}
            func launch(
                command: String, extensionName: String?, arguments: [String: String],
                fallbackText: String?, launchType: ExtensionLaunchType, launchContext: [String: RenderValue]
            ) throws {}
            func launch(_ link: ExtensionDeepLink) throws {}
        }
        let gatedCtx = GatedAlertCtx(storage: manager.storage)
        let scopedGated = bridgeRoot.scoped(to: gatedCtx)
        var inFlightRejected = false
        let inFlightTask = Task {
            do {
                _ = try await scopedGated.perform(
                    api: "feedback", method: "confirmAlert",
                    arguments: [.object(["title": .string("Confirm")])])
            } catch {
                inFlightRejected = true
            }
        }
        await settle(15)
        scopedGated.sessionEnded()
        gatedCtx.resolveAlert(true)
        await inFlightTask.value
        check("in-flight async bridge call rejects after sessionEnded()", inFlightRejected)

        // 8. Bounded drainHostCalls on hung host call never blocks forever
        let hungHost = HungHostAPI()
        let hungRuntime = ExtensionRuntime(hostAPI: hungHost, runtimeURL: runtimeURL())
        try? await hungRuntime.boot(config: .current(supportDirectory: dir.appendingPathComponent("hung")))
        let hungCode = #"""
            const React = require("react");
            const { Detail, showToast } = require("@raycast/api");
            module.exports.default = () => {
              React.useEffect(() => { showToast({ title: "hang" }).catch(() => {}); }, []);
              return React.createElement(Detail, { markdown: "hung" });
            };
            """#
        await hungRuntime.start(
            session: "hung-1", code: hungCode, file: URL(fileURLWithPath: "/tmp/hung.js"),
            mode: .view, context: launchContext())
        await settle(until: { hungHost.calls >= 1 })
        let drainStart = ContinuousClock.now
        await hungRuntime.drainHostCalls(timeout: .milliseconds(60))
        let drainElapsed = ContinuousClock.now - drainStart
        hungRuntime.shutdown()
        check(
            "bounded drainHostCalls exits promptly on hung host call",
            drainElapsed < .seconds(1) && hungRuntime.diagnosticsCounts == (0, 0, 0))

        // 9. Unrelated authorized menu bar lane runs independently during active foreground session/drain
        await manager.run(owner, command: cmdA)
        await settle(until: {
            if case .rendered = manager.state { return true }
            return false
        })
        let concurrentDrain = Task { await manager.stop() }
        manager.menuBars?.run(owner, command: cmdMenu, type: .userInitiated)
        await concurrentDrain.value
        await settle(until: {
            manager.menuBars?.isRunning == false
                && manager.backgroundInfo(extension: "demo", command: "menu").menuBarSnapshot?.title == "MenuOK"
        })
        check(
            "authorized menu bar lane renders independently",
            manager.backgroundInfo(extension: "demo", command: "menu").menuBarSnapshot?.title == "MenuOK")

        // 10. 100 synthetic start -> render -> stop cycles with zero post-drain deltas
        var completedCycles = 0
        for cycle in 1...100 {
            await manager.run(owner, command: cmdB)
            await settle(until: {
                if case .rendered = manager.state { return true }
                return false
            })
            if case .rendered = manager.state {
                completedCycles += 1
            }
            await manager.stop()
            if cycle == 100 {
                await settle(until: { !manager.isDrainingSession })
            }
        }
        check("100 synthetic foreground cycles complete cleanly", completedCycles == 100)
        check(
            "post-drain 100-cycle counts return to zero",
            manager.diagnosticsRuntimeCounts == (0, 0, 0) && !manager.hasActiveForegroundSession)

        await manager.setEnabled(false)
    }
}

// MARK: - Minimal External Coordinator & System Stubs (test-only)

struct RaycastImportCandidate: Identifiable {
    let installed: InstalledExtension
    let isInstalled: Bool
    var id: String { installed.id }
}

struct AppEntry: Identifiable, Hashable, Sendable {
    enum Kind: Sendable { case extensionCommand }
    let id: String
    let name: String
    let url: URL
    let bundleID: String?
    let kind: Kind
    let subtitle: String?
    let backgroundRefresh: ExtensionRefreshState?
    let keywords: [String]
    let iconOverride: EntryIcon?
    let ownerName: String?
    let installedAt: Date?
    let acceptsArguments: Bool
}

@MainActor
final class AppIndex {
    func setExtensionCommands(_ entries: [AppEntry]) {}
}

@MainActor
final class ExtensionCoordinator {
    var extensionSearch: ExtensionSearchState.Screen?
    var isPaletteVisible = false
    var pasteTarget: NSRunningApplication?
    var applicationURLs: [URL] = []

    func showHUD(_ text: String) {}
    func showExtensionSettings(for owner: InstalledExtension) {}
    func showExtensionSearch(_ screen: ExtensionSearchState.Screen, tree: RenderTree) {}
    func closeMainWindow() {}
    func reopenPalette(hasRunningCommand: Bool) {}
    func popExtensionToRoot() {}
    func clearSearchBar() {}
    func confirmExtensionAlert(_ alert: ExtensionAlert) async -> Bool { false }
    func chooseOpenWithOption(fileName: String, appNames: [String]) async -> Int? { nil }
    func runExtensionCommand(
        _ entry: AppEntry, arguments: [String: String] = [:], fallbackText: String? = nil,
        launchType: ExtensionLaunchType = .userInitiated, launchContext: [String: RenderValue] = [:]
    ) {}
}

final class ClipboardStore {}

enum Paster {
    @MainActor static func copyPlainText(_ text: String) {}
    @MainActor static func pasteString(_ text: String, previousApp: NSRunningApplication?) {}
    static func postCommandV(toPid pid: pid_t) {}
}

enum Permissions {
    static func ensureAccessibility() -> Bool { false }
}

enum AccessibilityText {
    static func selection(in app: NSRunningApplication) -> String? { nil }
}

enum AppLauncher {
    static func showInFinder(_ url: URL) {}
}
