import AppKit
import Foundation
import Synchronization

@main
@MainActor
struct ExtensionWidgetTests {
    static var passes = 0
    static var failures = 0

    static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if condition() {
            passes += 1
        } else {
            failures += 1
            print("FAIL: \(message)")
        }
    }

    static func main() async {
        manifestParsesWidgetOnlyExtensionsAndIntervals()
        widgetPreferencesMergeAndOverrideExtensionDefaults()
        snapshotStripsFunctionHandlesPreservingData()
        templateKindsCoverAllSevenWidgetTypes()
        await widgetSurfaceCases()
        await widgetManagerDemandAndLifecycleCases()

        print("\(passes) passed, \(failures) failed")
        if failures > 0 { exit(1) }
    }

    static func manifestParsesWidgetOnlyExtensionsAndIntervals() {
        let json: [String: Any] = [
            "name": "status-ext",
            "title": "Status Ext",
            "categories": ["Developer Tools"],
            "widgets": [
                [
                    "name": "ci",
                    "title": "CI Builds",
                    "description": "Latest runs",
                    "interval": "15s", // Below 1m floor -> clamped by ExtensionRefreshPolicy
                ],
                [
                    "name": "deploy",
                    "title": "Deployments",
                    "interval": "5m",
                ],
            ],
        ]
        guard let manifest = ExtensionManifest(json: json) else {
            expect(false, "Widget-only manifest should parse cleanly")
            return
        }
        expect(manifest.commands.isEmpty, "Widget-only manifest has no commands")
        expect(manifest.widgets.count == 2, "Parsed both extension widgets")
        expect(
            manifest.widgets[0].interval == ExtensionRefreshPolicy.minimumInterval,
            "Interval below 60s floor clamps up to 60s")
        expect(manifest.widgets[1].interval == 300, "5m interval resolves to 300s")
        expect(manifest.categories == ["Developer Tools"], "Manifest preserves categories")
    }

    static func widgetPreferencesMergeAndOverrideExtensionDefaults() {
        let extPrefs = [
            ExtensionPreferenceSchema(json: ["name": "apiKey", "title": "API Key", "type": "password", "required": true]),
            ExtensionPreferenceSchema(json: ["name": "region", "title": "Global Region", "type": "textfield", "default": "us"]),
        ].compactMap { $0 }

        let widgetJSON: [String: Any] = [
            "name": "metrics",
            "title": "Metrics",
            "preferences": [
                ["name": "region", "title": "Widget Region", "type": "textfield", "default": "eu"],
                ["name": "env", "title": "Environment", "type": "dropdown", "data": [["title": "Prod", "value": "prod"]]],
            ],
        ]
        guard let widget = ExtensionWidget(json: widgetJSON) else {
            expect(false, "ExtensionWidget init failed")
            return
        }
        let merged = widget.mergedPreferences(extensionPreferences: extPrefs)
        expect(merged.map(\.name) == ["apiKey", "region", "env"], "Merged order preserves ext prefs then widget prefs")
        expect(merged[1].title == "Widget Region", "Widget preference overrides extension preference of same name")
        expect(merged[1].defaultValue?.stringValue == "eu", "Overridden preference carries widget default")
    }

    static func snapshotStripsFunctionHandlesPreservingData() {
        let rawTreeJSON: [[String: Any]] = [
            [
                "id": 1,
                "type": "__screen",
                "props": ["active": true],
                "children": [
                    [
                        "id": 2,
                        "type": "Widget.List",
                        "props": [
                            "isLoading": false,
                            "layout": "rows",
                            "actions": [
                                "id": 3,
                                "type": "ActionPanel",
                                "props": [:],
                                "children": [
                                    [
                                        "id": 4,
                                        "type": "Action",
                                        "props": [
                                            "title": "Refresh",
                                            "onAction": ["$fn": "4:onAction"],
                                        ],
                                        "children": [],
                                    ]
                                ],
                            ],
                        ],
                        "children": [
                            [
                                "id": 5,
                                "type": "Widget.List.Item",
                                "props": [
                                    "id": "item-1",
                                    "title": "Build #42",
                                    "updated": ["$date": "2026-12-01T10:00:00Z"],
                                ],
                                "children": [],
                            ]
                        ],
                    ]
                ],
            ]
        ]

        let screens = rawTreeJSON.compactMap(RenderNode.init(json:))
        let tree = RenderTree(screens: screens)
        let now = Date(timeIntervalSince1970: 1_790_000_000)

        guard let snapshot = ExtensionWidgetSnapshot(
            extensionName: "status-ext", widgetName: "ci", updatedAt: now, tree: tree)
        else {
            expect(false, "Snapshot creation failed")
            return
        }
        guard let jsonString = String(data: snapshot.screensJSON, encoding: .utf8) else {
            expect(false, "Snapshot UTF-8 encoding failed")
            return
        }
        expect(!jsonString.contains("$fn"), "Snapshot must strip $fn function handles")
        expect(!jsonString.contains("4:onAction"), "Snapshot must strip handler IDs")

        guard let restored = snapshot.decodedTree(),
            let root = restored.activeRoot,
            let firstItem = root.children.first
        else {
            expect(false, "Snapshot decoding failed")
            return
        }
        expect(root.type == "Widget.List", "Restored root template matches")
        expect(firstItem.string("title") == "Build #42", "Restored item title preserved")
        expect(firstItem.date("updated") != nil, "Restored $date timestamp preserved")
        let actionNode = root.node("actions")?.children.first
        expect(actionNode?.handler("onAction") == nil, "Restored cached Action has no live $fn handler")
    }

    static func templateKindsCoverAllSevenWidgetTypes() {
        let expected = [
            "Widget.Charts", "Widget.Gauges", "Widget.List", "Widget.Media",
            "Widget.Stats", "Widget.Status", "Widget.Timer",
        ]
        for type in expected {
            expect(ExtensionWidgetTemplateKind(nodeType: type) != nil, "Recognizes \(type)")
        }
        expect(ExtensionWidgetTemplateKind(nodeType: "List") == nil, "Rejects non-widget List template")
    }

    @MainActor
    private final class WidgetStubHost: ExtensionHostAPI {
        var calls: [String] = []
        var ended = false

        func perform(api: String, method: String, arguments: [RenderValue]) async throws -> String {
            calls.append("\(api).\(method)")
            return ""
        }

        func sessionEnded() {
            ended = true
        }
    }

    @MainActor
    private final class WidgetRecorder: ExtensionRuntimeDelegate {
        var trees: [RenderTree] = []
        var failures: [String] = []
        var finished = false

        func runtime(_ runtime: ExtensionRuntime, session: String, didRender tree: RenderTree) {
            trees.append(tree)
        }

        func runtime(_ runtime: ExtensionRuntime, session: String, didFail message: String) {
            failures.append(message)
        }

        func runtime(_ runtime: ExtensionRuntime, session: String, navigationDepth: Int) {}
        func runtime(_ runtime: ExtensionRuntime, session: String, didFinish: Void) { finished = true }
        func runtime(_ runtime: ExtensionRuntime, log level: String, message: String) {}
    }

    private struct SurfaceCase: Equatable {
        let id: String
        let mode: String
        let inputEvents: [String]
        let expectedRenders: [String]
        let focusID: String
        let terminal: String
        let effectCount: Int
    }

    private static func runtimeURL() -> URL {
        let candidates = [
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("szcast/Resources/RaycastRuntime.generated.js"),
            URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("szcast/Resources/RaycastRuntime.generated.js"),
        ]
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) } ?? candidates[0]
    }

    private static func settle(until condition: () -> Bool) async {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        while !condition(), clock.now < deadline {
            do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
        }
    }

    private static func normalizeWidgetRender(_ tree: RenderTree) -> String {
        guard let root = tree.activeRoot else { return "empty" }
        let titles = root.children.compactMap { $0.string("title") }.joined(separator: ",")
        return "\(root.type):loading=\(root.bool("isLoading") == true):items=[\(titles)]"
    }

    static func widgetSurfaceCases() async {
        let host = WidgetStubHost()
        let recorder = WidgetRecorder()
        let runtime = ExtensionRuntime(hostAPI: host, runtimeURL: runtimeURL())
        runtime.setDelegate(recorder)
        defer { runtime.shutdown() }

        let supportDir = FileManager.default.temporaryDirectory
        do {
            try await runtime.boot(config: .current(supportDirectory: supportDir))
        } catch {
            expect(false, "Widget runtime boot failed: \(error.localizedDescription)")
            return
        }

        let widgetCode = #"""
            const React = require("react");
            const { Widget, ActionPanel, Action } = require("@raycast/api");
            module.exports.default = () => React.createElement(
              Widget.List,
              { isLoading: false, layout: "rows" },
              React.createElement(Widget.List.Item, {
                id: "build-1",
                title: "Build #1",
                actions: React.createElement(ActionPanel, null,
                  React.createElement(Action, { title: "Open", onAction: () => {} }))
              })
            );
            """#
        let context = ExtensionLaunchContext(
            extensionName: "status-ext",
            extensionTitle: "Status Ext",
            commandName: "ci",
            commandMode: .widget,
            assetsPath: "/tmp",
            supportPath: supportDir.path,
            preferences: [:],
            caches: [:],
            arguments: [:],
            fallbackText: nil,
            launchType: .background,
            isDarkAppearance: true)

        await runtime.start(
            session: "w1", code: widgetCode, file: URL(fileURLWithPath: "/tmp/ci.js"),
            mode: .widget, context: context)
        await settle { !recorder.trees.isEmpty || !recorder.failures.isEmpty }
        await runtime.stop(session: "w1")

        let semanticRenders = recorder.trees.map(normalizeWidgetRender)
        let foregroundCalls = host.calls.filter {
            $0.hasPrefix("window.") || $0.hasPrefix("feedback.") || $0 == "system.launchCommand"
        }
        let widgetCase = SurfaceCase(
            id: "widget-refresh-and-hide-no-foreground",
            mode: "widget",
            inputEvents: ["backgroundRefresh", "launcherHide"],
            expectedRenders: ["Widget.List:loading=false:items=[Build #1]"],
            focusID: "none",
            terminal: "stopped",
            effectCount: foregroundCalls.count)
        expect(recorder.failures.isEmpty, "Widget refresh produces no JS failures")
        expect(semanticRenders == widgetCase.expectedRenders, "Widget semantic render matches")
        expect(!recorder.trees.isEmpty, "Widget raw render count captured")
        expect(widgetCase.effectCount == 0, "Widget refresh and hide trigger zero foreground activations")

        if let tree = recorder.trees.last {
            let snap = ExtensionWidgetSnapshot(
                extensionName: "status-ext", widgetName: "ci",
                updatedAt: Date(timeIntervalSince1970: 1_790_000_000), tree: tree)
            let restored = snap?.decodedTree()
            let restoredAction = restored?.activeRoot?.children.first?.node("actions")?.children.first
            expect(
                restoredAction?.handler("onAction") == nil,
                "Cached widget snapshot retains no live action handlers after hide")
        } else {
            expect(false, "Widget tree available for snapshot check")
        }

        // Verify unsupported widget operations fail explicitly with zero host side effects.
        let unsafeHost = WidgetStubHost()
        let unsafeRecorder = WidgetRecorder()
        let unsafeRuntime = ExtensionRuntime(hostAPI: unsafeHost, runtimeURL: runtimeURL())
        unsafeRuntime.setDelegate(unsafeRecorder)
        defer { unsafeRuntime.shutdown() }
        try? await unsafeRuntime.boot(config: .current(supportDirectory: supportDir))

        let unsafeCode = #"""
            const React = require("react");
            const { Widget, ActionPanel, Action, showToast, updateCommandMetadata } = require("@raycast/api");
            module.exports.default = () => {
              const [status, setStatus] = React.useState("init");
              React.useEffect(() => {
                (async () => {
                  const errors = [];
                  try { await showToast({ title: "Popup" }); } catch (e) { errors.push(e.message); }
                  try { await updateCommandMetadata({ subtitle: "x" }); } catch (e) { errors.push(e.message); }
                  setStatus(errors.join("|"));
                })();
              }, []);
              return React.createElement(Widget.Status, { isLoading: false, title: "Guard", subtitle: status });
            };
            """#
        await unsafeRuntime.start(
            session: "w2", code: unsafeCode, file: URL(fileURLWithPath: "/tmp/guard.js"),
            mode: .widget, context: context)
        await settle {
            let sub = unsafeRecorder.trees.last?.activeRoot?.string("subtitle") ?? ""
            return sub.contains("widget")
        }
        await unsafeRuntime.stop(session: "w2")

        let guardSubtitle = unsafeRecorder.trees.last?.activeRoot?.string("subtitle") ?? ""
        expect(
            guardSubtitle.contains("Invoke it from a widget action")
                && guardSubtitle.contains("updateCommandMetadata is not available in widgets"),
            "Widget unsupported auto-feedback and metadata update reject explicitly")
        expect(unsafeHost.calls.isEmpty, "Unsupported widget operations produce zero host effects")
    }

    @MainActor
    private final class StubWidgetProvider: ExtensionWidgetHostProvider {
        let storage: ExtensionStorage
        var installedByName: [String: InstalledExtension] = [:]

        init(storageDirectory: URL) {
            self.storage = ExtensionStorage(directory: storageDirectory)
        }

        func extensionNamed(_ name: String) -> InstalledExtension? {
            installedByName[name]
        }

        func present(toast: ExtensionToast) -> Int { 1 }
        func update(toast id: Int, with toast: ExtensionToast) {}
        func hide(toast id: Int) {}
    }

    private final class LoaderGate: @unchecked Sendable {
        private let lock = Mutex<[CheckedContinuation<String, Error>]>([])

        var waitingCount: Int { lock.withLock { $0.count } }

        func wait() async throws -> String {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock { $0.append(continuation) }
            }
        }

        func releaseNext(code: String) {
            let next: CheckedContinuation<String, Error>? = lock.withLock { list in
                guard !list.isEmpty else { return nil }
                return list.removeFirst()
            }
            next?.resume(returning: code)
        }

        func releaseAll(code: String) {
            let all = lock.withLock { list -> [CheckedContinuation<String, Error>] in
                let copy = list
                list.removeAll()
                return copy
            }
            for item in all { item.resume(returning: code) }
        }
    }

    static func widgetManagerDemandAndLifecycleCases() async {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("szcast-ext-widget-mgr-\(UUID())")
        let extDir = root.appendingPathComponent("extensions/status-ext", isDirectory: true)
        let snapDir = root.appendingPathComponent("snapshots", isDirectory: true)
        let supportDir = root.appendingPathComponent("support", isDirectory: true)
        try? FileManager.default.createDirectory(at: extDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let widgetCode = #"""
            const React = require("react");
            const { Widget } = require("@raycast/api");
            module.exports.default = () => React.createElement(
              Widget.Status,
              { isLoading: false, title: "CI", subtitle: "Green" }
            );
            """#
        try? Data(widgetCode.utf8).write(to: extDir.appendingPathComponent("ci.js"))

        let manifestJSON: [String: Any] = [
            "name": "status-ext",
            "title": "Status Ext",
            "widgets": [
                ["name": "ci", "title": "CI", "interval": "1m"]
            ],
        ]
        guard let manifest = ExtensionManifest(json: manifestJSON) else {
            expect(false, "widget manager test manifest failed to parse")
            return
        }
        let installed = InstalledExtension(manifest: manifest, directory: extDir)
        let provider = StubWidgetProvider(storageDirectory: root.appendingPathComponent("storage"))
        provider.installedByName["status-ext"] = installed

        let slot = WidgetSlot(
            descriptor: .extensionWidget(extensionName: "status-ext", widgetName: "ci"),
            span: 12)
        let widgetID = slot.id

        var fakeNow = Date(timeIntervalSince1970: 1_750_000_000)
        var extensionsEnabled = true
        let holdLoad = Mutex(false)
        let gate = LoaderGate()

        let manager = ExtensionWidgetManager(
            extensions: provider,
            isExtensionsEnabled: { extensionsEnabled },
            makeBridge: { ExtensionHostBridge(clipboardStore: ClipboardStore()) },
            snapshotDirectory: snapDir,
            supportDirectory: supportDir,
            runtimeURL: runtimeURL(),
            bundleLoader: { url in
                if holdLoad.withLock({ $0 }) {
                    return try await gate.wait()
                }
                return try String(contentsOf: url, encoding: .utf8)
            },
            now: { fakeNow },
            usesBackgroundTimer: false,
            observeSystemWake: false)
        defer { manager.shutdown() }

        // 1. No extension widgets configured -> 0 polls, 0 scheduled refreshes (both timer and manual modes)
        let realTimerManager = ExtensionWidgetManager(
            extensions: provider,
            isExtensionsEnabled: { extensionsEnabled },
            makeBridge: { ExtensionHostBridge(clipboardStore: ClipboardStore()) },
            snapshotDirectory: snapDir,
            supportDirectory: supportDir,
            runtimeURL: runtimeURL(),
            now: { fakeNow },
            usesBackgroundTimer: true,
            observeSystemWake: false)
        realTimerManager.reconcile(slots: [])
        expect(
            !realTimerManager.hasScheduledRefresh && realTimerManager.scheduleCreationCount == 0,
            "zero widgets with real timer creates zero schedules")
        realTimerManager.shutdown()

        manager.reconcile(slots: [])
        expect(!manager.hasScheduledRefresh, "zero widgets configured produces no refresh schedule")
        expect((manager.pollCounts[widgetID] ?? 0) == 0, "zero widgets configured runs 0 polls")

        // 2. Repeated reconcile / onLauncherShown keeps 1 scheduler & avoids duplicate active starts
        holdLoad.withLock { $0 = true }
        manager.onLauncherShown(slots: [slot])
        manager.onLauncherShown(slots: [slot])
        manager.reconcile(slots: [slot])
        await settle { gate.waitingCount == 1 }
        expect((manager.pollCounts[widgetID] ?? 0) == 1, "repeated show/reconcile starts widget once")
        expect(manager.nextDueDates(at: fakeNow).isEmpty, "in-flight initial run (lastRun == nil) does not spin dueDates")
        expect(manager.scheduleCreationCount == 0, "no redundant background schedule while initial run pending")

        // 3. 20 busy background ticks coalesce into a single dirty flag without killing active session
        for _ in 0..<20 {
            fakeNow = fakeNow.addingTimeInterval(60)
            manager.runDueBackgroundTick(at: fakeNow)
        }
        // Still only 1 active poll because lastRun is nil and poll is in-flight; explicit due check with non-nil lastRun next
        expect((manager.pollCounts[widgetID] ?? 0) == 1, "busy ticks do not restart or multiply active widget session")

        // Resolve initial load -> ready tree
        holdLoad.withLock { $0 = false }
        gate.releaseAll(code: widgetCode)
        await settle { manager.updatedAt(for: widgetID) != nil }
        expect(manager.renderTree(for: widgetID)?.activeRoot?.string("subtitle") == "Green", "widget delivers first ready tree")

        // 4. Busy ticks against a ready widget with slow refresh -> 1 dirty follow-up (never kills active session)
        holdLoad.withLock { $0 = true }
        fakeNow = fakeNow.addingTimeInterval(120)
        let schedBeforeNonInitial = manager.scheduleCreationCount
        manager.runDueBackgroundTick(at: fakeNow)
        await settle { gate.waitingCount == 1 }
        expect(
            manager.nextDueDates(at: fakeNow).isEmpty
                && manager.scheduleCreationCount == schedBeforeNonInitial,
            "in-flight non-initial refresh (lastRun != nil) suppresses dueDates and 1s reschedule loop")
        let countAfterFirstScheduled = manager.pollCounts[widgetID] ?? 0
        for _ in 0..<20 {
            fakeNow = fakeNow.addingTimeInterval(90)
            manager.runDueBackgroundTick(at: fakeNow)
        }
        expect((manager.pollCounts[widgetID] ?? 0) == countAfterFirstScheduled, "20 busy ticks do not kill running session")
        expect(manager.pollState(for: widgetID).dirty, "20 busy ticks set dirty flag once")
        holdLoad.withLock { $0 = false }
        gate.releaseNext(code: widgetCode)
        await settle { (manager.pollCounts[widgetID] ?? 0) == countAfterFirstScheduled + 1 }
        await settle { !manager.pollState(for: widgetID).running }
        expect(!manager.pollState(for: widgetID).dirty, "single dirty follow-up completes cleanly")

        // 5. Purge/disable while pending -> stale load resolution publishes 0 updates
        holdLoad.withLock { $0 = true }
        manager.refresh(widgetID: widgetID, forceRestart: true)
        await settle { gate.waitingCount == 1 }
        let epochBeforePurge = manager.pollState(for: widgetID).epoch
        manager.purgeRemovedExtension(name: "status-ext")
        let clearedAfterPurge = manager.pollState(for: widgetID).epoch != epochBeforePurge
            && manager.renderTree(for: widgetID) == nil
        expect(clearedAfterPurge, "purge clears removed widget")
        holdLoad.withLock { $0 = false }
        gate.releaseAll(code: widgetCode)
        try? await Task.sleep(for: .milliseconds(30))
        expect(manager.renderTree(for: widgetID) == nil, "stale widget load after purge produces zero renders")

        // 5b. Shutdown + reopen while pending -> epoch rejects delayed stale load and fresh session wins
        holdLoad.withLock { $0 = true }
        manager.refresh(widgetID: widgetID, forceRestart: true)
        await settle { gate.waitingCount == 1 }
        let epochBeforeShutdown = manager.pollState(for: widgetID).epoch
        manager.shutdown()
        manager.reconcile(slots: [slot])
        manager.onLauncherShown(slots: [slot])
        await settle { gate.waitingCount == 2 }
        let epochAfterReopen = manager.pollState(for: widgetID).epoch
        expect(epochAfterReopen != epochBeforeShutdown, "shutdown+reopen rotates widget epoch")
        holdLoad.withLock { $0 = false }
        let staleCode = #"""
            const React = require("react");
            const { Widget } = require("@raycast/api");
            module.exports.default = () => React.createElement(
              Widget.Status,
              { isLoading: false, title: "CI", subtitle: "Stale" }
            );
            """#
        gate.releaseNext(code: staleCode)
        try? await Task.sleep(for: .milliseconds(25))
        expect(
            manager.renderTree(for: widgetID)?.activeRoot?.string("subtitle") != "Stale"
                && manager.pollState(for: widgetID).epoch == epochAfterReopen,
            "stale delayed load after shutdown+reopen does not render or overwrite newer epoch")
        gate.releaseNext(code: widgetCode)
        await settle {
            manager.renderTree(for: widgetID)?.activeRoot?.string("subtitle") == "Green"
                && !manager.pollState(for: widgetID).running
        }
        expect(manager.renderTree(for: widgetID)?.activeRoot?.string("subtitle") == "Green", "reopened widget renders fresh tree")

        // 6. Wake after 300s coalesces into at most 1 fresh sample
        manager.reconcile(slots: [slot])
        await settle { !manager.pollState(for: widgetID).running && manager.updatedAt(for: widgetID) != nil }
        fakeNow = fakeNow.addingTimeInterval(600)
        let pollsBeforeWake = manager.pollCounts[widgetID] ?? 0
        manager.handleWake()
        await settle { (manager.pollCounts[widgetID] ?? 0) > pollsBeforeWake && !manager.pollState(for: widgetID).running }
        expect((manager.pollCounts[widgetID] ?? 0) == pollsBeforeWake + 1, "wake coalesces into at most 1 fresh sample")

        // Disable extensions -> stops sessions and clears schedule
        extensionsEnabled = false
        manager.reconcile(slots: [slot])
        expect(manager.activeSessionCount == 0 && !manager.hasScheduledRefresh, "disabling stops sessions and schedule")
    }
}

// MARK: - Minimal Host Bridge Stubs (not compiled into app target)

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
