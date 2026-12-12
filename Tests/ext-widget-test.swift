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

    static func main() {
        manifestParsesWidgetOnlyExtensionsAndIntervals()
        widgetPreferencesMergeAndOverrideExtensionDefaults()
        snapshotStripsFunctionHandlesPreservingData()
        templateKindsCoverAllSevenWidgetTypes()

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
}
