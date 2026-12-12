import Foundation

/// Stable identifier pairing an installed extension name and one declared widget name.
struct ExtensionWidgetRef: Hashable, Codable, Sendable, Identifiable {
    let extensionName: String
    let widgetName: String

    var id: String {
        WidgetDescriptor.extensionWidget(extensionName: extensionName, widgetName: widgetName).id
    }
}

/// Lifecycle state surfaced for an extension widget slot.
enum ExtensionWidgetStatus: Equatable, Sendable {
    case idle
    case loading
    case ready(updatedAt: Date)
    case missingRequiredPreferences([ExtensionPreferenceSchema])
    case failed(String)

    var errorMessage: String? {
        if case .failed(let message) = self { return message }
        return nil
    }
}

/// Template families exposed by `@raycast/api`'s `Widget.*` namespace.
enum ExtensionWidgetTemplateKind: String, CaseIterable, Sendable {
    case charts = "Widget.Charts"
    case gauges = "Widget.Gauges"
    case list = "Widget.List"
    case media = "Widget.Media"
    case stats = "Widget.Stats"
    case status = "Widget.Status"
    case timer = "Widget.Timer"

    init?(nodeType: String) {
        self.init(rawValue: nodeType)
    }
}

/// On-disk sanitized snapshot cached across palette dismissals with `$fn` handlers stripped.
struct ExtensionWidgetSnapshot: Codable, Sendable {
    let extensionName: String
    let widgetName: String
    let updatedAt: Date
    let screensJSON: Data

    init?(
        extensionName: String,
        widgetName: String,
        updatedAt: Date,
        tree: RenderTree
    ) {
        let sanitizedScreens = tree.screens.map { $0.widgetSanitizedJSONObject() }
        guard let data = try? JSONSerialization.data(withJSONObject: sanitizedScreens, options: [])
        else { return nil }
        self.extensionName = extensionName
        self.widgetName = widgetName
        self.updatedAt = updatedAt
        screensJSON = data
    }

    func decodedTree() -> RenderTree? {
        guard let rawScreens = try? JSONSerialization.jsonObject(with: screensJSON, options: []) as? [[String: Any]]
        else { return nil }
        let nodes = rawScreens.compactMap(RenderNode.init(json:))
        guard !nodes.isEmpty else { return nil }
        return RenderTree(screens: nodes)
    }
}

/// Persistent scheduling & failure backoff state for a widget with a manifest `interval`.
struct ExtensionWidgetScheduleRecord: Codable, Sendable {
    var lastRun: Date?
    var consecutiveFailures: Int = 0
    var lastError: String?
}

extension RenderNode {
    /// Serializes a node into JSON-safe dictionaries while dropping function (`$fn`) handlers so
    /// cached snapshots never display stale callbacks before the live runtime rehydrates.
    func widgetSanitizedJSONObject() -> [String: Any] {
        var jsonProps: [String: Any] = [:]
        for (key, value) in props {
            if let sanitized = value.widgetSanitizedJSONValue() {
                jsonProps[key] = sanitized
            }
        }
        var result: [String: Any] = [
            "id": id,
            "type": type,
            "props": jsonProps,
            "children": children.map { $0.widgetSanitizedJSONObject() },
        ]
        if let text {
            result["text"] = text
        }
        return result
    }
}

extension RenderValue {
    fileprivate func widgetSanitizedJSONValue() -> Any? {
        switch self {
        case .string(let value):
            return value
        case .number(let value):
            return value
        case .bool(let value):
            return value
        case .date(let date):
            return ["$date": date.formatted(.iso8601)]
        case .handler:
            return nil
        case .array(let values):
            return values.compactMap { $0.widgetSanitizedJSONValue() }
        case .object(let dict):
            var sanitized: [String: Any] = [:]
            for (key, value) in dict {
                if let entry = value.widgetSanitizedJSONValue() {
                    sanitized[key] = entry
                }
            }
            return sanitized
        case .node(let node):
            return node.widgetSanitizedJSONObject()
        case .null:
            return NSNull()
        }
    }
}
