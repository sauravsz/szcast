import Foundation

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
                    "interval": "15s", // Below 1m floor -> clamped to nil by ExtensionRefreshPolicy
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
}
