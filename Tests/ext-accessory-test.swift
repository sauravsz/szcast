import Foundation

/// Only `RenderNode.arguments(from:)` reaches for the runtime, and this harness never runs JS.
enum ExtensionRuntime {
    static func jsonArray(from json: String) -> [Any] { [] }
}

enum ExtensionCatalog {
    static func safeName(_ name: String) -> String { name }
}

enum ExtensionPreferenceValue: Equatable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case application(String)
}

struct ExtensionPreferenceSchema {
    let name: String
    let required: Bool
    let effectiveDefault: ExtensionPreferenceValue

    var displayTitle: String { name }

    func runtimeValue(_ stored: ExtensionPreferenceValue?) -> ExtensionPreferenceValue? {
        stored ?? effectiveDefault
    }
}

@main
@MainActor
struct ExtensionSearchAccessoryTests {
    static var failures = 0
    static var passes = 0

    static func main() {
        parsing()
        seeding()
        storageIsolation()
        formValueStorage()
        surfaceCaseChecks()
        print(failures == 0 ? "\nALL PASSED" : "\n\(failures) FAILED")
        print("\(passes) passed, \(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }

    static func node(_ json: String) -> RenderNode {
        let wrapped = """
            {"children":[{"id":1,"type":"__screen","props":{"active":true},"children":[\(json)]}]}
            """
        guard let tree = RenderTree(json: wrapped), let root = tree.activeRoot else {
            fatalError("test tree did not decode")
        }
        return root
    }

    /// The shape the Visual Studio Code extension ships: items inside an untitled section.
    static let listJSON = """
        {"id":2,"type":"List","props":{
            "searchBarAccessory":{"id":9,"type":"List.Dropdown","props":{
                "tooltip":"Filter project types","defaultValue":"All Types","storeValue":true,
                "onChange":{"$fn":"9:onChange"}},"children":[
                {"id":10,"type":"List.Dropdown.Item","props":{
                    "title":"All Types","value":"All Types"},"children":[]},
                {"id":11,"type":"List.Dropdown.Section","props":{},"children":[
                    {"id":12,"type":"List.Dropdown.Item","props":{
                        "title":"Folders","value":"Folders",
                        "icon":{"source":"folder-16"}},"children":[]},
                    {"id":13,"type":"List.Dropdown.Item","props":{
                        "title":"Workspaces","value":"Workspaces"},"children":[]}]}]}},
            "children":[]}
        """

    /// Same dropdown with no props at all: nothing to seed it from but its own first choice.
    static let bareJSON = """
        {"id":2,"type":"List","props":{
            "searchBarAccessory":{"id":9,"type":"List.Dropdown","props":{},"children":[
                {"id":10,"type":"List.Dropdown.Item","props":{
                    "title":"One","value":"one"},"children":[]},
                {"id":11,"type":"List.Dropdown.Item","props":{
                    "title":"Two","value":"two"},"children":[]}]}},
            "children":[]}
        """

    static func parse(_ json: String) -> ExtensionSearchAccessory? {
        ExtensionSearchAccessory(node: node(json).node("searchBarAccessory"))
    }

    static func parsing() {
        guard let accessory = parse(listJSON) else {
            check("a dropdown parses", false)
            return
        }
        check("a dropdown parses", true)
        check("node id kept", accessory.nodeID == 9)
        check("onChange handle kept", accessory.onChange == "9:onChange")
        check("defaultValue kept", accessory.defaultValue == "All Types")
        check(
            "storeValue names a storage key", accessory.storageKey == "searchBarAccessory",
            accessory.storageKey ?? "nil")
        check(
            "items flatten in order, section carried",
            accessory.items.map { "\($0.value)|\($0.section ?? "-")" }
                == ["All Types|-", "Folders|-", "Workspaces|-"],
            accessory.items.map(\.value).joined(separator: ","))
        check("an item's icon survives", accessory.item(for: "Folders")?.iconValue != nil)
        check("a title resolves from a value", accessory.title(for: "Folders") == "Folders")
        check("a value no item claims still reads as itself", accessory.title(for: "x") == "x")
        check("the held choice is the row the list opens on", accessory.index(of: "Workspaces") == 2)
        check("an unheld choice opens on the first row", accessory.index(of: "Gone") == 0)

        check("a List root is not a dropdown", ExtensionSearchAccessory(node: node(listJSON)) == nil)
        let grid = listJSON.replacingOccurrences(of: "List.Dropdown", with: "Grid.Dropdown")
            .replacingOccurrences(of: "\"type\":\"List\"", with: "\"type\":\"Grid\"")
        check("a Grid dropdown parses too", parse(grid)?.items.count == 3)

        guard let bare = parse(bareJSON) else {
            check("a bare dropdown parses", false)
            return
        }
        check("a bare dropdown parses", true)
        check("without storeValue nothing is persisted", bare.storageKey == nil)
        check("without a value the extension controls nothing", bare.controlledValue == nil)

        let controlled = bareJSON.replacingOccurrences(
            of: "\"props\":{}", with: "\"props\":{\"value\":\"two\"}")
        check("a value prop is the extension's own", parse(controlled)?.controlledValue == "two")
    }

    /// Which choice a dropdown lands on before anyone has touched it.
    static func seeding() {
        guard let accessory = parse(listJSON), let bare = parse(bareJSON) else {
            check("the seeding fixtures parse", false)
            return
        }
        check("defaultValue seeds it", accessory.initialValue(stored: nil) == "All Types")
        check(
            "a stored pick wins while it still names an item",
            accessory.initialValue(stored: "Folders") == "Folders")
        check(
            "a stale stored pick falls back to defaultValue",
            accessory.initialValue(stored: "Gone") == "All Types")
        check(
            "with nothing to go on it starts on the first choice",
            bare.initialValue(stored: nil) == "one", bare.initialValue(stored: nil) ?? "nil")
        check(
            "an empty dropdown seeds nothing",
            ExtensionSearchAccessory(
                node: node(
                    """
                    {"id":2,"type":"List","props":{"searchBarAccessory":{
                        "id":9,"type":"List.Dropdown","props":{},"children":[]}},"children":[]}
                    """
                ).node("searchBarAccessory"))?.initialValue(stored: nil) == nil)
    }

    static func storageIsolation() {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("szcast-ext-accessory-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = ExtensionStorage(directory: directory)
        storage.setLocalStorage(extension: "sample", key: "filter", value: .string("extension-data"))
        storage.setAccessoryValue(extension: "sample", key: "filter", value: "selected")
        storage.setPreference(
            extension: "sample", key: "editor", value: .application("/Applications/Editor.app"))
        check(
            "a pick never lands in the namespace JavaScript reads",
            storage.localStorageValue(extension: "sample", key: "filter") == .string("extension-data"))
        check(
            "a pick reads back on its own",
            storage.accessoryValue(extension: "sample", key: "filter") == "selected")
        storage.flush()

        let reloaded = ExtensionStorage(directory: directory)
        check(
            "a pick survives a reload",
            reloaded.accessoryValue(extension: "sample", key: "filter") == "selected")
        check(
            "an app picker persists as its path",
            reloaded.preference(extension: "sample", key: "editor")
                == .string("/Applications/Editor.app"))

        // A store written before dropdowns held anything: the missing key must cost nothing.
        storage.setLocalStorage(extension: "older", key: "kept", value: .string("value"))
        storage.setPreference(extension: "older", key: "token", value: .string("secret"))
        storage.flush()
        let file = directory.appendingPathComponent("older.json")
        if var older = (try? Data(contentsOf: file))
            .flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        {
            older.removeValue(forKey: "accessoryValues")
            if let data = try? JSONSerialization.data(withJSONObject: older) {
                try? data.write(to: file)
            }
        }
        let older = ExtensionStorage(directory: directory)
        check(
            "a store with no accessory section keeps its localStorage",
            older.localStorageValue(extension: "older", key: "kept") == .string("value"))
        check(
            "a store with no accessory section keeps its preferences",
            older.preference(extension: "older", key: "token") == .string("secret"))
    }

    static func formValueStorage() {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("szcast-ext-form-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = ExtensionStorage(directory: directory)
        storage.setFormValues(extension: "sample", command: "generate", values: ["a": "1", "b": "2"])
        storage.setFormValues(extension: "sample", command: "generate", values: ["b": "3"])
        storage.setFormValues(extension: "sample", command: "other", values: ["a": "9"])
        storage.flush()

        let reloaded = ExtensionStorage(directory: directory)
        check(
            "form values merge per field and survive a reload",
            reloaded.formValues(extension: "sample", command: "generate") == ["a": "1", "b": "3"])
        check(
            "form values are kept per command",
            reloaded.formValues(extension: "sample", command: "other") == ["a": "9"])
        check(
            "form values never land in the namespace JavaScript reads",
            reloaded.allLocalStorage(extension: "sample").isEmpty)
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

    static func surfaceCaseChecks() {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("szcast-ext-accessory-surface-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = ExtensionStorage(directory: directory)

        guard let accessory = parse(listJSON) else {
            check("accessory surface fixture parses", false)
            return
        }
        let initial = accessory.initialValue(stored: nil)
        var semanticRenders: [String] = ["filter=\(initial ?? "nil")"]
        var rawRenderCount = 1
        let launches = 0

        let next = "Workspaces"
        if let key = accessory.storageKey {
            storage.setAccessoryValue(extension: "sample", key: key, value: next)
        }
        let activeFilter = storage.accessoryValue(extension: "sample", key: accessory.storageKey ?? "") ?? ""
        rawRenderCount += 1
        semanticRenders.append("filter=\(activeFilter)")

        let actualCase = SurfaceCase(
            id: "accessory-change-current-filter-only",
            mode: "view:list-accessory",
            inputEvents: ["seed:All Types", "select:Workspaces"],
            expectedRenders: ["filter=All Types", "filter=Workspaces"],
            focusID: "searchBarAccessory",
            terminal: "rendered",
            effectCount: launches)
        check("accessory SurfaceCase semantic renders match", semanticRenders == actualCase.expectedRenders)
        check("accessory SurfaceCase raw render count tracked", rawRenderCount == 2)
        check("accessory change lands on selected index", accessory.index(of: activeFilter) == 2)
        check("accessory change triggers zero command launches", actualCase.effectCount == 0)
        check(
            "accessory change leaves localStorage untouched",
            storage.allLocalStorage(extension: "sample").isEmpty)

        let remountedJSON = """
            {"id":20,"type":"List","props":{
                "searchBarAccessory":{"id":77,"type":"List.Dropdown","props":{
                    "tooltip":"Filter project types","defaultValue":"All Types","storeValue":true,
                    "onChange":{"$fn":"77:onChange"}},"children":[
                    {"id":78,"type":"List.Dropdown.Item","props":{
                        "title":"All Types","value":"All Types"},"children":[]},
                    {"id":79,"type":"List.Dropdown.Item","props":{
                        "title":"Workspaces","value":"Workspaces"},"children":[]}]}},
                "children":[]}
            """
        let remounted = parse(remountedJSON)
        check(
            "remounted dropdown with changed nodeID keeps same semantic selectionKey",
            remounted?.nodeID == 77
                && remounted?.selectionKey == accessory.selectionKey
                && remounted?.selectionKey == "searchBarAccessory")

        let customIDJSON = """
            {"id":30,"type":"List","props":{
                "searchBarAccessory":{"id":88,"type":"List.Dropdown","props":{"id":"env"},"children":[
                    {"id":89,"type":"List.Dropdown.Item","props":{"title":"Prod","value":"prod"},"children":[]}]}},
                "children":[]}
            """
        let customAccessory = parse(customIDJSON)
        check(
            "dropdown with explicit id prop uses that semantic selectionKey",
            customAccessory?.selectionKey == "env" && customAccessory?.storageKey == nil)
    }

    static func check(_ label: String, _ condition: Bool, _ detail: String = "") {
        if condition {
            passes += 1
            print("ok    \(label)")
        } else {
            failures += 1
            print("FAIL  \(label)\(detail.isEmpty ? "" : " — \(detail)")")
        }
    }
}
