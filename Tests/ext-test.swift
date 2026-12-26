// Compiles the real engine sources against JavaScriptCore; pass a directory to run one.

import AppKit
import Foundation
import SwiftUI

@main
struct ExtensionTests {
    static func main() async {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if let directory = arguments.first {
            await runInstalledExtension(
                directory: URL(fileURLWithPath: directory), command: arguments.dropFirst().first)
        } else {
            await runChecks()
        }
    }

    // MARK: - Harness plumbing

    /// `proc` and `fetch` are the app's real ones; main-actor calls get canned answers.
    @MainActor
    final class StubHost: ExtensionHostAPI {
        var calls: [String] = []
        var toasts: [String] = []
        var huds: [String] = []
        var storedForms: [(command: String, values: [String: String])] = []
        private let fetcher = ExtensionFetcher()
        private let sockets = ExtensionWebSocketBridge()

        func perform(api: String, method: String, arguments: [RenderValue]) async throws -> String {
            calls.append("\(api).\(method)")
            if api == "proc", method == "wait" {
                return ExtensionRuntime.jsonString(
                    from: try await ExtensionAsyncProcess.wait(arguments.first))
            }
            if api == "proc", method == "read" {
                return ExtensionRuntime.jsonString(from: try await ExtensionAsyncProcess.read(arguments))
            }
            if api == "fetch" {
                return ExtensionRuntime.jsonString(from: try await fetcher.request(arguments.first))
            }
            if api == "websocket" {
                return ExtensionRuntime.jsonString(
                    from: try await sockets.perform(method: method, arguments: arguments))
            }
            if api == "dns" {
                return ExtensionRuntime.jsonString(from: await ExtensionNameResolver.resolve(arguments.first))
            }
            switch "\(api).\(method)" {
            case "feedback.showToast":
                toasts.append(arguments.first?.objectValue?["title"]?.stringValue ?? "")
                return "1"
            case "feedback.showHUD":
                huds.append(arguments.first?.stringValue ?? "")
                return ""
            case "form.store":
                storedForms.append(
                    (
                        arguments.first?.stringValue ?? "",
                        arguments.dropFirst().first?.objectValue?.compactMapValues(\.stringValue) ?? [:]
                    ))
                return ""
            case "storage.get", "clipboard.readText":
                return #""""#
            case "storage.all":
                return "{}"
            case "system.frontmostApplication":
                return
                    #"{"name":"Finder","path":"/System/Library/CoreServices/Finder.app","bundleId":"com.apple.finder"}"#
            case "system.applications":
                return "[]"
            default:
                return ""
            }
        }

        func sessionEnded() {
            sockets.closeAll()
        }
    }

    @MainActor
    final class Recorder: ExtensionRuntimeDelegate {
        var trees: [RenderTree] = []
        var failures: [String] = []
        var logs: [String] = []
        var finished = false

        func runtime(_ runtime: ExtensionRuntime, session: String, didRender tree: RenderTree) {
            trees.append(tree)
        }
        func runtime(_ runtime: ExtensionRuntime, session: String, didFail message: String) {
            failures.append(message)
        }
        func runtime(_ runtime: ExtensionRuntime, session: String, navigationDepth: Int) {}
        func runtime(_ runtime: ExtensionRuntime, session: String, didFinish: Void) { finished = true }
        func runtime(_ runtime: ExtensionRuntime, log level: String, message: String) {
            logs.append("[\(level)] \(message)")
        }
    }

    /// The generated runtime, found relative to this source file's repository.
    static func runtimeURL() -> URL {
        let candidates = [
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("szcast/Resources/RaycastRuntime.generated.js"),
            URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("szcast/Resources/RaycastRuntime.generated.js")
        ]
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) } ?? candidates[0]
    }

    @MainActor
    static func makeRuntime() -> (ExtensionRuntime, StubHost, Recorder) {
        let host = StubHost()
        let recorder = Recorder()
        let runtime = ExtensionRuntime(hostAPI: host, runtimeURL: runtimeURL())
        runtime.setDelegate(recorder)
        return (runtime, host, recorder)
    }

    static func launchContext(
        extensionName: String = "fixture", command: String = "fixture",
        mode: ExtensionCommandMode = .view, assets: String = "/tmp",
        preferences: [String: ExtensionPreferenceValue] = [:], formValues: [String: String] = [:],
        arguments: [String: String] = [:], isDarkAppearance: Bool = true
    ) -> ExtensionLaunchContext {
        ExtensionLaunchContext(
            extensionName: extensionName, extensionTitle: extensionName, commandName: command,
            commandMode: mode, assetsPath: assets, supportPath: "/tmp",
            preferences: preferences, caches: [:], formValues: formValues, arguments: arguments,
            fallbackText: nil, isDarkAppearance: isDarkAppearance)
    }

    /// `EXT_TEST_ARGS="hours=0,minutes=5"` — stands in for the palette's inline argument fields.
    static func environmentArguments() -> [String: String] {
        guard let raw = ProcessInfo.processInfo.environment["EXT_TEST_ARGS"] else { return [:] }
        var arguments: [String: String] = [:]
        for pair in raw.split(separator: ",") {
            let parts = pair.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            arguments[String(parts[0])] = String(parts[1])
        }
        return arguments
    }

    /// `EXT_TEST_PREFS` as JSON — strings and bools, what a manifest preference holds.
    static func environmentPreferences() -> [String: ExtensionPreferenceValue] {
        guard let raw = ProcessInfo.processInfo.environment["EXT_TEST_PREFS"],
            let json = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any]
        else { return [:] }
        return json.compactMapValues { value in
            if let flag = value as? Bool { return .bool(flag) }
            if let text = value as? String { return .string(text) }
            return nil
        }
    }

    /// Let the JS event loop and the main-actor host hops settle.
    static func settle(_ milliseconds: UInt64 = 250) async {
        try? await Task.sleep(nanoseconds: milliseconds * 1_000_000)
    }

    @MainActor
    static func settle(until condition: () -> Bool) async {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        while !condition(), clock.now < deadline {
            do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
        }
    }

    // MARK: - Results

    nonisolated(unsafe) static var failures = 0
    nonisolated(unsafe) static var passes = 0

    static func check(_ label: String, _ condition: Bool, _ detail: String = "") {
        if condition {
            passes += 1
        } else {
            failures += 1
            print("FAIL  \(label)\(detail.isEmpty ? "" : "\n      \(detail)")")
        }
    }

    // MARK: - Checks

    @MainActor
    static func runChecks() async {
        manifestChecks()
        renderNodeChecks()
        screenChecks()
        navigationSearchChecks()
        actionIconChecks()
        deepLinkChecks()
        nodeShimChecks()
        catalogAndNodeShimHardeningChecks()
        await runtimeChecks()
        await bundledModuleChecks()
        await navigationSearchRuntimeChecks()
        await searchAccessoryRuntimeChecks()
        await formStoreValueRuntimeChecks()
        await nodeContractChecks()
        await bufferEventChecks()
        await sharedArrayBufferChecks()
        await webAssemblyChecks()
        await asyncComponentChecks()
        await menuBarRuntimeChecks()
        await menuBarHostChecks()
        await ExtensionFetchTests.runChecks()
        await surfaceMatrixChecks()
        await sessionOwnershipChecks()
        await schedulingAndBudgetChecks()
        await compatibilityFixesAndDistributionChecks()

        print("\n\(passes) passed, \(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }

    @MainActor
    static func bundledModuleChecks() async {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("ext-bundled-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let source = base.appendingPathComponent("source", isDirectory: true)
        let package = source.appendingPathComponent("node_modules/bundled", isDirectory: true)
        let (runtime, _, recorder) = makeRuntime()
        defer { runtime.shutdown() }
        do {
            try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
            let manifest =
                #"{"name":"fixture","title":"Fixture","commands":[{"name":"main","title":"Main","mode":"view"}]}"#
            try Data(manifest.utf8).write(to: source.appendingPathComponent("package.json"))
            let command = #"""
                const React = require("react");
                const { Detail } = require("@raycast/api");
                const value = require("bundled");
                module.exports.default = () => React.createElement(Detail, { markdown: String(value) });
                """#
            try Data(command.utf8).write(to: source.appendingPathComponent("main.js"))
            try Data(#"{"exports":{".":"./index.js","./data":"./data.json"}}"#.utf8)
                .write(to: package.appendingPathComponent("package.json"))
            try Data(#"module.exports = require("bundled/data").value + 1;"#.utf8)
                .write(to: package.appendingPathComponent("index.js"))
            try Data(#"{"value":41}"#.utf8).write(to: package.appendingPathComponent("data.json"))
            let installed = try ExtensionCatalog.install(
                from: source, in: base.appendingPathComponent("installed"))
            let file = installed.directory.appendingPathComponent("main.js")
            try await runtime.boot(config: .current(supportDirectory: base))
            await runtime.start(
                session: "bundled", code: try String(contentsOf: file, encoding: .utf8), file: file,
                mode: .view, context: launchContext())
            await settle(until: { recorder.trees.last?.activeRoot?.string("markdown") == "42" })
            check(
                "installed packages resolve in JavaScriptCore",
                recorder.trees.last?.activeRoot?.string("markdown") == "42")
            check(
                "bundled packages report no native runtime failures", recorder.failures.isEmpty,
                recorder.failures.joined())
            await runtime.stop(session: "bundled")
        } catch {
            check("bundled module fixture completes", false, String(describing: error))
        }
    }

    static func nodeShimChecks() {
        let result = ExtensionNodeShims().perform(api: "os", method: "cpus", argsJSON: "[]")
        guard
            let data = result.data(using: .utf8),
            let envelope = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            envelope["ok"] as? Bool == true,
            let processors = envelope["value"] as? [[String: Any]]
        else {
            check("os.cpus host call succeeds", false, result)
            return
        }

        check(
            "os.cpus returns every processor",
            processors.count == ProcessInfo.processInfo.processorCount,
            "\(processors.count)")
        let expectedStates = Set(["user", "nice", "sys", "idle", "irq"])
        let valid = processors.allSatisfy { processor in
            guard
                processor["model"] is String,
                processor["speed"] is NSNumber,
                let times = processor["times"] as? [String: NSNumber],
                Set(times.keys) == expectedStates
            else { return false }
            return times.values.allSatisfy { $0.doubleValue.isFinite && $0.doubleValue >= 0 }
        }
        check("os.cpus returns finite Node timing fields", valid, result)

        func value(_ method: String) -> Any? {
            let result = ExtensionNodeShims().perform(api: "os", method: method, argsJSON: "[]")
            guard let data = result.data(using: .utf8),
                let envelope = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                envelope["ok"] as? Bool == true
            else { return nil }
            return envelope["value"]
        }
        let uptime = (value("uptime") as? NSNumber)?.doubleValue
        check("os.uptime returns the system uptime", uptime.map { $0 > 0 } == true)
        let freeMemory = (value("freemem") as? NSNumber)?.doubleValue
        check(
            "os.freemem returns finite bytes",
            freeMemory.map { $0.isFinite && $0 >= 0 && $0 <= Double(ProcessInfo.processInfo.physicalMemory) }
                == true)
        let loadAverages = value("loadavg") as? [NSNumber]
        check(
            "os.loadavg returns three finite values",
            loadAverages?.count == 3
                && loadAverages?.allSatisfy { $0.doubleValue.isFinite && $0.doubleValue >= 0 } == true)

        let interfaces = value("networkInterfaces") as? [[String: Any]] ?? []
        check(
            "os.networkInterfaces lists the IPv4 loopback as internal",
            interfaces.contains {
                $0["address"] as? String == "127.0.0.1" && $0["family"] as? String == "IPv4"
                    && $0["internal"] as? Bool == true && $0["cidr"] as? String == "127.0.0.1/8"
            },
            "\(interfaces)")
        check(
            "os.networkInterfaces never exposes a hardware address",
            !interfaces.isEmpty && interfaces.allSatisfy { $0["mac"] as? String == "00:00:00:00:00:00" })
        check(
            "os.networkInterfaces gives a scope ID to IPv6 addresses only",
            interfaces.allSatisfy { ($0["scopeid"] is NSNumber) == ($0["family"] as? String == "IPv6") })
    }

    static func catalogAndNodeShimHardeningChecks() {
        check(
            "ExtensionCatalog rejects path traversal and invalid segment names",
            !ExtensionCatalog.isValidManifestName("../evil")
                && !ExtensionCatalog.isValidManifestName("foo/bar")
                && !ExtensionCatalog.isValidManifestName("@scope/..")
                && !ExtensionCatalog.isValidManifestName("@@")
                && !ExtensionCatalog.isValidCommandName("../cmd")
                && !ExtensionCatalog.isValidCommandName("a:b")
                && ExtensionCatalog.isValidManifestName("@scope/pkg")
                && ExtensionCatalog.isValidCommandName("cmd-1"))

        let fm = FileManager.default
        let root = fm.temporaryDirectory
            .appendingPathComponent("ext-hardening-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("src", isDirectory: true)
        let installDir = root.appendingPathComponent("installed", isDirectory: true)
        let outside = root.appendingPathComponent("outside.js")
        do {
            try fm.createDirectory(at: source, withIntermediateDirectories: true)
            try Data("module.exports = {};".utf8).write(to: outside)
            let badManifest =
                #"{"name":"../escape","title":"Bad","commands":[{"name":"main","title":"Main","mode":"view"}]}"#
            try Data(badManifest.utf8).write(to: source.appendingPathComponent("package.json"))
            try Data("module.exports = {};".utf8).write(to: source.appendingPathComponent("main.js"))
            var rejectedBadManifest = false
            do {
                _ = try ExtensionCatalog.install(from: source, in: installDir)
            } catch {
                rejectedBadManifest = true
            }
            check("ExtensionCatalog.install rejects traversal manifest name", rejectedBadManifest)

            let symlinkManifest =
                #"{"name":"good","title":"Good","commands":[{"name":"cmd","title":"Cmd","mode":"view"}]}"#
            try Data(symlinkManifest.utf8).write(to: source.appendingPathComponent("package.json"))
            try fm.createSymbolicLink(
                at: source.appendingPathComponent("cmd.js"), withDestinationURL: outside)
            var rejectedSymlinkBundle = false
            do {
                _ = try ExtensionCatalog.install(from: source, in: installDir)
            } catch {
                rejectedSymlinkBundle = true
            }
            check("ExtensionCatalog.install rejects symlinked bundle escaping source", rejectedSymlinkBundle)

            let extRoot = root.appendingPathComponent("installed-ext", isDirectory: true)
            let assets = extRoot.appendingPathComponent("assets", isDirectory: true)
            try fm.createDirectory(at: assets, withIntermediateDirectories: true)
            let iconManifest =
                #"{"name":"good","title":"Good","icon":"icon.png","commands":[{"name":"cmd","title":"Cmd","mode":"view"}]}"#
            try Data(iconManifest.utf8).write(to: extRoot.appendingPathComponent("package.json"))
            try fm.createSymbolicLink(
                at: assets.appendingPathComponent("icon.png"), withDestinationURL: outside)
            let loaded = try ExtensionManifest.load(directory: extRoot)
            let traversalManifest = ExtensionManifest(json: [
                "name": "good", "title": "Good", "icon": "../outside.js",
                "commands": [["name": "../outside", "title": "Bad", "mode": "view"]]
            ])
            check(
                "InstalledExtension rejects iconPath and bundleURL outside root",
                traversalManifest != nil
                    && traversalManifest.map {
                        InstalledExtension(manifest: $0, directory: extRoot).iconPath == nil
                            && InstalledExtension(manifest: $0, directory: extRoot)
                                .bundleURL(for: $0.commands[0]) == nil
                    } == true)
            check(
                "InstalledExtension rejects symlinked icon escaping root",
                InstalledExtension(manifest: loaded, directory: extRoot).iconPath == nil)
        } catch {
            check("ExtensionCatalog hardening fixture setup succeeds", false, "\(error)")
        }

        // ExtensionNodeShims: case-only APFS rename, copyFile same-identity guard, bounded counts.
        let shim = ExtensionNodeShims()
        func runShim(_ api: String, _ method: String, _ args: [Any]) -> [String: Any] {
            let data = (try? JSONSerialization.data(withJSONObject: args)) ?? Data("[]".utf8)
            let json = String(bytes: data, encoding: .utf8) ?? "[]"
            let raw = shim.perform(api: api, method: method, argsJSON: json)
            return (try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any]) ?? [:]
        }
        let lower = root.appendingPathComponent("sample.txt").path
        let upper = root.appendingPathComponent("SAMPLE.txt").path
        try? Data("keep-me".utf8).write(to: URL(fileURLWithPath: lower))
        let renameResp = runShim("fs", "rename", [lower, upper])
        check(
            "fs.rename case-only preserves file contents on APFS",
            renameResp["ok"] as? Bool == true
                && (try? String(contentsOfFile: upper, encoding: .utf8)) == "keep-me")
        let copySameResp = runShim("fs", "copyFile", [upper, upper])
        check(
            "fs.copyFile refuses copying onto same file identity with EINVAL",
            copySameResp["ok"] as? Bool == false && copySameResp["code"] as? String == "EINVAL"
                && (try? String(contentsOfFile: upper, encoding: .utf8)) == "keep-me")
        let fdResp = runShim("fs", "open", [upper, 0, 0o644])
        let fd = fdResp["value"] as? Int32 ?? -1
        let hugeRead = runShim("fs", "read", [fd, 128 * 1024 * 1024])
        if fd >= 0 { _ = runShim("fs", "close", [fd]) }
        let hugeRange = runShim("fs", "readRange", [upper, 0, 128 * 1024 * 1024])
        let hugeRand = runShim("crypto", "random", [128 * 1024 * 1024])
        check(
            "ExtensionNodeShims rejects oversized byte allocations with ERR_OUT_OF_RANGE",
            fd >= 0
                && hugeRead["code"] as? String == "ERR_OUT_OF_RANGE"
                && hugeRange["code"] as? String == "ERR_OUT_OF_RANGE"
                && hugeRand["code"] as? String == "ERR_OUT_OF_RANGE")
    }

    @MainActor
    static func menuBarRuntimeChecks() async {
        for (value, expected) in [("10m", 600.0), ("1h", 3600), ("1d", 86400), ("30s", 30), ("1s", 10)] {
            check("interval \(value)", ExtensionRefreshPolicy.parse(value, floor: 10) == expected)
        }
        for value in ["", "0m", "-1m", "NaNm", "Infinityh", "1e308d", "5x"] {
            check("reject interval \(value)", ExtensionRefreshPolicy.parse(value, floor: 10) == nil)
        }
        let (runtime, _, recorder) = makeRuntime()
        defer { runtime.shutdown() }
        try? await runtime.boot(config: .current(supportDirectory: FileManager.default.temporaryDirectory))
        var context = launchContext(mode: .menuBar)
        context.launchType = .background
        context.launchContext = ["source": .string("fixture")]
        let code = #"""
            const React = require("react");
            const { MenuBarExtra, environment } = require("@raycast/api");
            module.exports.default = function(props) {
              const [title, setTitle] = React.useState(props.launchType + "|" + environment.launchType);
              return React.createElement(MenuBarExtra, { title, tooltip: props.launchContext.source },
                React.createElement(MenuBarExtra.Item, { title: "Refresh", onAction: async (event) => {
                  await new Promise(resolve => setTimeout(resolve, 40));
                  setTitle(event.type);
                }, alternate: React.createElement(MenuBarExtra.Item, { title: "Alternate", onAction() {} }) }));
            };
            """#
        await runtime.start(
            session: "bar", code: code, file: URL(fileURLWithPath: "/tmp/menu.js"),
            mode: .menuBar, context: context)
        await settle()
        let root = recorder.trees.last?.activeRoot
        check("menu-bar renders in JavaScriptCore", root?.type == "MenuBarExtra", recorder.failures.joined())
        check(
            "background launch reaches props and environment",
            root?.string("title") == "background|background")
        check("launch context reaches props", root?.string("tooltip") == "fixture")
        check(
            "alternate survives serialization",
            root?.children.first?.node("alternate")?.handler("onAction") != nil)
        if let handler = root?.children.first?.handler("onAction") {
            await runtime.dispatch(
                session: "bar", handler: handler, payload: #"[{"type":"right-click"}]"#,
                completesSession: true)
            check("menu action does not finish before its promise", !recorder.finished)
            await settle()
            check("menu action finishes after its promise", recorder.finished)
            check(
                "menu action forwards event",
                recorder.trees.last?.activeRoot?.string("title") == "right-click")
        }
        await runtime.stop(session: "bar")
    }

    static func manifestChecks() {
        let json: [String: Any] = [
            "name": "demo", "title": "Demo", "description": "d", "author": "a",
            "icon": "icon.png", "platforms": ["macOS", "Windows"],
            "preferences": [
                ["name": "token", "type": "password", "required": true],
                // A platform-keyed default must resolve to the macOS value.
                [
                    "name": "socket", "type": "textfield",
                    "default": ["macOS": "/var/run/x.sock", "Windows": "\\\\pipe"]
                ],
                ["name": "flag", "type": "checkbox", "title": "Flag"],
                [
                    "name": "mode", "type": "dropdown", "default": "b",
                    "data": [["title": "A", "value": "a"], ["title": "B", "value": "b"]]
                ],
                [
                    "name": "editor", "type": "appPicker",
                    "default": "/System/Applications/Utilities/Terminal.app"
                ],
                ["name": "browser", "type": "appPicker"]
            ],
            "commands": [
                ["name": "search", "title": "Search", "mode": "view", "keywords": ["find"]],
                ["name": "toggle", "title": "Toggle", "mode": "no-view"],
                ["name": "bar", "title": "Bar", "mode": "menu-bar"],
                [
                    "name": "args", "title": "Args", "mode": "view",
                    "arguments": [["name": "q", "required": true, "placeholder": "Query"]]
                ]
            ]
        ]
        guard let manifest = ExtensionManifest(json: json) else {
            check("manifest parses", false)
            return
        }
        check("manifest parses", true)
        check("title", manifest.title == "Demo")
        check("supports macOS", manifest.supportsMacOS)
        check("commands", manifest.commands.count == 4, "\(manifest.commands.count)")
        check("view mode", manifest.commands[0].mode == .view)
        check("no-view mode", manifest.commands[1].mode == .noView)
        check("menu-bar mode", manifest.commands[2].mode == .menuBar)
        // Extensions branch on `environment.appearance`, so the host must not report a fixed one.
        check(
            "a dark host reports dark",
            launchContext(isDarkAppearance: true).jsonString().contains("\"appearance\":\"dark\""))
        check(
            "a light host reports light",
            launchContext(isDarkAppearance: false).jsonString().contains("\"appearance\":\"light\""))
        check("keywords", manifest.commands[0].keywords == ["find"])
        check("arguments", manifest.commands[3].arguments.first?.name == "q")
        check("argument required", manifest.commands[3].arguments.first?.required == true)
        // A blank optional argument arrives as "": `Number(args.x)` is NaN for undefined.
        check(
            "unfilled arguments are completed to empty strings",
            manifest.commands[3].completeArguments([:]) == ["q": ""],
            String(describing: manifest.commands[3].completeArguments([:])))
        check(
            "provided arguments survive completion",
            manifest.commands[3].completeArguments(["q": "hi"]) == ["q": "hi"])

        let prefs = Dictionary(uniqueKeysWithValues: manifest.preferences.map { ($0.name, $0) })
        check("password kind", prefs["token"]?.kind == .password)
        check("required flagged", prefs["token"]?.required == true)
        check(
            "platform-keyed default resolves to macOS",
            prefs["socket"]?.defaultValue == .string("/var/run/x.sock"),
            String(describing: prefs["socket"]?.defaultValue))
        check(
            "checkbox with no default is false",
            prefs["flag"]?.effectiveDefault == .bool(false),
            String(describing: prefs["flag"]?.effectiveDefault))
        check("dropdown options", prefs["mode"]?.options.count == 2)
        check("dropdown default", prefs["mode"]?.effectiveDefault == .string("b"))

        // Raycast dereferences `preference.name` unconditionally, so a bare path crashes the command.
        let picked = prefs["editor"]?.runtimeValue(nil)?.jsonValue as? [String: Any]
        check(
            "an app picker resolves to an Application", picked?["name"] as? String == "Terminal",
            String(describing: picked))
        check(
            "an app picker carries its bundle id",
            picked?["bundleId"] as? String == "com.apple.Terminal", String(describing: picked))
        check("an unset app picker is absent", prefs["browser"]?.runtimeValue(nil) == nil)

        check("rejects a manifest with no commands", ExtensionManifest(json: ["name": "x"]) == nil)
        check(
            "rejects a Windows-only manifest",
            ExtensionManifest(
                json: [
                    "name": "w", "platforms": ["Windows"],
                    "commands": [["name": "c", "title": "C"]]
                ])?.supportsMacOS == false)
        let commands = [["name": "c", "title": "C"]]
        check(
            "the store lists an organisation's extension under its owner",
            ExtensionManifest(json: ["name": "o", "author": "me", "owner": "org", "commands": commands])?
                .storeHandle == "org")
        check(
            "and anyone else's under its author",
            ExtensionManifest(json: ["name": "a", "author": "me", "commands": commands])?.storeHandle
                == "me")

        // Launcher round-trip: an entry id must decode back to the same command.
        let reference = ExtensionCommandRef(extensionName: "@scope/demo", commandName: "search")
        let decoded = ExtensionCommandRef(entryID: reference.entryID)
        check(
            "command ref round-trips", decoded == reference,
            "\(reference.entryID) → \(String(describing: decoded))")
        check(
            "non-extension entry id is rejected",
            ExtensionCommandRef(entryID: "/Applications/Mail.app") == nil)
    }

    static func renderNodeChecks() {
        let json = """
            {"children":[{"id":1,"type":"__screen","props":{"active":true},"children":[
              {"id":2,"type":"List","props":{"isLoading":false,"filtering":true,
                 "actions":{"id":9,"type":"ActionPanel","props":{},"children":[]}},
               "children":[
                {"id":3,"type":"List.Item","props":{
                    "title":"Row","subtitle":"sub","keywords":["kw"],
                    "icon":{"source":"circle-16","tintColor":"raycast-green"},
                    "accessories":[{"text":"3"},{"tag":{"value":"live","color":"#ff0000"}}],
                    "due":{"$date":"2026-01-02T03:04:05.678Z"},
                    "actions":{"id":4,"type":"ActionPanel","props":{},"children":[
                       {"id":5,"type":"Action","props":{"title":"Go","onAction":{"$fn":"5:onAction"},
                          "shortcut":{"modifiers":["cmd","shift"],"key":"g"}},"children":[]},
                       {"id":6,"type":"ActionPanel.Section","props":{"title":"More"},"children":[
                          {"id":7,"type":"Action","props":{"title":"Nested","style":"destructive"},"children":[]}]}]}},
                 "children":[]}]}]}]}
            """
        guard let tree = RenderTree(json: json) else {
            check("render tree decodes", false)
            return
        }
        check("render tree decodes", true)
        check("one screen", tree.screens.count == 1)
        check("active screen resolves", tree.active?.bool("active") == true)
        check("active root is the List", tree.activeRoot?.type == "List")

        guard let list = tree.activeRoot, let item = list.children.first else {
            check("list has an item", false)
            return
        }
        check("list has an item", true)
        check("string prop", item.string("title") == "Row")
        check("bool prop", list.bool("filtering") == true)
        check("array prop", item.array("keywords").compactMap(\.stringValue) == ["kw"])
        check("nested object prop", item.object("icon")?["source"]?.stringValue == "circle-16")
        check("accessories decode", item.array("accessories").count == 2)
        // 2026-01-02T03:04:05.678Z
        let expectedDue = DateComponents(
            calendar: Calendar(identifier: .gregorian), timeZone: TimeZone(identifier: "UTC"),
            year: 2026, month: 1, day: 2, hour: 3, minute: 4, second: 5
        ).date!
        check(
            "date prop revives",
            item.date("due").map { abs($0.timeIntervalSince(expectedDue) - 0.678) < 0.01 } == true,
            String(describing: item.date("due")))
        check("slot prop becomes a node", item.node("actions")?.type == "ActionPanel")
        check("screen-level actions slot", list.node("actions")?.id == 9)

        // A number that happens to be whole must not read back as "3.0".
        check(
            "whole numbers stringify without a decimal",
            RenderValue.number(3).stringValue == "3", RenderValue.number(3).stringValue ?? "nil")
        check("bools aren't numbers", RenderValue.bool(true).boolValue == true)
        check(
            "a plain object prop isn't mistaken for a node",
            RenderValue(json: ["type": "day", "min": 1] as [String: Any]).nodeValue == nil)

        let actions = ExtensionScreen.actions(in: item.node("actions"))
        check("actions flatten across sections", actions.count == 2, "\(actions.count)")
        check("first action title", actions.first?.title == "Go")
        check("handler id survives", actions.first?.handler == "5:onAction")
        check(
            "shortcut renders as keycaps", actions.first?.shortcutCaps == ["⌘", "⇧", "G"],
            String(describing: actions.first?.shortcutCaps))
        check("loose action starts no section", actions.first?.startsSection == false)
        check("a section after loose actions starts one", actions.last?.startsSection == true)
        check("destructive style", actions.last?.isDestructive == true)
        sectionBoundaryChecks()
        submenuPrimaryActionChecks()
    }

    /// Boundaries follow section nodes: Raycast authors mostly leave sections untitled.
    static func sectionBoundaryChecks() {
        func action(_ id: Int) -> String {
            #"{"id":\#(id),"type":"Action","props":{"title":"A\#(id)"},"children":[]}"#
        }
        let json = """
            {"id":1,"type":"ActionPanel","props":{},"children":[
              {"id":2,"type":"ActionPanel.Section","props":{},"children":[
                \(action(3)),
                {"id":4,"type":"ActionPanel.Submenu","props":{"title":"Share"},"children":[\(action(5))]},
                \(action(6))]},
              {"id":7,"type":"ActionPanel.Section","props":{},"children":[]},
              {"id":8,"type":"ActionPanel.Section","props":{},"children":[\(action(9))]},
              {"id":10,"type":"ActionPanel.Section","props":{"title":"Same"},"children":[\(action(11))]},
              {"id":12,"type":"ActionPanel.Section","props":{"title":"Same"},"children":[\(action(13))]},
              \(action(14))]}
            """
        guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
            let panel = RenderNode(json: object)
        else {
            check("section fixture decodes", false)
            return
        }
        let starts = ExtensionScreen.actions(in: panel).map(\.startsSection)
        check(
            "separators follow section nodes, not titles",
            starts == [false, false, false, true, true, true, true], "\(starts)")
    }

    /// A submenu reached first must not become ⏎'s target as though it were its own child. #783.
    static func submenuPrimaryActionChecks() {
        func action(_ id: Int) -> String {
            #"{"id":\#(id),"type":"Action","props":{"title":"A\#(id)"},"children":[]}"#
        }
        let json = """
            {"id":1,"type":"ActionPanel","props":{},"children":[
              {"id":2,"type":"ActionPanel.Submenu","props":{"title":"Open…"},"children":[
                \(action(3)),
                \(action(4))]},
              {"id":5,"type":"ActionPanel.Section","props":{"title":"Other"},"children":[\(action(6))]}]}
            """
        guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
            let panel = RenderNode(json: object)
        else {
            check("submenu fixture decodes", false)
            return
        }
        let actions = ExtensionScreen.actions(in: panel)
        check(
            "an action reached through a submenu carries its title",
            actions.first?.enclosingSubmenuTitle == "Open…",
            String(describing: actions.first?.enclosingSubmenuTitle))
        check(
            "the submenu's own leaves still flatten into the palette",
            actions.map(\.title) == ["A3", "A4", "A6"], "\(actions.map(\.title))")
        check(
            "an action outside any submenu carries no submenu title",
            actions.last?.enclosingSubmenuTitle == nil,
            String(describing: actions.last?.enclosingSubmenuTitle))

        // A loose action reached without ever entering a submenu is unaffected: primary fires it.
        let looseFirstJSON = """
            {"id":1,"type":"ActionPanel","props":{},"children":[
              \(action(2)),
              {"id":3,"type":"ActionPanel.Submenu","props":{"title":"Share"},"children":[\(action(4))]}]}
            """
        guard
            let looseObject = try? JSONSerialization.jsonObject(with: Data(looseFirstJSON.utf8))
                as? [String: Any],
            let loosePanel = RenderNode(json: looseObject)
        else {
            check("loose-first fixture decodes", false)
            return
        }
        let looseActions = ExtensionScreen.actions(in: loosePanel)
        check(
            "a loose action ahead of any submenu keeps the primary a direct action",
            looseActions.first?.enclosingSubmenuTitle == nil,
            String(describing: looseActions.first?.enclosingSubmenuTitle))

        // Mirrors ExtensionCommandScreen.primaryActionTitle/activate(at:), unreachable from here.
        func primaryActionOutcome(_ actions: [ExtensionAction]) -> (title: String, opensPanel: Bool) {
            guard let primary = actions.first else { return ("Run", false) }
            return (
                primary.enclosingSubmenuTitle ?? primary.title,
                primary.enclosingSubmenuTitle != nil
            )
        }

        let submenuOutcome = primaryActionOutcome(actions)
        check(
            "a submenu-backed primary's title is the submenu's, not the leaf's",
            submenuOutcome.title == "Open…", submenuOutcome.title)
        check(
            "⏎ on a submenu-backed primary opens the actions panel instead of dispatching",
            submenuOutcome.opensPanel, "\(submenuOutcome)")

        let looseOutcome = primaryActionOutcome(looseActions)
        check(
            "a loose primary's title is its own leaf's",
            looseOutcome.title == "A2", looseOutcome.title)
        check(
            "⏎ on a loose primary dispatches directly, since it never opens the panel",
            !looseOutcome.opensPanel, "\(looseOutcome)")
    }

    static func screenChecks() {
        func tree(_ children: String) -> RenderTree {
            RenderTree(
                json: """
                    {"children":[{"id":1,"type":"__screen","props":{"active":true},"children":[\(children)]}]}
                    """)!
        }

        let listJSON = """
            {"id":2,"type":"List","props":{"filtering":true,"selectedItemId":"banana","searchBarPlaceholder":"Find…",
              "onSelectionChange":{"$fn":"2:onSelectionChange"}},"children":[
              {"id":3,"type":"List.Section","props":{"title":"Alpha","subtitle":"two"},"children":[
                {"id":4,"type":"List.Item","props":{"id":"apple","title":"Apple"},"children":[]},
                {"id":5,"type":"List.Item","props":{"id":"banana","title":"Banana"},"children":[]}]},
              {"id":6,"type":"List.Item","props":{"id":"cherry","title":"Cherry","keywords":["red"]},"children":[]}]}
            """
        let list = ExtensionScreen(tree: tree(listJSON), query: "")
        check("kind is list", list.kind == .list)
        check("placeholder", list.searchPlaceholder == "Find…")
        check("filters locally", list.filtersLocally)
        check("selected item id", list.selectedItemID == "banana")
        check("selected item index", list.selectedItemIndex == 1)
        check(
            "items flattened in order",
            list.items.map { $0.node.string("title") } == ["Apple", "Banana", "Cherry"])
        check("rows interleave the section header", list.rows.count == 4, "\(list.rows.count)")
        check(
            "selection callback resolves the item id",
            list.selectionChange(at: 1)
                == .init(handler: "2:onSelectionChange", itemID: "banana"))
        if case .header(let title, let subtitle, _) = list.rows.first {
            check("header title", title == "Alpha")
            check("header subtitle", subtitle == "two")
        } else {
            check("first row is a header", false)
        }

        // Filtering keeps row order and drops now-empty sections along with their header.
        let filtered = ExtensionScreen(tree: tree(listJSON), query: "an")
        check(
            "filter matches title and keyword",
            filtered.items.map { $0.node.string("title") } == ["Banana"],
            String(describing: filtered.items.map { $0.node.string("title") }))
        check("empty section drops its header", filtered.rows.count == 2, "\(filtered.rows.count)")
        check(
            "filtered selection resolves after filtering",
            filtered.selectionChange(at: 0)
                == .init(handler: "2:onSelectionChange", itemID: "banana"))
        check("filtered selected item index", filtered.selectedItemIndex == 0)
        check(
            "an empty selection reports null",
            filtered.selectionChange(at: 1)
                == .init(handler: "2:onSelectionChange", itemID: nil))
        let byKeyword = ExtensionScreen(tree: tree(listJSON), query: "red")
        check("keyword match", byKeyword.items.map { $0.node.string("title") } == ["Cherry"])

        // A command that owns the search text must not be filtered behind its back.
        let controlled = ExtensionScreen(
            tree: tree(
                """
                {"id":2,"type":"List","props":{"onSearchTextChange":{"$fn":"2:onSearchTextChange"}},"children":[
                  {"id":3,"type":"List.Item","props":{"title":"Apple"},"children":[]}]}
                """), query: "zzz")
        check("onSearchTextChange disables local filtering", controlled.filtersLocally == false)
        check("controlled rows survive a non-matching query", controlled.items.count == 1)
        check("search handler exposed", controlled.searchTextHandler == "2:onSearchTextChange")

        let keepOrder = ExtensionScreen(
            tree: tree(
                """
                {"id":2,"type":"List","props":{"filtering":{"keepSectionOrder":true},
                  "onSearchTextChange":{"$fn":"2:onSearchTextChange"}},"children":[
                  {"id":3,"type":"List.Item","props":{"title":"Apple"},"children":[]},
                  {"id":4,"type":"List.Item","props":{"title":"Banana"},"children":[]}]}
                """), query: "ban")
        check("an object `filtering` still filters", keepOrder.filtersLocally)
        check(
            "and keeps only the match",
            keepOrder.items.map { $0.node.string("title") } == ["Banana"],
            keepOrder.items.map { $0.node.string("title") ?? "" }.joined(separator: ","))

        let grid = ExtensionScreen(
            tree: tree(
                """
                {"id":2,"type":"Grid","props":{"columns":4},"children":[
                  {"id":3,"type":"Grid.Item","props":{"title":"One"},"children":[]}]}
                """), query: "")
        check(
            "kind is grid with columns", grid.kind == .grid(ExtensionGridLayout(columns: 4)),
            String(describing: grid.kind))

        let shaped = ExtensionScreen(
            tree: tree(
                """
                {"id":2,"type":"Grid","props":{"columns":3,"aspectRatio":"16/9","fit":"fill",
                  "inset":"lg"},"children":[
                  {"id":3,"type":"Grid.Item","props":{"title":"One"},"children":[]}]}
                """), query: "")
        check(
            "grid layout props parsed",
            shaped.kind
                == .grid(
                    ExtensionGridLayout(
                        columns: 3, aspectRatio: 16.0 / 9, fills: true, inset: .large)),
            String(describing: shaped.kind))

        let legacy = ExtensionScreen(
            tree: tree(#"{"id":2,"type":"Grid","props":{"itemSize":"small"},"children":[]}"#),
            query: "")
        check("itemSize still sets columns", legacy.kind == .grid(ExtensionGridLayout(columns: 8)))

        let layout = ExtensionGridLayout(columns: 5)
        check(
            "tile width divides the space",
            layout.tileWidth(inWidth: 100, spacing: 5) == 16,
            String(layout.tileWidth(inWidth: 100, spacing: 5)))
        check("columns clamp to Raycast's range", ExtensionGridLayout(columns: 99).columns == 8)
        check("a bad aspect ratio falls back to square", ExtensionGridLayout(aspectRatio: 0).aspectRatio == 1)
        check("large inset insets a quarter of the tile", ExtensionGridLayout.Inset.large.fraction == 0.24)

        let form = ExtensionScreen(
            tree: tree(
                """
                {"id":2,"type":"Form","props":{},"children":[
                  {"id":3,"type":"Form.TextField","props":{"id":"name","value":"Ada"},"children":[]},
                  {"id":4,"type":"Form.Separator","props":{},"children":[]}]}
                """), query: "")
        check("kind is form", form.kind == .form)
        check("fields collected", form.fields.count == 2)
        check("only focusable fields are rows", form.items.count == 1)
        check("the row is the field, not the separator", form.items.first?.node.id == 3)
        check("a separator has no focus index", form.focusItem(for: form.fields[1]) == nil)
        check(
            "a text area keeps the vertical keys",
            ExtensionFormField(type: "Form.TextArea").ownsVerticalKeys)
        let detail = ExtensionScreen(
            tree: tree(
                """
                {"id":2,"type":"Detail","props":{"markdown":"# Hi","actions":
                  {"id":7,"type":"ActionPanel","props":{},"children":[
                    {"id":8,"type":"Action","props":{"title":"Open",
                      "onAction":{"$fn":"8:onAction"}},"children":[]}]}},"children":[]}
                """),
            query: "")
        check("kind is detail", detail.kind == .detail)
        check("rowless detail has no rows", detail.rows.isEmpty)
        check(
            "rowless detail falls back to screen actions",
            detail.actionPanel(forItemAt: 0)?.id == 7)
        let detailActions = ExtensionScreen.actions(in: detail.actionPanel(forItemAt: 0))
        check("rowless detail keeps action title", detailActions.first?.title == "Open")
        check("rowless detail keeps action handler", detailActions.first?.handler == "8:onAction")

        let unsupported = ExtensionScreen(
            tree: tree(#"{"id":2,"type":"MenuBarExtra","props":{},"children":[]}"#), query: "")
        check(
            "unknown root reported", unsupported.kind == .unsupported("MenuBarExtra"),
            String(describing: unsupported.kind))

        // An item's own panel wins; the screen's is the fallback.
        let panels = ExtensionScreen(
            tree: tree(
                """
                {"id":2,"type":"List","props":{"actions":{"id":8,"type":"ActionPanel","props":{},"children":[]}},"children":[
                  {"id":3,"type":"List.Item","props":{"title":"A","actions":{"id":9,"type":"ActionPanel","props":{},\
                "children":[]}},"children":[]},
                  {"id":4,"type":"List.Item","props":{"title":"B"},"children":[]}]}
                """), query: "")
        check("item panel wins", panels.actionPanel(forItemAt: 0)?.id == 9)
        check("screen panel is the fallback", panels.actionPanel(forItemAt: 1)?.id == 8)
        check("out-of-range selection falls back", panels.actionPanel(forItemAt: 99)?.id == 8)
    }

    /// An `Action`'s icon is a full `ImageLike`, so the ⌘K panel has to keep its tint.
    @MainActor
    static func actionIconChecks() {
        func icon(
            _ json: String, isDestructive: Bool = false, assets: String? = nil
        ) -> ExtensionImage.Resolved {
            let wrapped = Data(#"{"icon": \#(json)}"#.utf8)
            let props = (try? JSONSerialization.jsonObject(with: wrapped)) as? [String: Any]
            return ExtensionImage.actionIcon(
                props?["icon"].map(RenderValue.init(json:)), assetsPath: assets, isDark: true,
                isDestructive: isDestructive)
        }

        let tinted = icon(#"{"source":"circle-16","tintColor":"raycast-green"}"#)
        check("a tinted symbol keeps its source", tinted.source == .symbol("circle"))
        check("a tinted symbol keeps its tint", tinted.tint == .green)

        // Doubled delimiters: the hex tint contains `"#`, which closes a single-# raw string.
        check(
            "raw hex tints too",
            icon(##"{"source":"circle-16","tintColor":"#FF3B30"}"##).tint
                == Color(red: 1, green: 0x3B / 255, blue: 0x30 / 255))
        check(
            "a themed tint picks the dark side",
            icon(#"{"source":"circle-16","tintColor":{"light":"raycast-red","dark":"raycast-blue"}}"#)
                .tint == .blue)
        // A colour picker states its swatch in Oklch, which read as no tint at all before.
        check(
            "an oklch tint too",
            icon(#"{"source":"circle-16","tintColor":"oklch(62.8% 0.2577 29.23)"}"#).tint != nil)

        let bare = icon(#""checkmark-circle-16""#)
        check("a bare icon still resolves", bare.source == .symbol("checkmark.circle"))
        check("and carries no tint", bare.tint == nil)

        let asset = icon(#""logo.png""#, assets: "/tmp/demo/assets")
        check(
            "an asset name resolves against assets/", asset.source == .file("/tmp/demo/assets/logo.png"),
            String(describing: asset.source))

        check("no icon falls back to a glyph", icon("null").source == .symbol("bolt"))
        let destructive = icon("null", isDestructive: true)
        check("a destructive fallback is a trash glyph", destructive.source == .symbol("trash"))
        check("and takes red", destructive.tint == .red)
        check(
            "a destructive action's own tint wins",
            icon(#"{"source":"circle-16","tintColor":"raycast-yellow"}"#, isDestructive: true).tint
                == .yellow)
        // A tint masks artwork rather than colouring it, so a destructive PNG must stay untinted.
        let destructiveArtwork = icon(#""danger.png""#, isDestructive: true, assets: "/tmp/a")
        check(
            "a destructive artwork icon keeps its own colours",
            destructiveArtwork.source == .file("/tmp/a/danger.png") && destructiveArtwork.tint == nil,
            String(describing: destructiveArtwork))
    }

    static func deepLinkChecks() {
        let canonical = ExtensionDeepLink.parse(
            url: URL(string: "raycast://extensions/linear/linear/create-issue")!)
        check(
            "deeplink parses owner, extension and command",
            canonical?.ownerOrAuthor == "linear" && canonical?.extensionName == "linear"
                && canonical?.commandName == "create-issue",
            String(describing: canonical))
        check(
            "deeplink prefers the scoped manifest name",
            canonical?.extensionCandidates == ["linear/linear", "linear"],
            String(describing: canonical?.extensionCandidates))

        let tiny = ExtensionDeepLink.parse(
            url: URL(string: "szcast://extensions/linear/linear/create-issue")!)
        check("deeplink mirrors raycast:// as szcast://", tiny == canonical)
        let copied = ExtensionDeepLink.url(
            extensionName: "linear/linear", commandName: "create-issue", arguments: [:], scheme: "szcast")
        check(
            "a copied scoped deeplink parses back to its command",
            copied.flatMap(ExtensionDeepLink.parse) == canonical, String(describing: copied))
        let copiedBare = ExtensionDeepLink.url(
            extensionName: "demo", commandName: "search", arguments: [:], scheme: "szcast-dev")
        check(
            "a copied bare deeplink parses back to its command",
            copiedBare.flatMap(ExtensionDeepLink.parse)?.extensionCandidates == ["demo"],
            String(describing: copiedBare))
        let typed = ["query": "a & b = c + d", "tag": "café ✓"]
        let copiedTyped = ExtensionDeepLink.url(
            extensionName: "demo", commandName: "search", arguments: typed, scheme: "szcast")
        check(
            "a copied deeplink carries the arguments typed into the row",
            copiedTyped.flatMap(ExtensionDeepLink.parse)?.arguments == typed, String(describing: copiedTyped))

        let bare = ExtensionDeepLink.parse(url: URL(string: "raycast://extensions/demo/search")!)
        check(
            "deeplink without an owner parses",
            bare?.ownerOrAuthor == nil && bare?.extensionName == "demo"
                && bare?.commandName == "search")

        let installURL = URL(string: "raycast://extensions/linear/linear?source=webstore")!
        let install = ExtensionDeepLink.Route.storeInstall(.init(handle: "linear", name: "linear"))
        check(
            "store Install routes by owner and extension",
            ExtensionDeepLink.route(url: installURL) == install)
        check("store Install is never parsed as a command", ExtensionDeepLink.parse(url: installURL) == nil)
        check(
            "store Install accepts the szcast scheme",
            ExtensionDeepLink.route(
                url: URL(string: "szcast://extensions/linear/linear?source=webstore")!) == install)
        check(
            "store Install accepts the path-based scheme",
            ExtensionDeepLink.route(
                url: URL(string: "com.raycast:/extensions/linear/linear?source=webstore")!) == install)
        check(
            "store Install keeps the publisher separate from the slug",
            ExtensionDeepLink.route(
                url: URL(string: "raycast://extensions/acme/demo?source=webstore")!)
                == .storeInstall(.init(handle: "acme", name: "demo")))
        check(
            "store Install decodes path and query values",
            ExtensionDeepLink.route(
                url: URL(string: "raycast://extensions/ac%6De/de%6Do?source=web%73tore")!)
                == .storeInstall(.init(handle: "acme", name: "demo")))
        check(
            "store Install tolerates other query parameters and a trailing slash",
            ExtensionDeepLink.route(
                url: URL(string: "raycast://extensions/linear/linear/?source=webstore&ref=popular")!)
                == install)
        check(
            "command route preserves short links",
            ExtensionDeepLink.route(url: URL(string: "raycast://extensions/demo/search")!)
                == bare.map(ExtensionDeepLink.Route.command))
        check(
            "a different source preserves short command links",
            ExtensionDeepLink.parse(url: URL(string: "raycast://extensions/demo/search?source=shortcut")!)
                == bare)
        check(
            "webstore source preserves a fully qualified command link",
            ExtensionDeepLink.parse(
                url: URL(string: "raycast://extensions/linear/linear/create-issue?source=webstore")!)
                == canonical)
        check(
            "store route rejects an incomplete Install link",
            ExtensionDeepLink.route(url: URL(string: "raycast://extensions/linear?source=webstore")!) == nil)
        check(
            "store route rejects other schemes",
            ExtensionDeepLink.route(
                url: URL(string: "https://extensions/linear/linear?source=webstore")!) == nil)

        let args = ExtensionDeepLink.parse(
            url: URL(
                string:
                    "raycast://extensions/linear/linear/create-issue?arguments=%7B%22title%22%3A%22Triage%22%7D"
            )!)
        check(
            "deeplink decodes arguments JSON",
            args?.arguments == ["title": "Triage"], String(describing: args?.arguments))

        let coerced = ExtensionDeepLink.parseArguments(#"{"q":"","n":3,"flag":true}"#)
        check(
            "deeplink coerces non-string arguments",
            coerced == ["q": "", "n": "3", "flag": "true"], String(describing: coerced))
        check(
            "deeplink treats malformed arguments as none",
            ExtensionDeepLink.parseArguments("not-json") == [:])

        let full = ExtensionDeepLink.parse(
            url: URL(
                string: "raycast://extensions/demo/search?fallbackText=hello&launchType=background"
            )!)
        check(
            "deeplink reads fallback text",
            full?.fallbackText == "hello")
        // Nobody can open a URL scheme on us and get a windowless run out of it, whoever they are.
        check(
            "a raycast:// link cannot force a background launch",
            full?.launchType == .userInitiated, String(describing: full?.launchType))
        let ours = ExtensionDeepLink.parse(
            url: URL(
                string: "szcast://extensions/demo/search?fallbackText=hello&launchType=background"
            )!)
        check(
            "our own scheme cannot either",
            ours?.launchType == .userInitiated, String(describing: ours?.launchType))

        let expectedContext: [String: RenderValue] = [
            "id": .string("note-1"), "pinned": .bool(true), "tags": .array([.string("a")])
        ]
        let encodedContext =
            #"{"id":"note-1","pinned":true,"tags":["a"]}"#
            .addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        for name in ["context", "launchContext"] {
            let withContext = ExtensionDeepLink.parse(
                url: URL(string: "raycast://extensions/demo/search?\(name)=\(encodedContext)")!)
            check(
                "deeplink decodes \(name) JSON",
                withContext?.launchContext == expectedContext,
                String(describing: withContext?.launchContext))
        }
        check(
            "deeplink treats a context that isn't an object as none",
            ExtensionDeepLink.parseContext("[1]").isEmpty && ExtensionDeepLink.parseContext("nope").isEmpty)

        let legacy = ExtensionDeepLink.parse(
            url: URL(string: "com.raycast:/extensions/demo/search")!)
        check(
            "deeplink reads the com.raycast path form",
            legacy?.extensionName == "demo" && legacy?.commandName == "search")

        check(
            "deeplink rejects a non-extensions link",
            ExtensionDeepLink.parse(url: URL(string: "raycast://confetti")!) == nil)
        check(
            "deeplink rejects other schemes",
            ExtensionDeepLink.parse(url: URL(string: "https://example.com/x")!) == nil)

        check(
            "deeplink matches a scoped install by slug",
            bare?.matches(manifestName: "owner/demo") == true)
        check(
            "deeplink matches a short install from a scoped link",
            canonical?.matches(manifestName: "linear") == true)
        check(
            "deeplink rejects another extension",
            canonical?.matches(manifestName: "other/other") == false)
    }

    static func navigationSearchChecks() {
        let parent = ExtensionSearchState.Screen(query: "github", selection: 2)
        var search = ExtensionSearchState()
        check(
            "push starts with empty search and first row", search.navigate(to: 2, current: parent) == .init())
        check("same-depth render leaves search unchanged", search.navigate(to: 2, current: .init()) == nil)
        check("pop restores parent query and row", search.navigate(to: 1, current: .init()) == parent)
        search.queryChanged(to: parent.query)
        check(
            "query landing preserves restored row", search.landingSelection(for: "github", rowCount: 4) == 2)
        check(
            "repeated landing preserves restored row",
            search.landingSelection(for: "github", rowCount: 4) == 2)
        check("fewer rows clamp restored selection", search.landingSelection(for: "github", rowCount: 1) == 0)
        check("empty parent has a valid landing", search.landingSelection(for: "github", rowCount: 0) == 0)
        search.queryChanged(to: "git")
        check("edited query lands on first row", search.landingSelection(for: "git", rowCount: 4) == 0)
        search.queryChanged(to: "github")
        check(
            "retyping old query never revives old selection",
            search.landingSelection(for: "github", rowCount: 4) == 0)

        let child = ExtensionSearchState.Screen(query: "username", selection: 1)
        _ = search.navigate(to: 2, current: parent)
        _ = search.navigate(to: 3, current: child)
        check("nested pop restores immediate parent", search.navigate(to: 2, current: .init()) == child)
        check("nested pop restores root", search.navigate(to: 1, current: child) == parent)
        _ = search.navigate(to: 3, current: parent)
        check(
            "coalesced push gives skipped screen empty search",
            search.navigate(to: 2, current: .init()) == .init())
        check("coalesced push preserves root", search.navigate(to: 1, current: .init()) == parent)
        _ = search.navigate(to: 2, current: parent)
        _ = search.navigate(to: 3, current: child)
        check("multi-level pop restores root", search.navigate(to: 1, current: .init()) == parent)

        let empty = ExtensionSearchState.Screen(selection: 3)
        _ = search.navigate(to: 2, current: empty)
        check("equal empty queries still restore row", search.navigate(to: 1, current: .init()) == empty)
        check("invalid depth does not change search", search.navigate(to: 0, current: parent) == nil)
        search = ExtensionSearchState()
        check("new session forgets restored selection", search.landingSelection(for: "", rowCount: 4) == 0)
        check("new session has no previous parents", search.navigate(to: 1, current: child) == nil)
    }

    @MainActor
    static func navigationSearchRuntimeChecks() async {
        let (runtime, host, recorder) = makeRuntime()
        defer { runtime.shutdown() }
        do {
            try await runtime.boot(config: .current(supportDirectory: URL(fileURLWithPath: "/tmp")))
        } catch {
            check("navigation runtime boots", false, "\(error)")
            return
        }
        let command = """
            const { createElement: h } = require("react");
            const { List, ActionPanel, Action, useNavigation } = require("@raycast/api");
            function Details() {
              return h(List, null,
                h(List.Item, { title: "Username" }), h(List.Item, { title: "Password" }));
            }
            exports.default = function Command() {
              const { push } = useNavigation();
              return h(List, null, h(List.Item, { title: "GitHub account", actions:
                h(ActionPanel, null, h(Action, { title: "Show Details", onAction: () => push(h(Details)) })) }));
            };
            """
        await runtime.start(
            session: "navigation", code: command, file: URL(fileURLWithPath: "/tmp/navigation.js"),
            mode: .view, context: launchContext())
        await settle()
        guard let parent = recorder.trees.last,
            let item = ExtensionScreen(tree: parent, query: "github").items.first,
            let handler = ExtensionScreen.actions(in: item.node.node("actions")).first?.handler
        else {
            check("navigation fixture renders searchable parent", false)
            return
        }
        let original = ExtensionSearchState.Screen(query: "github", selection: 0)
        var search = ExtensionSearchState()
        await runtime.dispatch(session: "navigation", handler: handler, payload: "[]")
        await settle()
        guard let details = recorder.trees.last,
            let pushed = search.navigate(to: details.depth, current: original)
        else {
            check("navigation fixture pushes a list", false)
            return
        }
        check(
            "old query reproduces hidden details",
            ExtensionScreen(tree: details, query: original.query).items.isEmpty)
        check(
            "push exposes all detail rows",
            ExtensionScreen(tree: details, query: pushed.query).items.count == 2)
        check("runtime pops detail list", await runtime.popNavigation(session: "navigation"))
        await settle()
        let restored = recorder.trees.last.flatMap {
            search.navigate(to: $0.depth, current: pushed)
        }
        check("runtime pop restores original search", restored == original)
        check(
            "navigation reports no runtime failures", recorder.failures.isEmpty,
            recorder.failures.joined(separator: "\n"))
        check("navigation needs no external calls", host.calls.isEmpty)
        await runtime.stop(session: "navigation")
    }

    // MARK: - End-to-end through JavaScriptCore

    @MainActor
    static func runtimeChecks() async {
        let runtimeFile = runtimeURL()
        guard FileManager.default.fileExists(atPath: runtimeFile.path) else {
            check("RaycastRuntime.generated.js exists", false, runtimeFile.path)
            return
        }
        check("RaycastRuntime.generated.js exists", true)

        let (runtime, host, recorder) = makeRuntime()
        do {
            try await runtime.boot(
                config: .current(supportDirectory: FileManager.default.temporaryDirectory))
            check("runtime boots in JavaScriptCore", true)
        } catch {
            check("runtime boots in JavaScriptCore", false, error.localizedDescription)
            return
        }

        let command = """
            "use strict";
            const { List, ActionPanel, Action, Icon, showToast, Toast } = require("@raycast/api");
            const React = require("react");
            const path = require("node:path");
            const os = require("node:os");
            const crypto = require("node:crypto");
            const { fileURLToPath, pathToFileURL } = require("node:url");
            const util = require("node:util");
            const h = React.createElement;
            module.exports.default = function Command() {
              const [count, setCount] = React.useState(0);
              const [derived, setDerived] = React.useState("pending");
              React.useEffect(() => {
                const timer = setTimeout(() => setCount(1), 20);
                crypto.pbkdf2("foobar", "foobarbazzybaz", 1e5, 64, "sha512", (error, key) =>
                  setDerived(error ? error.message : key.toString("hex").slice(0, 16)));
                showToast({ style: Toast.Style.Success, title: "hello" });
                return () => clearTimeout(timer);
              }, []);
              const digest = crypto.createHash("sha256").update("abc").digest("hex").slice(0, 8);
              const cpu = os.cpus()[0];
              const cpuTimes = Object.values(cpu.times).every(Number.isFinite) ? "cpu=ok" : "cpu=bad";
              // AbortSignal's statics, the brand node-fetch checks, and url.parse's legacy `path`.
              const abortable = [
                typeof AbortSignal.timeout, typeof AbortSignal.abort, typeof AbortSignal.any,
                String(AbortSignal.timeout(5e3).aborted), AbortSignal.abort().reason.name,
                Object.getPrototypeOf(AbortSignal.abort()).constructor.name,
                Object.prototype.toString.call(AbortSignal.abort()),
                require("node:url").parse("https://a.test/ajax.php?f=list").path,
              ].join(",");
              const errorCode = (callback) => {
                try { callback(); return "none"; } catch (error) { return error.code; }
              };
              const errorMessage = (callback) => {
                try { callback(); return "none"; } catch (error) { return error.message; }
              };
              const filePaths = [
                fileURLToPath("file:///Applications/szcast%20Beta.app"),
                fileURLToPath(pathToFileURL("/tmp/a#b.png")),
                pathToFileURL("/tmp/My Image.png").href,
                errorCode(() => fileURLToPath("file:///tmp/a%2Fb")),
                errorCode(() => fileURLToPath("file://example.com/tmp/a")),
                errorCode(() => fileURLToPath("https://example.com/a")),
              ].join("\\n");
              // execa and undici read all of these at module scope; each was once a TypeError.
              const debug = util.debuglog("execa");
              const utilShim = [
                typeof debug, String(debug.enabled), String(debug("ignored")),
                util.stripVTControlCharacters("\\u001B[31mred\\u001B[39m"),
                util.formatWithOptions({ colors: true }, "%s=%d", "n", 2),
                String(util.inspect.custom === Symbol.for("nodejs.util.inspect.custom")),
                typeof util.aborted(AbortSignal.abort()).then,
              ].join(",");
              // Bitwarden derives its session hash and caches the vault through exactly these calls.
              const encrypter = crypto.createCipheriv("aes-256-cbc", "k".repeat(32), "i".repeat(16));
              const encrypted = Buffer.concat([encrypter.update("hello szcast"), encrypter.final()]);
              const decrypter = crypto.createDecipheriv("aes-256-cbc", "k".repeat(32), Buffer.from("i".repeat(16)));
              const ecb = crypto.createCipheriv("aes-128-ecb", Buffer.alloc(16, 1), null).setAutoPadding(false);
              const gcmKey = Buffer.alloc(32, 7);
              const gcmSeal = (iv, aad) => {
                const cipher = crypto.createCipheriv("aes-256-gcm", gcmKey, iv);
                if (aad) cipher.setAAD(aad);
                const ciphertext = Buffer.concat([cipher.update("hello gcm"), cipher.final()]);
                return { ciphertext, tag: cipher.getAuthTag() };
              };
              const gcmOpen = (iv, sealed, aad) => {
                const decipher = crypto.createDecipheriv("aes-256-gcm", gcmKey, iv);
                if (aad) decipher.setAAD(aad);
                decipher.setAuthTag(sealed.tag);
                return Buffer.concat([decipher.update(sealed.ciphertext), decipher.final()]).toString("utf8");
              };
              const shortNonce = gcmSeal(Buffer.from("gcm-nonce-12"));
              // A 16-byte nonce proves CryptoKit derives a long GCM nonce the way Node does.
              const longNonce = gcmSeal(Buffer.alloc(16, 9), Buffer.from("header"));
              const cipherShim = [
                crypto.pbkdf2Sync("password", "salt", 1000, 16, "sha512").toString("hex"),
                crypto.pbkdf2Sync("", "", 1, 8, "SHA-256").toString("hex"),
                crypto.createCipheriv("aes-256-cbc", "k".repeat(32), "i".repeat(16)).final("hex"),
                encrypted.toString("hex"),
                decrypter.update(encrypted.toString("hex"), "hex", "utf8") + decrypter.final("utf8"),
                ecb.update(Buffer.alloc(16, 2)).toString("hex") + ecb.final("hex"),
                errorCode(() => {
                  const wrong = crypto.createDecipheriv("aes-256-cbc", "k".repeat(32), "i".repeat(16));
                  wrong.update(Buffer.alloc(16));
                  wrong.final();
                }),
                errorCode(() => crypto.createCipheriv("aes-256-cbc", "short", "i".repeat(16))),
                errorCode(() => crypto.pbkdf2Sync("p", "s", 1, 8, "nope")),
                shortNonce.tag.toString("hex") + ":" + shortNonce.ciphertext.toString("hex"),
                longNonce.tag.toString("hex") + ":" + longNonce.ciphertext.toString("hex"),
                gcmOpen(Buffer.alloc(16, 9), longNonce, Buffer.from("header")),
                errorMessage(() => gcmOpen(Buffer.alloc(16, 9), longNonce)),
                derived,
              ].join(",");
              return h(List, { navigationTitle: "Synthetic", isLoading: false },
                h(List.Item, {
                  title: "count=" + count,
                  subtitle: path.join("/a/b", "../c"),
                  icon: Icon.Circle,
                  accessories: [
                    { text: digest }, { text: abortable }, { text: filePaths },
                    { text: cpuTimes }, { text: cipherShim }, { text: utilShim },
                  ],
                  actions: h(ActionPanel, null,
                    h(Action, { title: "Bump", onAction: () => setCount((v) => v + 10) }))
                }));
            };
            """
        await runtime.start(
            session: "s1", code: command, file: URL(fileURLWithPath: "/tmp/synthetic.js"),
            mode: .view, context: launchContext())
        await settle(until: {
            guard let tree = recorder.trees.last else { return false }
            let item = ExtensionScreen(tree: tree, query: "").items.first
            let crypto = ExtensionAccessoriesView_labelForTest(
                item?.node.array("accessories").dropFirst(4).first)
            return item?.node.string("title") == "count=1" && host.toasts == ["hello"]
                && crypto?.hasSuffix(",6cba6dd1d44f53a3") == true
        })

        check("no failures", recorder.failures.isEmpty, recorder.failures.joined(separator: "\n"))
        check("rendered at least once", !recorder.trees.isEmpty)

        guard var screen = recorder.trees.last.map({ ExtensionScreen(tree: $0, query: "") }) else {
            check("screen builds from the live tree", false)
            return
        }
        check("screen builds from the live tree", true)
        check("navigation title", screen.navigationTitle == "Synthetic")
        check(
            "timer fired and re-rendered",
            screen.items.first?.node.string("title") == "count=1",
            screen.items.first?.node.string("title") ?? "nil")
        check(
            "node path shim", screen.items.first?.node.string("subtitle") == "/a/c",
            screen.items.first?.node.string("subtitle") ?? "nil")
        check(
            "crypto shim",
            ExtensionAccessoriesView_labelForTest(screen.items.first?.node.array("accessories").first)
                == "ba7816bf",
            String(describing: screen.items.first?.node.array("accessories").first))
        check(
            "os.cpus crosses the synchronous host bridge",
            ExtensionAccessoriesView_labelForTest(
                screen.items.first?.node.array("accessories").dropFirst(3).first) == "cpu=ok",
            String(describing: screen.items.first?.node.array("accessories")))
        check("toast reached the host", host.toasts == ["hello"], host.toasts.joined(separator: ","))
        check(
            "AbortSignal survives node-fetch's brand checks, and url.parse keeps its path",
            ExtensionAccessoriesView_labelForTest(
                screen.items.first?.node.array("accessories").dropFirst().first)
                == "function,function,function,false,AbortError,AbortSignal,"
                + "[object AbortSignal],/ajax.php?f=list",
            String(describing: screen.items.first?.node.array("accessories").dropFirst().first))
        check(
            "fileURLToPath decodes a path and rejects an unusable URL",
            ExtensionAccessoriesView_labelForTest(
                screen.items.first?.node.array("accessories").dropFirst(2).first)
                == "/Applications/szcast Beta.app\n/tmp/a#b.png\n"
                + "file:///tmp/My%20Image.png\n"
                + "ERR_INVALID_FILE_URL_PATH\nERR_INVALID_FILE_URL_HOST\n"
                + "ERR_INVALID_URL_SCHEME",
            String(describing: screen.items.first?.node.array("accessories").dropFirst(2).first))
        check(
            "crypto shim derives PBKDF2 keys, round-trips AES and authenticates GCM like Node",
            ExtensionAccessoriesView_labelForTest(
                screen.items.first?.node.array("accessories").dropFirst(4).first)
                == "afe6c5530785b6cc6b1c6453384731bd,f7ce0b653d2d72a4,5d11c49af18b4b3e482508362bd2c857,"
                + "63913404464f12707c05f5b810227633,"
                + "hello szcast,17d614f379a9359077e95577fd31c20a,ERR_OSSL_BAD_DECRYPT,"
                + "ERR_CRYPTO_INVALID_KEYLEN,ERR_CRYPTO_INVALID_DIGEST,"
                + "875a7af65e66ba29298577f2c937c48b:589dd2d6d2696c5310,"
                + "749e7f715a23139cbfa9b3259ab594e1:aaefe159005653143a,hello gcm,"
                + "Unsupported state or unable to authenticate data,6cba6dd1d44f53a3",
            String(describing: screen.items.first?.node.array("accessories").dropFirst(4).first))
        check(
            "util shim answers debuglog, stripVTControlCharacters, aborted and inspect.custom",
            ExtensionAccessoriesView_labelForTest(screen.items.first?.node.array("accessories").last)
                == "function,false,undefined,red,n=2,true,function",
            String(describing: screen.items.first?.node.array("accessories").last))

        let actions = ExtensionScreen.actions(in: screen.actionPanel(forItemAt: 0))
        check("action is dispatchable", actions.first?.handler != nil)
        if let handler = actions.first?.handler {
            await runtime.dispatch(
                session: "s1", handler: handler,
                payload: ExtensionRuntime.jsonString(from: []))
            await settle(until: {
                recorder.trees.last.map {
                    ExtensionScreen(tree: $0, query: "").items.first?.node.string("title")
                }
                    == "count=11"
            })
            screen = ExtensionScreen(tree: recorder.trees.last!, query: "")
            check(
                "action re-rendered the row",
                screen.items.first?.node.string("title") == "count=11",
                screen.items.first?.node.string("title") ?? "nil")
        }

        // Command arguments must reach `props.arguments`, and the bag must exist even when empty.
        let (withArguments, _, argumentRecorder) = makeRuntime()
        try? await withArguments.boot(
            config: .current(supportDirectory: FileManager.default.temporaryDirectory))
        let argumentCommand = #"""
            "use strict";
            const { Detail } = require("@raycast/api");
            const React = require("react");
            module.exports.default = function (props) {
              const bag = props.arguments;
              return React.createElement(Detail, {
                markdown: [bag.hours, bag.minutes, Object.keys(bag).length, props.launchType].join("|"),
              });
            };
            """#
        await withArguments.start(
            session: "sA", code: argumentCommand, file: URL(fileURLWithPath: "/tmp/args.js"),
            mode: .view, context: launchContext(arguments: ["hours": "0", "minutes": "5"]))
        await settle()
        let argumentMarkdown = argumentRecorder.trees.last?.activeRoot?.string("markdown") ?? ""
        check(
            "launch arguments reach props.arguments", argumentMarkdown == "0|5|2|userInitiated",
            argumentMarkdown)
        await withArguments.stop(session: "sA")

        // React's scheduler drives commits through `setTimeout`, shared across sessions.
        let (pending, _, pendingRecorder) = makeRuntime()
        try? await pending.boot(
            config: .current(supportDirectory: FileManager.default.temporaryDirectory))
        let tickingCommand = #"""
            "use strict";
            const { List } = require("@raycast/api");
            const React = require("react");
            module.exports.default = function Command() {
              const [tick, setTick] = React.useState(0);
              React.useEffect(() => {
                const id = setInterval(() => setTick((v) => v + 1), 40);
                return () => clearInterval(id);
              }, []);
              return React.createElement(List, null,
                React.createElement(List.Item, { key: "t", title: "tick=" + tick }));
            };
            """#
        await pending.start(
            session: "p1", code: tickingCommand, file: URL(fileURLWithPath: "/tmp/tick.js"),
            mode: .view, context: launchContext())
        await settle(70)
        await pending.stop(session: "p1")
        pending.shutdown()
        let pendingRerun = Recorder()
        pending.setDelegate(pendingRerun)
        try? await pending.boot(
            config: .current(supportDirectory: FileManager.default.temporaryDirectory))
        await pending.start(
            session: "p2", code: tickingCommand, file: URL(fileURLWithPath: "/tmp/tick.js"),
            mode: .view, context: launchContext())
        await settle(150)
        check(
            "a re-run after stopping mid-timer still renders",
            !pendingRerun.trees.isEmpty,
            "first run rendered \(pendingRecorder.trees.count)×; "
                + pendingRerun.failures.joined(separator: "|"))
        await pending.stop(session: "p2")

        await runtime.stop(session: "s1")
        let rerunRecorder = Recorder()
        runtime.setDelegate(rerunRecorder)
        await runtime.start(
            session: "s1b", code: command, file: URL(fileURLWithPath: "/tmp/synthetic.js"),
            mode: .view, context: launchContext())
        await settle()
        check(
            "a second run in the same runtime renders",
            !rerunRecorder.trees.isEmpty, rerunRecorder.failures.joined(separator: "|"))
        check(
            "the second run's timers still fire",
            rerunRecorder.trees.last
                .map { ExtensionScreen(tree: $0, query: "").items.first?.node.string("title") == "count=1" }
                == true,
            rerunRecorder.trees.last
                .flatMap { ExtensionScreen(tree: $0, query: "").items.first?.node.string("title") }
                ?? "no tree")
        await runtime.stop(session: "s1b")
        runtime.setDelegate(recorder)

        let (headless, headlessHost, headlessRecorder) = makeRuntime()
        try? await headless.boot(
            config: .current(supportDirectory: FileManager.default.temporaryDirectory))
        await headless.start(
            session: "s2",
            code: """
                "use strict";
                const api = require("@raycast/api");
                module.exports.default = async function () {
                  await api.showHUD("done");
                };
                """,
            file: URL(fileURLWithPath: "/tmp/headless.js"), mode: .noView,
            context: launchContext(mode: .noView))
        await settle()
        check("no-view command finished", headlessRecorder.finished, headlessRecorder.failures.joined())
        check("no-view HUD reached the host", headlessHost.huds == ["done"])
        await headless.stop(session: "s2")

        // A throwing command surfaces its error rather than taking the runtime down.
        let (failing, _, failingRecorder) = makeRuntime()
        try? await failing.boot(
            config: .current(supportDirectory: FileManager.default.temporaryDirectory))
        await failing.start(
            session: "s3",
            code: #"module.exports.default = function () { throw new Error("kaboom"); };"#,
            file: URL(fileURLWithPath: "/tmp/bad.js"), mode: .view, context: launchContext())
        await settle()
        check(
            "a throwing command reports a failure",
            failingRecorder.failures.contains { $0.contains("kaboom") },
            failingRecorder.failures.joined(separator: "|"))
        await failing.stop(session: "s3")

        await swiftHelperChecks()
        await processKillChecks()
        await stdioDescriptorChecks()
        await spawnLocaleAndStdinChecks()
        await childProcessAfterShutdownRebootChecks()
        zlibChecks()
    }

    /// Drives a dropdown-filtered command from its empty first render to visible results.
    @MainActor
    static func searchAccessoryRuntimeChecks() async {
        let (runtime, _, recorder) = makeRuntime()
        do {
            try await runtime.boot(
                config: .current(supportDirectory: FileManager.default.temporaryDirectory))
        } catch {
            check("search accessory runtime boots", false, error.localizedDescription)
            return
        }

        let command = """
            "use strict";
            const { List } = require("@raycast/api");
            const React = require("react");
            const h = React.createElement;
            module.exports.default = function Command() {
              const [type, setType] = React.useState(null);
              const accessory = h(List.Dropdown, {
                defaultValue: "all",
                onChange: setType,
              },
                h(List.Dropdown.Item, { title: "All Types", value: "all" }),
                h(List.Dropdown.Item, { title: "Folders", value: "folders" })
              );
              return h(List, { searchBarAccessory: accessory },
                type ? h(List.Item, { title: "filter=" + type }) : null
              );
            };
            """
        await runtime.start(
            session: "sAccessory", code: command,
            file: URL(fileURLWithPath: "/tmp/search-accessory.js"), mode: .view,
            context: launchContext())
        await settle()

        guard let firstTree = recorder.trees.last else {
            check("dropdown-filtered command renders", false)
            runtime.shutdown()
            return
        }
        let firstScreen = ExtensionScreen(tree: firstTree, query: "")
        check("dropdown-filtered command starts empty", firstScreen.items.isEmpty)
        guard
            let accessory = ExtensionSearchAccessory(
                node: firstTree.activeRoot?.node("searchBarAccessory")),
            let initialValue = accessory.initialValue(stored: nil),
            let handler = accessory.onChange
        else {
            check("live dropdown exposes an initial dispatch", false)
            runtime.shutdown()
            return
        }
        check("live dropdown exposes an initial dispatch", initialValue == "all")
        check("an uncontrolled dropdown leaves the value to Swift", accessory.controlledValue == nil)

        await runtime.dispatch(
            session: "sAccessory", handler: handler,
            payload: ExtensionRuntime.jsonString(from: [initialValue]))
        await settle()
        let seededScreen = recorder.trees.last.map { ExtensionScreen(tree: $0, query: "") }
        check(
            "initial dropdown dispatch reveals filtered rows",
            seededScreen?.items.first?.node.string("title") == "filter=all",
            seededScreen?.items.first?.node.string("title") ?? "no row")

        let renderCount = recorder.trees.count
        await settle(50)
        check(
            "a seeded dropdown settles rather than re-rendering",
            recorder.trees.count == renderCount,
            "\(renderCount) → \(recorder.trees.count)")

        // The node id is what the held pick is keyed by, so a re-render must not renumber it.
        check(
            "the dropdown keeps its node id across renders",
            recorder.trees.last.flatMap {
                ExtensionSearchAccessory(node: $0.activeRoot?.node("searchBarAccessory"))?.nodeID
            } == accessory.nodeID)
        await runtime.stop(session: "sAccessory")
    }

    static let storeValueCommand = """
        "use strict";
        const { Form, ActionPanel, Action, showToast } = require("@raycast/api");
        const React = require("react");
        const h = React.createElement;
        module.exports.default = function Command() {
          return h(Form, {
            actions: h(ActionPanel, null, h(Action.SubmitForm, {
              title: "Generate",
              onSubmit: (values) => showToast({ title: values.format + "|" + values.scratch + "|" + values.remember }),
            })),
          },
            h(Form.TextField, { id: "format", storeValue: true }),
            h(Form.TextField, { id: "scratch", defaultValue: "blank" }),
            h(Form.Checkbox, { id: "remember", label: "Remember", storeValue: true }));
        };
        """

    @MainActor
    static func formStoreValueRuntimeChecks() async {
        func field(_ id: String, in tree: RenderTree?) -> RenderNode? {
            tree?.activeRoot?.children.first { $0.string("id") == id }
        }

        let (first, host, recorder) = makeRuntime()
        try? await first.boot(config: .current(supportDirectory: FileManager.default.temporaryDirectory))
        await first.start(
            session: "sStore", code: storeValueCommand, file: URL(fileURLWithPath: "/tmp/store.js"),
            mode: .view, context: launchContext(command: "generate"))
        await settle(until: { field("format", in: recorder.trees.last) != nil })
        check(
            "a storeValue field without a saved value starts empty",
            field("format", in: recorder.trees.last)?.string("value") == "")

        for (id, value) in [("format", "{word}-{number:4}" as Any), ("scratch", "typed"), ("remember", true)]
        {
            guard let handler = field(id, in: recorder.trees.last)?.handler("onSzcastChange") else {
                check("form field \(id) exposes a change handler", false)
                return
            }
            await first.dispatch(
                session: "sStore", handler: handler, payload: ExtensionRuntime.jsonString(from: [value]))
        }
        await settle()
        check("editing a form stores nothing", host.storedForms.isEmpty)

        guard
            let submit = recorder.trees.last?.activeRoot?.firstDescendant(ofType: "Action")?.handler(
                "onAction")
        else {
            check("the form exposes its submit action", false)
            return
        }
        await first.dispatch(session: "sStore", handler: submit, payload: "[]")
        await settle(until: { !host.storedForms.isEmpty })
        let stored = host.storedForms.last
        check("submitting stores under the running command", stored?.command == "generate")
        check(
            "submitting stores only the storeValue fields",
            stored?.values == ["format": #""{word}-{number:4}""#, "remember": "true"],
            String(describing: stored?.values))
        await first.stop(session: "sStore")
        first.shutdown()

        let (second, secondHost, secondRecorder) = makeRuntime()
        try? await second.boot(config: .current(supportDirectory: FileManager.default.temporaryDirectory))
        await second.start(
            session: "sRestore", code: storeValueCommand, file: URL(fileURLWithPath: "/tmp/store.js"),
            mode: .view,
            context: launchContext(
                command: "generate",
                formValues: (stored?.values ?? [:]).merging(["scratch": #""leaked""#]) { $1 }))
        await settle(until: { field("format", in: secondRecorder.trees.last) != nil })
        let tree = secondRecorder.trees.last
        check(
            "a fresh runtime restores the submitted text",
            field("format", in: tree)?.string("value") == "{word}-{number:4}",
            field("format", in: tree)?.string("value") ?? "nil")
        check("a fresh runtime restores the checkbox", field("remember", in: tree)?.bool("value") == true)
        check(
            "a field without storeValue ignores a saved value",
            field("scratch", in: tree)?.string("value") == "blank")

        if let submit = tree?.activeRoot?.firstDescendant(ofType: "Action")?.handler("onAction") {
            await second.dispatch(session: "sRestore", handler: submit, payload: "[]")
            await settle(until: { !secondHost.toasts.isEmpty })
        }
        check(
            "a restored value reaches onSubmit",
            secondHost.toasts == ["{word}-{number:4}|blank|true"],
            secondHost.toasts.joined(separator: ","))
        await second.stop(session: "sRestore")
        second.shutdown()
    }

    @MainActor
    static func nodeContractChecks() async {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("szcast-archive-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let (runtime, host, recorder) = makeRuntime()
        try? await runtime.boot(config: .current(supportDirectory: directory))
        let command = """
            const fs = require("fs"), zlib = require("zlib"), assert = require("assert");
            const call = (name, ...args) => new Promise((resolve, reject) =>
              fs[name](...args, (error, ...values) => error ? reject(error) : resolve(values)));
            module.exports.default = async () => {
              const file = "\(directory.path)/output", moved = file + ".moved";
              const gzip = Buffer.from("H4sIAAAAAAAC/ytJLGL4X5BYmZOfmAIANNN0xgwAAAA=", "base64");
              const expected = Buffer.from("74617200ff7061796c6f6164", "hex");
              const unzip = new zlib.Unzip();
              const concat = Buffer.concat;
              let decoded;
              try {
                Buffer.concat = (chunks) => chunks;
                assert.equal(unzip._processChunk(gzip.subarray(0, 10), 0).length, 0);
                decoded = unzip._processChunk(gzip.subarray(10), 4);
              } finally { Buffer.concat = concat; unzip.close(); }
              assert(decoded.equals(expected));
              const flags = fs.constants.O_WRONLY | fs.constants.O_CREAT | fs.constants.O_EXCL;
              const [fd] = await call("open", file, flags, 0o600);
              const [written, same] = await call("write", fd, decoded, 0, decoded.length, null);
              assert.equal(written, expected.length); assert(same === decoded);
              await call("futimes", fd, new Date(1000000), new Date(2000000));
              await call("close", fd);
              const code = (fn) => { try { fn(); return "none"; } catch (error) { return error.code; } };
              assert.equal(code(() => fs.openSync(file, "wx")), "EEXIST");
              const [reader] = await call("open", file, "r");
              fs.renameSync(file, moved);
              const buffer = Buffer.alloc(expected.length + 2, 42);
              const [count, sameBuffer] = await call("read", reader, buffer, 1, expected.length, 0);
              assert.equal(count, expected.length); assert(sameBuffer === buffer);
              assert(buffer.subarray(1, -1).equals(expected)); assert.equal(buffer[0], 42);
              assert.equal(fs.readSync(reader, buffer, 0, 3, null), 3);
              assert.equal(buffer.subarray(0, 3).toString(), "tar");
              assert.equal(fs.readSync(reader, buffer, 0, expected.length, null), expected.length - 3);
              assert.equal(fs.readSync(reader, buffer, 0, 1, null), 0);
              fs.closeSync(reader);
              assert.equal(code(() => fs.readSync(reader, buffer, 0, 1, null)), "EBADF");
              assert.equal(code(() => fs.openSync(moved + "/nested", "w")), "ENOTDIR");
              const writer = fs.openSync(moved, "r+");
              fs.writeSync(writer, Buffer.from("X"), 0, 1, 2);
              fs.writeSync(writer, Buffer.from("Y"), 0, 1, null);
              fs.closeSync(writer);
              assert.equal(fs.readFileSync(moved).subarray(0, 3).toString(), "YaX");
              const listing = "\(directory.path)/listing";
              fs.mkdirSync(listing + "/folder", { recursive: true });
              assert.equal(code(() => fs.mkdirSync(listing + "/folder")), "EEXIST");
              assert.equal(code(() => fs.mkdirSync(moved)), "EEXIST");
              assert.equal(code(() => fs.mkdirSync(listing + "/missing/child")), "ENOENT");
              assert.equal(await call("mkdir", listing + "/folder").then(
                () => "none", (error) => error.code), "EEXIST");
              fs.mkdirSync(listing + "/folder", { recursive: true });
              fs.utimesSync(listing, new Date(1000000), new Date(2000005));
              const stamped = fs.statSync(listing);
              assert.equal(stamped.atime.getTime(), 1000000);
              assert.equal(stamped.mtime.getTime(), 2000005);
              assert.equal(stamped.mode & 0o170000, 0o040000);
              await call("utimes", listing, 3000, 4000.25);
              assert.equal(fs.statSync(listing).mtime.getTime(), 4000250);
              await fs.promises.utimes(listing, "5000", "6000.125");
              assert.equal(fs.statSync(listing).mtime.getTime(), 6000125);
              for (const stamp of [1700000000001, 1700000000999, Date.now()]) {
                await call("utimes", listing, new Date(stamp), new Date(stamp));
                assert.equal(fs.statSync(listing).mtime.getTime(), stamp);
              }
              const touched = Date.now();
              fs.utimesSync(listing, -1, -1);
              assert(fs.statSync(listing).mtimeMs >= touched);
              assert(fs.statSync(listing).mtimeMs <= Date.now());
              assert.equal(code(() => fs.utimesSync(listing + "/missing", 0, 0)), "ENOENT");
              assert.equal(code(() => fs.utimesSync(listing, Infinity, 0)), "ERR_INVALID_ARG_VALUE");
              fs.writeFileSync(listing + "/entry", "");
              const handle = fs.opendirSync(listing);
              assert.equal(handle.path, listing);
              const first = handle.readSync(), second = handle.readSync();
              assert.equal(handle.readSync(), null);
              handle.closeSync();
              assert.equal(code(() => handle.readSync()), "ERR_DIR_CLOSED");
              const byName = Object.fromEntries([first, second].map((entry) => [entry.name, entry]));
              assert(byName.entry.isFile() && byName.folder.isDirectory());
              assert.equal(byName.entry.parentPath, listing);
              const [callbackDir] = await call("opendir", listing);
              assert.equal((await callbackDir.read()).constructor, fs.Dirent);
              await callbackDir.close();
              const iterated = await Array.fromAsync(await fs.promises.opendir(listing));
              assert.equal(iterated.map((entry) => entry.name).sort().join(), "entry,folder");
              const zlibDecoded = new zlib.Unzip()._processChunk(
                Buffer.from("eJwrSSxi+F+QWJmTn5gCACHpBTE=", "base64"), 4);
              assert(zlibDecoded.equals(expected));
              const invalid = new zlib.Unzip();
              assert.throws(() => invalid._processChunk(Buffer.from("invalid"), 4));
              invalid.close();
              // axios picks its Node http adapter by this tag, and inherits from streams ES5-style.
              assert.equal(Object.prototype.toString.call(process), "[object process]");
              const { Readable, Writable } = require("stream");
              // node-fetch sends a body through `Readable.from`, which never splits it into bytes.
              const body = await Array.fromAsync(Readable.from("hello"));
              assert.equal(body.length, 1); assert.equal(String(body[0]), "hello");
              function Legacy() { Writable.call(this, { highWaterMark: 7 }); }
              Legacy.prototype = Object.create(Writable.prototype);
              Legacy.prototype._write = function (chunk, encoding, callback) { this.seen = chunk; callback(); };
              const legacy = new Legacy();
              assert(legacy instanceof Writable);
              assert.equal(legacy.writableLength, 0);
              legacy.write(Buffer.from("hi"));
              assert.equal(String(legacy.seen), "hi");
              await require("@raycast/api").showHUD("archive IO passed");
            };
            """
        await runtime.start(
            session: "archive", code: command, file: directory.appendingPathComponent("test.js"),
            mode: .noView, context: launchContext(mode: .noView))
        await settle()
        check(
            "node file, zlib and stream contracts", host.huds == ["archive IO passed"],
            recorder.failures.joined(separator: "|"))
        await runtime.stop(session: "archive")
        runtime.shutdown()
    }

    @MainActor
    static func bufferEventChecks() async {
        for (name, body) in [
            (
                "slow-buffer",
                """
                  const { Buffer } = require("buffer");
                  const SafeBuffer = Buffer.from && Buffer.alloc && Buffer.allocUnsafe && Buffer.allocUnsafeSlow
                    ? Buffer : function (size) { return Buffer(size); };
                  assert.equal(new SafeBuffer(4).length, 4);
                  assert(Object.keys(Buffer).includes("allocUnsafeSlow"));
                  const first = SafeBuffer.allocUnsafeSlow(4), second = SafeBuffer.allocUnsafeSlow(4);
                  first[0] = 91;
                  assert.equal(Array.from(second).join(), "0,0,0,0");
                  assert(first.buffer !== second.buffer);
                  assert(Buffer.isBuffer(Buffer.allocUnsafeSlow(0)));
                  assert.equal(Buffer.allocUnsafeSlow(0).length, 0);
                """
            ),
            (
                "once-receiver",
                """
                  const { EventEmitter } = require("events");
                  const emitter = new EventEmitter(), calls = [];
                  assert(emitter.once("ready", function (...args) {
                    calls.push([this === emitter, ...args, emitter.listenerCount("ready")]);
                    emitter.emit("ready", "recursive");
                  }) === emitter);
                  assert(emitter.emit("ready", "value", 7));
                  assert.equal(JSON.stringify(calls), '[[true,"value",7,0]]');
                  assert(!emitter.emit("ready", "again"));
                  let removedCalls = 0;
                  function removed() { removedCalls++; }
                  emitter.once("removed", removed).removeListener("removed", removed);
                  emitter.emit("removed");
                  assert.equal(removedCalls, 0);
                  const ordinary = [];
                  emitter.on("ordinary", function (value) { ordinary.push([this === emitter, value]); });
                  emitter.emit("ordinary", 1);
                  emitter.emit("ordinary", 2);
                  assert.equal(JSON.stringify(ordinary), "[[true,1],[true,2]]");
                """
            )
        ] {
            let (runtime, host, recorder) = makeRuntime()
            try? await runtime.boot(
                config: .current(supportDirectory: FileManager.default.temporaryDirectory))
            let command = """
                module.exports.default = async () => {
                  const assert = require("assert");
                  \(body)
                  await require("@raycast/api").showHUD("\(name) passed");
                };
                """
            await runtime.start(
                session: name, code: command,
                file: FileManager.default.temporaryDirectory.appendingPathComponent("\(name).js"),
                mode: .noView, context: launchContext(mode: .noView))
            await settle()
            check(name, host.huds == ["\(name) passed"], recorder.failures.joined(separator: "|"))
            await runtime.stop(session: name)
            runtime.shutdown()
        }
    }

    @MainActor
    static func sharedArrayBufferChecks() async {
        let (runtime, host, recorder) = makeRuntime()
        defer { runtime.shutdown() }
        do {
            try await runtime.boot(
                config: .current(supportDirectory: FileManager.default.temporaryDirectory))
            let command = #"""
                const assert = require("assert");
                const lock = new Int32Array(new SharedArrayBuffer(4));
                Atomics.store(lock, 0, 5);
                assert.equal(Atomics.add(lock, 0, "3"), 5);
                assert.equal(Atomics.compareExchange(lock, 0, "8", 0), 8);
                assert.equal(Atomics.load(lock, 0), 0);
                assert.equal(Atomics.wait(lock, 0, 1), "not-equal");
                assert.equal(Atomics.wait(lock, undefined, 4294967296, 0), "timed-out");
                assert.equal(Atomics.wait(lock, 0, 0, -1), "timed-out");
                assert.equal(Atomics.notify(lock, 0), 0);
                const started = Date.now();
                assert.equal(Atomics.wait(lock, 0, 0, 40), "timed-out");
                assert(Date.now() - started >= 40);
                const big = new BigInt64Array(new SharedArrayBuffer(8));
                assert.equal(Atomics.wait(big, 0, "0", 0), "timed-out");
                assert.equal(Atomics.wait(big, 0, 1n), "not-equal");
                for (const operation of [
                  () => Atomics.wait(new Uint32Array(1), 0, 0, 0),
                  () => Atomics.wait(lock, 0, 0n, 0),
                  () => Atomics.wait(lock, 0, 0),
                  () => Atomics.wait(lock, 0, 0, Infinity),
                ]) assert.throws(operation, TypeError);
                assert.throws(() => Atomics.wait(lock, 1, 0, 0), RangeError);
                module.exports.default = async () => {
                  await require("@raycast/api").showHUD("SharedArrayBuffer passed");
                };
                """#
            await runtime.start(
                session: "shared-buffer", code: command,
                file: URL(fileURLWithPath: "/tmp/shared-buffer.js"), mode: .noView,
                context: launchContext(mode: .noView))
            await settle(until: { recorder.finished || !recorder.failures.isEmpty })
            check(
                "SharedArrayBuffer allocation and finite waits work in JavaScriptCore",
                host.huds == ["SharedArrayBuffer passed"] && recorder.finished,
                recorder.failures.joined(separator: "|"))
            await runtime.stop(session: "shared-buffer")
        } catch {
            check("SharedArrayBuffer runtime boots", false, String(describing: error))
        }
    }

    /// sql.js loads through `WebAssembly.instantiate`, whose promise never settled on the JS queue.
    @MainActor
    static func webAssemblyChecks() async {
        let (runtime, host, recorder) = makeRuntime()
        try? await runtime.boot(
            config: .current(supportDirectory: FileManager.default.temporaryDirectory))
        let command = """
            module.exports.default = async () => {
              const add = "AGFzbQEAAAABBwFgAn9/AX8DAgEABwcBA2FkZAAACgkBBwAgACABags=";
              const bytes = Buffer.from(add, "base64");
              const { module, instance } = await WebAssembly.instantiate(bytes);
              const compiled = await WebAssembly.instantiate(await WebAssembly.compile(bytes));
              const invalid = await WebAssembly.instantiate(new Uint8Array([0, 1, 2])).then(
                () => "resolved", (error) => error instanceof WebAssembly.CompileError);
              const sum = instance.exports.add(2, 3) + compiled.exports.add(4, 5);
              const isModule = module instanceof WebAssembly.Module;
              await require("@raycast/api").showHUD(`${isModule} ${sum} ${invalid}`);
            };
            """
        await runtime.start(
            session: "wasm", code: command, file: URL(fileURLWithPath: "/tmp/wasm.js"),
            mode: .noView, context: launchContext(mode: .noView))
        await settle()
        check(
            "WebAssembly promise APIs settle", host.huds == ["true 14 true"],
            "\(host.huds) \(recorder.failures.joined(separator: "|"))")
        await runtime.stop(session: "wasm")
        runtime.shutdown()
    }

    /// `withAccessToken` hands React an async component, which only renders while the promise it
    /// suspended on comes back rather than being remade every attempt (#519).
    @MainActor
    static func asyncComponentChecks() async {
        let (runtime, _, recorder) = makeRuntime()
        do {
            try await runtime.boot(
                config: .current(supportDirectory: FileManager.default.temporaryDirectory))
        } catch {
            check("async component runtime boots", false, error.localizedDescription)
            return
        }

        let command = """
            "use strict";
            const { List, ActionPanel, Action } = require("@raycast/api");
            const React = require("react");
            const h = React.createElement;
            function Inner() {
              const [count, setCount] = React.useState(0);
              return h(List, null, h(List.Item, {
                title: "count=" + count,
                actions: h(ActionPanel, null,
                  h(Action, { title: "Bump", onAction: () => setCount((v) => v + 1) })),
              }));
            }
            async function Wrapped(props) { return await Inner(props); }
            module.exports.default = function Command(props) { return h(Wrapped, props); };
            """
        await runtime.start(
            session: "sAsync", code: command, file: URL(fileURLWithPath: "/tmp/async.js"),
            mode: .view, context: launchContext())
        await settle()

        check(
            "an async command renders", recorder.failures.isEmpty,
            recorder.failures.joined(separator: "\n"))
        guard let tree = recorder.trees.last else {
            check("an async command reaches the screen", false)
            runtime.shutdown()
            return
        }
        var screen = ExtensionScreen(tree: tree, query: "")
        check(
            "an async command reaches the screen",
            screen.items.first?.node.string("title") == "count=0",
            screen.items.first?.node.string("title") ?? "nil")

        let actions = ExtensionScreen.actions(in: screen.actionPanel(forItemAt: 0))
        if let handler = actions.first?.handler {
            await runtime.dispatch(
                session: "sAsync", handler: handler,
                payload: ExtensionRuntime.jsonString(from: []))
            await settle()
            screen = ExtensionScreen(tree: recorder.trees.last!, query: "")
            check(
                "state inside an async command still updates",
                screen.items.first?.node.string("title") == "count=1",
                screen.items.first?.node.string("title") ?? "nil")
        } else {
            check("state inside an async command still updates", false, "no dispatchable action")
        }
        await runtime.stop(session: "sAsync")
    }

    /// Raycast's `swift:` wrapper chmods its bundled helper before spawning it: store zips ship it 644.
    @MainActor
    static func swiftHelperChecks() async {
        let helper = FileManager.default.temporaryDirectory
            .appendingPathComponent("szcast-helper-\(UUID().uuidString)")
        try? Data("#!/bin/sh\necho '{\"hex\":\"#FF0000\"}'\n".utf8).write(to: helper)
        defer { try? FileManager.default.removeItem(at: helper) }

        let (runtime, _, recorder) = makeRuntime()
        try? await runtime.boot(
            config: .current(supportDirectory: FileManager.default.temporaryDirectory))
        let command = """
            "use strict";
            const { Detail } = require("@raycast/api");
            const React = require("react");
            const { chmod } = require("fs/promises");
            const { spawn } = require("child_process");
            module.exports.default = function Command() {
              const [state, setState] = React.useState("pending");
              React.useEffect(() => {
                (async () => {
                  await chmod("\(helper.path)", "755");
                  const child = spawn("\(helper.path)", ["pick"]);
                  const out = [];
                  child.stdout.on("data", (chunk) => out.push(chunk.toString()));
                  child.on("exit", (code) => setState(code + ":" + JSON.parse(out.join("")).hex));
                })().catch((error) => setState("threw:" + error.message));
              }, []);
              return React.createElement(Detail, { markdown: state });
            };
            """
        await runtime.start(
            session: "sSwift", code: command, file: URL(fileURLWithPath: "/tmp/swift-helper.js"),
            mode: .view, context: launchContext())
        await settle(until: { recorder.trees.last?.activeRoot?.string("markdown") == "0:#FF0000" })

        let mode = (try? FileManager.default.attributesOfItem(atPath: helper.path))
            .flatMap { $0[.posixPermissions] as? NSNumber }
        check("chmod applies the requested mode", mode?.intValue == 0o755, String(describing: mode))
        check(
            "a chmodded helper is spawnable",
            recorder.trees.last?.activeRoot?.string("markdown") == "0:#FF0000",
            recorder.trees.last?.activeRoot?.string("markdown") ?? "no tree")
        await runtime.stop(session: "sSwift")
    }

    /// Timers pauses by storing `exec`'s pid and later `process.kill`ing the shell before it rings.
    @MainActor
    static func processKillChecks() async {
        let marker = FileManager.default.temporaryDirectory
            .appendingPathComponent("szcast-rang-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: marker) }

        let (runtime, _, recorder) = makeRuntime()
        try? await runtime.boot(
            config: .current(supportDirectory: FileManager.default.temporaryDirectory))
        let command = """
            "use strict";
            const { Detail } = require("@raycast/api");
            const React = require("react");
            const { exec } = require("child_process");
            const process = require("process");
            const code = (run) => { try { run(); return "ok"; } catch (error) { return error.code; } };
            module.exports.default = function Command() {
              const [state, setState] = React.useState("pending");
              React.useEffect(() => {
                const child = exec("sleep 1 >/dev/null 2>&1; touch '\(marker.path)'", (error) => {
                  setState([live, error ? "failed" : "passed", child.kill(), code(() => process.kill(0)),
                    code(() => process.kill(2147483647, 0)), code(() => process.kill(child.pid, "SIGNOPE"))
                  ].join(","));
                });
                const live = child.pid > 0 && process.kill(child.pid, 0) && process.kill(child.pid);
              }, []);
              return React.createElement(Detail, { markdown: state });
            };
            """
        await runtime.start(
            session: "sKill", code: command, file: URL(fileURLWithPath: "/tmp/process-kill.js"),
            mode: .view, context: launchContext())
        await settle(1500)

        check(
            "a killed exec child never runs the rest of its script",
            !FileManager.default.fileExists(atPath: marker.path))
        // Signals reach only pids this runtime started: pid 0 and a made-up pid are both
        // EPERM now, where an untracked-but-nonexistent pid used to report ESRCH.
        check(
            "exec returns a live pid and process.kill reaches only its own children",
            recorder.trees.last?.activeRoot?.string("markdown")
                == "true,failed,false,EPERM,EPERM,ERR_UNKNOWN_SIGNAL",
            recorder.trees.last?.activeRoot?.string("markdown") ?? "no tree")
        await runtime.stop(session: "sKill")
    }

    @MainActor
    static func stdioDescriptorChecks() async {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("szcast-stdio-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }

        let (runtime, _, recorder) = makeRuntime()
        try? await runtime.boot(
            config: .current(supportDirectory: FileManager.default.temporaryDirectory))
        let command = """
            "use strict";
            const { Detail } = require("@raycast/api");
            const React = require("react");
            const fs = require("fs");
            const { spawn, spawnSync } = require("child_process");
            const run = (file, args, stdio) => new Promise((resolve) => {
              const child = spawn(file, args, { stdio });
              let out = "";
              child.stdout.on("data", (chunk) => (out += chunk));
              child.on("close", (code) => resolve(code + ":" + out.trim()));
            });
            module.exports.default = function Command() {
              const [state, setState] = React.useState("pending");
              React.useEffect(() => {
                (async () => {
                  const output = fs.openSync("\(file.path)", "wx");
                  const wrote = await run("/bin/echo", ["hello"], ["ignore", output, "pipe"]);
                  fs.closeSync(output);
                  const input = fs.openSync("\(file.path)", "r");
                  const read = await run("/bin/cat", [], [input, "pipe", "pipe"]);
                  fs.closeSync(input);
                  const syncInput = fs.openSync("\(file.path)", "r");
                  const sync = spawnSync("/bin/cat", [], { stdio: [syncInput, "pipe", "pipe"] });
                  fs.closeSync(syncInput);
                  setState([wrote, read, sync.stdout.toString().trim()].join(","));
                })().catch((error) => setState("threw:" + error.message));
              }, []);
              return React.createElement(Detail, { markdown: state });
            };
            """
        await runtime.start(
            session: "sStdio", code: command, file: URL(fileURLWithPath: "/tmp/stdio-descriptors.js"),
            mode: .view, context: launchContext())
        await settle(until: { recorder.trees.last?.activeRoot?.string("markdown") == "0:,0:hello,hello" })

        check(
            "a stdout descriptor receives the child's output",
            (try? String(contentsOf: file, encoding: .utf8)) == "hello\n")
        check(
            "a stdin descriptor feeds spawn and spawnSync",
            recorder.trees.last?.activeRoot?.string("markdown") == "0:,0:hello,hello",
            recorder.trees.last?.activeRoot?.string("markdown") ?? "no tree")
        await runtime.stop(session: "sStdio")
    }

    @MainActor
    static func spawnLocaleAndStdinChecks() async {
        let defaultEnv = ExtensionBootConfig.defaultEnvironment(from: ["PATH": "/usr/bin"])
        check("defaultEnvironment supplies UTF-8 LANG when unset", defaultEnv["LANG"] == "en_US.UTF-8")
        let cLocaleEnv = ExtensionBootConfig.defaultEnvironment(from: ["LANG": "C"])
        check("defaultEnvironment upgrades C locale to UTF-8", cLocaleEnv["LANG"] == "en_US.UTF-8")
        let explicitEnv = ExtensionBootConfig.defaultEnvironment(from: ["LC_ALL": "fr_FR.UTF-8"])
        check("defaultEnvironment keeps explicit LC_ALL", explicitEnv["LC_ALL"] == "fr_FR.UTF-8" && explicitEnv["LANG"] == nil)

        let (runtime, _, recorder) = makeRuntime()
        try? await runtime.boot(
            config: .current(supportDirectory: FileManager.default.temporaryDirectory))
        let command = """
            "use strict";
            const { Detail } = require("@raycast/api");
            const React = require("react");
            const { spawn } = require("child_process");
            module.exports.default = function Command() {
              const [state, setState] = React.useState("pending");
              React.useEffect(() => {
                const child = spawn("/bin/sh", ["-c", "read -r pw; printf '%s|%s' \\"$pw\\" \\"$LANG\\""]);
                const chunks = [];
                child.stdin.write("p@ss\\n");
                child.stdin.end();
                child.stdout.on("data", (chunk) => chunks.push(chunk));
                let out = "";
                let ended = false;
                let exited = false;
                const finish = (code) => {
                  if (ended && exited) setState(code + ":" + out);
                };
                child.stdout.on("end", () => {
                  out = chunks.join("").toString();
                  ended = true;
                  finish(child.exitCode);
                });
                child.on("exit", (code) => {
                  exited = true;
                  finish(code);
                });
              }, []);
              return React.createElement(Detail, { markdown: state });
            };
            """
        await runtime.start(
            session: "sSpawnLocale", code: command, file: URL(fileURLWithPath: "/tmp/spawn-locale.js"),
            mode: .view, context: launchContext())
        await settle(until: {
            (recorder.trees.last?.activeRoot?.string("markdown") ?? "").hasPrefix("0:p@ss|")
        })
        let result = recorder.trees.last?.activeRoot?.string("markdown") ?? ""
        check(
            "spawn without env gets UTF-8 LANG and stdin line",
            result.contains("0:p@ss|") && result.uppercased().contains("UTF-8"),
            result)
        await runtime.stop(session: "sSpawnLocale")
    }

    @MainActor
    static func childProcessAfterShutdownRebootChecks() async {
        let (runtime, _, recorder) = makeRuntime()
        let config = ExtensionBootConfig.current(
            supportDirectory: FileManager.default.temporaryDirectory)
        try? await runtime.boot(config: config)
        let command = #"""
            "use strict";
            const { Detail } = require("@raycast/api");
            const React = require("react");
            const { promisify } = require("util");
            const { execFile, execSync } = require("child_process");
            const execFileAsync = promisify(execFile);
            module.exports.default = function Command() {
              const [state, setState] = React.useState("pending");
              React.useEffect(() => {
                (async () => {
                  const { stdout } = await execFileAsync("/bin/echo", ["ok", []]);
                  const syncOut = execSync("/bin/echo sync", { encoding: "utf8" });
                  setState(stdout.trim() + "|" + syncOut.trim());
                })().catch((error) => setState("err:" + (error.code || "") + ":" + error.message));
              }, []);
              return React.createElement(Detail, { markdown: state });
            };
            """#
        await runtime.start(
            session: "sReboot1", code: command,
            file: URL(fileURLWithPath: "/tmp/reboot-proc.js"), mode: .view, context: launchContext())
        await settle(until: {
            guard let markdown = recorder.trees.last?.activeRoot?.string("markdown") else {
                return !recorder.failures.isEmpty
            }
            return markdown != "pending"
        })
        let firstResult = recorder.trees.last?.activeRoot?.string("markdown")
            ?? recorder.failures.first ?? "no tree"
        check("child_process succeeds on initial boot", firstResult == "ok|sync", firstResult)

        await runtime.stop(session: "sReboot1")
        runtime.shutdown()

        let rerunRecorder = Recorder()
        runtime.setDelegate(rerunRecorder)
        try? await runtime.boot(config: config)
        await runtime.start(
            session: "sReboot2", code: command,
            file: URL(fileURLWithPath: "/tmp/reboot-proc.js"), mode: .view, context: launchContext())
        await settle(until: {
            guard let markdown = rerunRecorder.trees.last?.activeRoot?.string("markdown") else {
                return !rerunRecorder.failures.isEmpty
            }
            return markdown != "pending"
        })
        let secondResult = rerunRecorder.trees.last?.activeRoot?.string("markdown")
            ?? rerunRecorder.failures.first ?? "no tree"
        check(
            "child_process succeeds after shutdown() and reboot on same runtime",
            secondResult == "ok|sync",
            secondResult)
        await runtime.stop(session: "sReboot2")
        runtime.shutdown()
    }

    /// `zlib` is the one node shim with no JS-side implementation to lean on.
    static func zlibChecks() {
        let payload = Data(String(repeating: "szcast extensions ", count: 64).utf8)
        do {
            check("gzip round-trips", try Zlib.gunzip(Zlib.gzip(payload)) == payload)
            check("zlib round-trips", try Zlib.inflate(Zlib.deflate(payload)) == payload)
            check("raw deflate round-trips", try Zlib.inflateRaw(Zlib.deflateRaw(payload)) == payload)
            check("gzip actually compresses", try Zlib.gzip(payload).count < payload.count)
        } catch {
            check("zlib round-trips", false, error.localizedDescription)
        }
        // Known-answer checks so a framing bug can't hide behind a self-consistent round-trip.
        check("crc32", Zlib.crc32(Data("123456789".utf8)) == 0xCBF4_3926)
        check("adler32", Zlib.adler32(Data("123456789".utf8)) == 0x091E_01DE)
    }

    // MARK: - Batch 6.1 Surface Matrix Cases

    private struct SurfaceCase: Equatable {
        let id: String
        let mode: String
        let inputEvents: [String]
        let expectedRenders: [String]
        let focusID: String
        let terminal: String
        let effectCount: Int
    }

    private static func semanticRenderSummary(_ tree: RenderTree, query: String = "") -> String {
        let screen = ExtensionScreen(tree: tree, query: query)
        switch screen.kind {
        case .list:
            let titles = screen.items.compactMap { $0.node.string("title") }.joined(separator: ",")
            return "List:[\(titles)]"
        case .detail:
            return "Detail:\(screen.root?.string("markdown") ?? "")"
        case .form:
            let fields = screen.fields.map { node in
                let id = node.string("id") ?? ""
                let val = node.string("value") ?? ""
                let err = node.string("error") ?? "none"
                return "\(id)=\(val)#\(err)"
            }.joined(separator: ",")
            return "Form:[\(fields)]"
        case .grid:
            return "Grid:\(screen.items.count)"
        case .unsupported(let name):
            return "Unsupported:\(name)"
        }
    }

    @MainActor
    static func surfaceMatrixChecks() async {
        await surfaceListFilterAndSelectCase()
        await surfaceDetailPushPopCase()
        await surfaceFormValidationCase()
        await surfaceNoViewCase()
        await surfaceAccessoryFilterCase()
        await surfaceMenuRefreshCase()
        await surfaceUnsupportedCase()
    }

    @MainActor
    private static func surfaceListFilterAndSelectCase() async {
        let (runtime, host, recorder) = makeRuntime()
        defer { runtime.shutdown() }
        try? await runtime.boot(
            config: .current(supportDirectory: FileManager.default.temporaryDirectory))
        let code = #"""
            const React = require("react");
            const { List, ActionPanel, Action, showHUD } = require("@raycast/api");
            const h = React.createElement;
            module.exports.default = () => h(List, { onSelectionChange: () => {} },
              h(List.Item, {
                id: "a", title: "A",
                actions: h(ActionPanel, null, h(Action, { title: "Run A", onAction: () => showHUD("launched:A") }))
              }),
              h(List.Item, {
                id: "b", title: "B",
                actions: h(ActionPanel, null, h(Action, { title: "Run B", onAction: () => showHUD("launched:B") }))
              })
            );
            """#
        await runtime.start(
            session: "sc-list", code: code, file: URL(fileURLWithPath: "/tmp/sc-list.js"),
            mode: .view, context: launchContext())
        await settle(until: { !recorder.trees.isEmpty })
        guard let tree = recorder.trees.last else {
            check("list surface case renders", false)
            return
        }
        let initialScreen = ExtensionScreen(tree: tree, query: "")
        let selectedBeforeFilter = initialScreen.selectionChange(at: 1)?.itemID
        let filteredScreen = ExtensionScreen(tree: tree, query: "B")
        let selectedAfterFilter = filteredScreen.selectionChange(at: 0)?.itemID
        let semantic = [
            semanticRenderSummary(tree, query: ""),
            semanticRenderSummary(tree, query: "B"),
        ]
        check(
            "list [A,B] select B then filter to B keeps B with zero launches",
            selectedBeforeFilter == "b" && selectedAfterFilter == "b" && host.huds.isEmpty)

        if let handler = ExtensionScreen.actions(in: filteredScreen.actionPanel(forItemAt: 0)).first?.handler {
            await runtime.dispatch(session: "sc-list", handler: handler, payload: "[]")
            await settle(until: { !host.huds.isEmpty })
        }
        let expectedCase = SurfaceCase(
            id: "list-select-b-then-filter-b",
            mode: "view:list",
            inputEvents: ["select:b", "filter:B", "activate:b"],
            expectedRenders: ["List:[A,B]", "List:[B]"],
            focusID: "b",
            terminal: "launched:B",
            effectCount: host.huds.count)
        check("list SurfaceCase semantic renders match", semantic == expectedCase.expectedRenders)
        check("list SurfaceCase raw renders tracked", recorder.trees.count >= 1)
        check("list SurfaceCase triggers one launch only after action", host.huds == ["launched:B"])
        await runtime.stop(session: "sc-list")
    }

    @MainActor
    private static func surfaceDetailPushPopCase() async {
        let (runtime, host, recorder) = makeRuntime()
        defer { runtime.shutdown() }
        try? await runtime.boot(
            config: .current(supportDirectory: FileManager.default.temporaryDirectory))
        let code = #"""
            const React = require("react");
            const { List, Detail, ActionPanel, Action, useNavigation } = require("@raycast/api");
            const h = React.createElement;
            module.exports.default = () => {
              const { push } = useNavigation();
              return h(List, { onSelectionChange: () => {} },
                h(List.Item, { id: "alpha", title: "Alpha" }),
                h(List.Item, {
                  id: "beta", title: "Beta",
                  actions: h(ActionPanel, null,
                    h(Action, { title: "Inspect", onAction: () => push(h(Detail, { markdown: "Body" })) }))
                })
              );
            };
            """#
        await runtime.start(
            session: "sc-nav", code: code, file: URL(fileURLWithPath: "/tmp/sc-nav.js"),
            mode: .view, context: launchContext())
        await settle(until: { !recorder.trees.isEmpty })
        guard let rootTree = recorder.trees.last else {
            check("detail push/pop root renders", false)
            return
        }
        let parentScreen = ExtensionScreen(tree: rootTree, query: "")
        guard let pushHandler = ExtensionScreen.actions(in: parentScreen.actionPanel(forItemAt: 1)).first?.handler else {
            check("detail push action exists", false)
            return
        }
        var search = ExtensionSearchState()
        let prior = ExtensionSearchState.Screen(query: "", selection: 1)
        var semantic = [semanticRenderSummary(rootTree)]
        await runtime.dispatch(session: "sc-nav", handler: pushHandler, payload: "[]")
        await settle(until: { recorder.trees.last?.depth == 2 })
        guard let detailTree = recorder.trees.last,
            let pushed = search.navigate(to: detailTree.depth, current: prior)
        else {
            check("detail push updates depth", false)
            return
        }
        semantic.append(semanticRenderSummary(detailTree))
        let poppedOK = await runtime.popNavigation(session: "sc-nav")
        await settle(until: { recorder.trees.last?.depth == 1 })
        guard let poppedTree = recorder.trees.last else {
            check("detail pop restores root tree", false)
            return
        }
        semantic.append(semanticRenderSummary(poppedTree))
        let restored = search.navigate(to: poppedTree.depth, current: pushed)
        let focusID = ExtensionScreen(tree: poppedTree, query: restored?.query ?? "")
            .selectionChange(at: restored?.selection ?? -1)?.itemID ?? ""
        let expectedCase = SurfaceCase(
            id: "detail-push-pop-restores-focus",
            mode: "view:detail",
            inputEvents: ["select:beta", "push:Detail", "pop"],
            expectedRenders: ["List:[Alpha,Beta]", "Detail:Body", "List:[Alpha,Beta]"],
            focusID: focusID,
            terminal: "popped",
            effectCount: host.calls.count)
        check("detail push/pop SurfaceCase renders match", semantic == expectedCase.expectedRenders)
        check("detail pop restores prior selection and focusID", poppedOK && restored == prior && focusID == "beta")
        check("detail push/pop produces zero host effects", expectedCase.effectCount == 0)
        await runtime.stop(session: "sc-nav")
    }

    @MainActor
    private static func surfaceFormValidationCase() async {
        let (runtime, host, recorder) = makeRuntime()
        defer { runtime.shutdown() }
        try? await runtime.boot(
            config: .current(supportDirectory: FileManager.default.temporaryDirectory))
        let code = #"""
            const React = require("react");
            const { Form, ActionPanel, Action, showHUD } = require("@raycast/api");
            const h = React.createElement;
            module.exports.default = () => {
              const [error, setError] = React.useState(undefined);
              return h(Form, {
                actions: h(ActionPanel, null,
                  h(Action.SubmitForm, {
                    title: "Submit",
                    onSubmit: async (values) => {
                      if (!values.name || !values.name.trim()) {
                        setError("Required");
                        return;
                      }
                      setError(undefined);
                      await showHUD("submitted:" + values.name.trim());
                    }
                  }))
              },
                h(Form.TextField, { id: "name", title: "Name", error })
              );
            };
            """#
        await runtime.start(
            session: "sc-form", code: code, file: URL(fileURLWithPath: "/tmp/sc-form.js"),
            mode: .view, context: launchContext())
        await settle(until: { recorder.trees.last?.activeRoot?.children.first != nil })

        func fieldNode() -> RenderNode? { recorder.trees.last?.activeRoot?.children.first }
        func submitHandler() -> String? {
            recorder.trees.last?.activeRoot?.firstDescendant(ofType: "Action")?.handler("onAction")
        }

        if let change = fieldNode()?.handler("onSzcastChange") {
            await runtime.dispatch(
                session: "sc-form", handler: change, payload: ExtensionRuntime.jsonString(from: ["   "]))
            await settle(until: { fieldNode()?.string("value") == "   " })
        }
        if let submit = submitHandler() {
            await runtime.dispatch(session: "sc-form", handler: submit, payload: "[]")
            await settle(until: { fieldNode()?.string("error") == "Required" })
        }
        let invalidSummary = recorder.trees.last.map { semanticRenderSummary($0) } ?? ""
        check(
            "invalid form retains typed value and submits zero times",
            fieldNode()?.string("value") == "   " && fieldNode()?.string("error") == "Required"
                && host.huds.isEmpty)

        if let change = fieldNode()?.handler("onSzcastChange") {
            await runtime.dispatch(
                session: "sc-form", handler: change, payload: ExtensionRuntime.jsonString(from: ["Ada"]))
            await settle(until: { fieldNode()?.string("value") == "Ada" })
        }
        if let submit = submitHandler() {
            await runtime.dispatch(session: "sc-form", handler: submit, payload: "[]")
            await settle(until: { host.huds == ["submitted:Ada"] && fieldNode()?.string("error") == nil })
        }
        let validSummary = recorder.trees.last.map { semanticRenderSummary($0) } ?? ""
        let expectedCase = SurfaceCase(
            id: "form-invalid-retain-valid-submit",
            mode: "view:form",
            inputEvents: ["edit:   ", "submit(invalid)", "edit:Ada", "submit(valid)"],
            expectedRenders: ["Form:[name=   #Required]", "Form:[name=Ada#none]"],
            focusID: "name",
            terminal: "submitted:Ada",
            effectCount: host.calls.count)
        check(
            "valid form correction submits once",
            [invalidSummary, validSummary] == expectedCase.expectedRenders
                && host.huds == ["submitted:Ada"] && expectedCase.effectCount == 1)
        await runtime.stop(session: "sc-form")
    }

    @MainActor
    private static func surfaceNoViewCase() async {
        let (runtime, host, recorder) = makeRuntime()
        defer { runtime.shutdown() }
        try? await runtime.boot(
            config: .current(supportDirectory: FileManager.default.temporaryDirectory))
        let code = #"""
            const { showHUD } = require("@raycast/api");
            module.exports.default = async () => { await showHUD("headless-ok"); };
            """#
        await runtime.start(
            session: "sc-noview", code: code, file: URL(fileURLWithPath: "/tmp/sc-noview.js"),
            mode: .noView, context: launchContext(mode: .noView))
        await settle(until: { recorder.finished || !recorder.failures.isEmpty })
        let popIgnored = await runtime.popNavigation(session: "sc-noview")
        let noViewCase = SurfaceCase(
            id: "no-view-finish-single-terminal-zero-windows",
            mode: "no-view",
            inputEvents: ["launch"],
            expectedRenders: [],
            focusID: "none",
            terminal: recorder.finished ? "finished" : "incomplete",
            effectCount: host.huds.count)
        check(
            "no-view finishes once with zero renders and one effect",
            recorder.trees.isEmpty && recorder.failures.isEmpty && !popIgnored
                && noViewCase.terminal == "finished" && noViewCase.effectCount == 1)
        await runtime.stop(session: "sc-noview")
    }

    @MainActor
    private static func surfaceAccessoryFilterCase() async {
        let (runtime, host, recorder) = makeRuntime()
        defer { runtime.shutdown() }
        try? await runtime.boot(
            config: .current(supportDirectory: FileManager.default.temporaryDirectory))
        let code = #"""
            const React = require("react");
            const { List } = require("@raycast/api");
            const h = React.createElement;
            module.exports.default = () => {
              const [filter, setFilter] = React.useState(null);
              const items = filter === "open" ? ["One"] : filter === "all" ? ["One", "Two"] : [];
              return h(List, {
                searchBarAccessory: h(List.Dropdown, { defaultValue: "all", onChange: setFilter },
                  h(List.Dropdown.Item, { title: "All", value: "all" }),
                  h(List.Dropdown.Item, { title: "Open", value: "open" })
                )
              }, ...items.map(title => h(List.Item, { key: title, title })));
            };
            """#
        await runtime.start(
            session: "sc-acc", code: code, file: URL(fileURLWithPath: "/tmp/sc-acc.js"),
            mode: .view, context: launchContext())
        await settle(until: { !recorder.trees.isEmpty })
        guard let initialTree = recorder.trees.last,
            let accessory = ExtensionSearchAccessory(node: initialTree.activeRoot?.node("searchBarAccessory")),
            let handler = accessory.onChange
        else {
            check("accessory surface fixture exposes onChange", false)
            return
        }
        await runtime.dispatch(
            session: "sc-acc", handler: handler, payload: ExtensionRuntime.jsonString(from: ["all"]))
        await settle(until: { ExtensionScreen(tree: recorder.trees.last!, query: "").items.count == 2 })
        let allRender = recorder.trees.last.map { semanticRenderSummary($0) } ?? ""

        let nextHandler = ExtensionSearchAccessory(
            node: recorder.trees.last?.activeRoot?.node("searchBarAccessory"))?.onChange ?? handler
        await runtime.dispatch(
            session: "sc-acc", handler: nextHandler, payload: ExtensionRuntime.jsonString(from: ["open"]))
        await settle(until: { ExtensionScreen(tree: recorder.trees.last!, query: "").items.count == 1 })
        let openRender = recorder.trees.last.map { semanticRenderSummary($0) } ?? ""

        let accessoryCase = SurfaceCase(
            id: "accessory-change-current-filter-only",
            mode: "view:list-accessory",
            inputEvents: ["seed:all", "select:open"],
            expectedRenders: ["List:[One,Two]", "List:[One]"],
            focusID: "searchBarAccessory",
            terminal: "filtered",
            effectCount: host.calls.count)
        check("accessory SurfaceCase updates current filter only", [allRender, openRender] == accessoryCase.expectedRenders)
        check("accessory change causes zero launches or host calls", accessoryCase.effectCount == 0)
        await runtime.stop(session: "sc-acc")
    }

    @MainActor
    private static func surfaceMenuRefreshCase() async {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("szcast-sc-menu-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let storage = ExtensionStorage(directory: dir.appendingPathComponent("storage"))
        let metadata = ExtensionCommandMetadataStore(fileURL: dir.appendingPathComponent("commands.json"))
        let code = #"""
            const React = require("react");
            const { MenuBarExtra, environment } = require("@raycast/api");
            module.exports.default = () => React.createElement(MenuBarExtra, {
              title: environment.launchType === "background" ? "bg" : "fg"
            }, React.createElement(MenuBarExtra.Item, { title: "Status" }));
            """#
        let extDir = dir.appendingPathComponent("mb")
        try? FileManager.default.createDirectory(at: extDir, withIntermediateDirectories: true)
        try? Data(code.utf8).write(to: extDir.appendingPathComponent("bar.js"))
        let manifest = ExtensionManifest(json: [
            "name": "mb",
            "commands": [["name": "bar", "title": "Bar", "mode": "menu-bar", "interval": "10m"]],
        ])!
        let owner = InstalledExtension(manifest: manifest, directory: extDir)
        var hosts: [MenuHost] = []
        var foregroundErrors: [String] = []
        let manager = ExtensionMenuBarManager(
            storage: storage, commandMetadata: metadata,
            supportDirectory: dir.appendingPathComponent("support"), showsStatusItems: false,
            makeExecution: { ext, _, type in
                let host = MenuHost(name: ext.manifest.name, storage: storage)
                host.isInteractive = type == .userInitiated
                hosts.append(host)
                return .init(
                    runtime: ExtensionRuntime(hostAPI: host, runtimeURL: runtimeURL()),
                    stop: {}, enableInteraction: { host.isInteractive = true })
            },
            onError: { msg, _, _ in foregroundErrors.append(msg) })
        defer { manager.stop() }
        manager.synchronize([owner])
        metadata.setMenuBarEnabled(true, extension: "mb", command: "bar")
        manager.run(owner, command: owner.manifest.commands[0], type: .background)
        await settle(until: {
            !manager.isRunning
                && metadata.metadata(extension: "mb", command: "bar").menuBarSnapshot?.title == "bg"
        })
        let snapTitle = metadata.metadata(extension: "mb", command: "bar").menuBarSnapshot?.title ?? ""
        let menuCase = SurfaceCase(
            id: "menu-bar-refresh-no-foreground",
            mode: "menu-bar",
            inputEvents: ["backgroundRefresh"],
            expectedRenders: ["MenuBarExtra:bg"],
            focusID: "none",
            terminal: "unloaded",
            effectCount: foregroundErrors.count)
        check(
            "menu-bar background refresh renders snapshot with zero foreground activation",
            snapTitle == "bg" && hosts.last?.isInteractive == false
                && !manager.isRunning && menuCase.effectCount == 0)
    }

    @MainActor
    private static func surfaceUnsupportedCase() async {
        let (runtime, host, recorder) = makeRuntime()
        defer { runtime.shutdown() }
        try? await runtime.boot(
            config: .current(supportDirectory: FileManager.default.temporaryDirectory))
        let code = #"""
            const React = require("react");
            const {
              Detail, AI, BrowserExtension, WindowManagement, getFrontmostBrowserTab, environment,
            } = require("@raycast/api");
            module.exports.default = () => {
              const [report, setReport] = React.useState("pending");
              React.useEffect(() => {
                (async () => {
                  const results = [];
                  for (const [label, fn] of [
                    ["AI", () => AI.ask("hi")],
                    ["Browser", () => BrowserExtension.getTabs()],
                    ["Window", () => WindowManagement.getActiveWindow()],
                    ["Tab", () => getFrontmostBrowserTab()],
                  ]) {
                    try { await fn(); results.push(label + ":ok"); }
                    catch (e) { results.push(label + ":" + (e.message.includes("not supported") ? "unsupported" : e.message)); }
                  }
                  results.push("canAccess=" + String(environment.canAccess("AI")));
                  setReport(results.join("|"));
                })();
              }, []);
              return React.createElement(Detail, { markdown: report });
            };
            """#
        await runtime.start(
            session: "sc-unsup", code: code, file: URL(fileURLWithPath: "/tmp/sc-unsup.js"),
            mode: .view, context: launchContext())
        await settle(until: {
            (recorder.trees.last?.activeRoot?.string("markdown") ?? "").contains("canAccess=")
        })
        let markdown = recorder.trees.last?.activeRoot?.string("markdown") ?? ""
        let expected = "AI:unsupported|Browser:unsupported|Window:unsupported|Tab:unsupported|canAccess=false"
        let unsupportedCase = SurfaceCase(
            id: "unsupported-operations-explicit-zero-effects",
            mode: "view:unsupported",
            inputEvents: ["AI.ask", "BrowserExtension.getTabs", "WindowManagement", "getFrontmostBrowserTab"],
            expectedRenders: ["Detail:\(expected)"],
            focusID: "none",
            terminal: "rejected",
            effectCount: host.calls.count)
        check("unsupported APIs return explicit unsupported errors with zero effects", markdown == expected)
        check("unsupported SurfaceCase has zero host calls", unsupportedCase.effectCount == 0)
        let menuRootJSON = """
            {"children":[{"id":1,"type":"__screen","props":{"active":true},"children":[
              {"id":2,"type":"MenuBarExtra","props":{},"children":[]}]}]}
            """
        if let menuRoot = RenderTree(json: menuRootJSON) {
            check(
                "unsupported root component resolves to .unsupported",
                semanticRenderSummary(menuRoot) == "Unsupported:MenuBarExtra")
        }
        await runtime.stop(session: "sc-unsup")
    }

    @MainActor
    static func schedulingAndBudgetChecks() async {
        // 1. ExtensionManager wake-after-100-intervals + foreground priority + immediate refreshNow refusal
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("szcast-ext-budget-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let extDir = dir.appendingPathComponent("extensions/wake-demo", isDirectory: true)
        try? FileManager.default.createDirectory(at: extDir, withIntermediateDirectories: true)

        let bgCode = #"""
            const { LocalStorage } = require("@raycast/api");
            module.exports.default = async () => {
              const count = Number((await LocalStorage.getItem("runs")) || "0") + 1;
              await LocalStorage.setItem("runs", String(count));
            };
            """#
        let viewCode = #"""
            const React = require("react");
            const { Detail } = require("@raycast/api");
            module.exports.default = () => React.createElement(Detail, { markdown: "FG" });
            """#
        try? Data(bgCode.utf8).write(to: extDir.appendingPathComponent("alpha.js"))
        try? Data(bgCode.utf8).write(to: extDir.appendingPathComponent("beta.js"))
        try? Data(viewCode.utf8).write(to: extDir.appendingPathComponent("view.js"))

        guard let manifest = ExtensionManifest(json: [
            "name": "wake-demo",
            "title": "Wake Demo",
            "commands": [
                ["name": "alpha", "title": "Alpha", "mode": "no-view", "interval": "1m"],
                ["name": "beta", "title": "Beta", "mode": "no-view", "interval": "1m"],
                ["name": "view", "title": "View", "mode": "view"]
            ]
        ]) else {
            check("budget scheduling manifest parses", false)
            return
        }
        let owner = InstalledExtension(manifest: manifest, directory: extDir)
        let alphaCmd = owner.manifest.commands[0]
        let betaCmd = owner.manifest.commands[1]
        let viewCmd = owner.manifest.commands[2]

        final class BudgetBundleProbe: @unchecked Sendable {
            private let lock = NSLock()
            private var bgLoadsCount = 0
            private var holdAlpha = false
            private var failAlpha = false
            private var gate: CheckedContinuation<String, Never>?

            var bgLoads: Int { lock.withLock { bgLoadsCount } }
            var hasGate: Bool { lock.withLock { gate != nil } }

            func setHoldAlpha(_ hold: Bool) {
                lock.withLock { holdAlpha = hold }
            }

            func setForceFailAlpha(_ fail: Bool) {
                lock.withLock { failAlpha = fail }
            }

            func releaseGate(code: String) {
                let continuation = lock.withLock { () -> CheckedContinuation<String, Never>? in
                    let current = gate
                    gate = nil
                    return current
                }
                continuation?.resume(returning: code)
            }

            func load(_ url: URL) async -> String {
                let (shouldHold, shouldFail) = lock.withLock { () -> (Bool, Bool) in
                    guard url.lastPathComponent == "alpha.js" || url.lastPathComponent == "beta.js" else {
                        return (false, false)
                    }
                    bgLoadsCount += 1
                    let isAlpha = url.lastPathComponent == "alpha.js"
                    return (holdAlpha && isAlpha, failAlpha && isAlpha)
                }
                if shouldFail {
                    return "module.exports.default = async () => { throw new Error('forced-bg-failure'); };"
                }
                if shouldHold {
                    return await withCheckedContinuation { continuation in
                        lock.withLock { gate = continuation }
                    }
                }
                return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            }
        }

        var fakeNow = Date(timeIntervalSince1970: 1_760_100_000)
        let probe = BudgetBundleProbe()
        let manager = ExtensionManager(
            clipboardStore: ClipboardStore(),
            runtimeURL: runtimeURL(),
            storageDirectory: dir.appendingPathComponent("storage"),
            commandMetadataFile: dir.appendingPathComponent("commands.json"),
            storeVersionsFile: dir.appendingPathComponent("versions.json"),
            supportDirectory: dir.appendingPathComponent("support"),
            catalogScanner: { [owner] },
            bundleLoader: { url in await probe.load(url) },
            now: { fakeNow },
            backgroundTimeoutOverride: 1.0)
        let appIndex = AppIndex()
        let coordinator = ExtensionCoordinator()
        manager.start(appIndex: appIndex, coordinator: coordinator)
        manager.onBackgroundConsent = { _, _, _ in true }
        await manager.setEnabled(true)

        await manager.run(owner, command: alphaCmd)
        await settle(until: {
            manager.running == nil && !manager.hasActiveForegroundSession && !manager.isDrainingSession
        })
        await manager.run(owner, command: betaCmd)
        await settle(until: {
            manager.running == nil && !manager.hasActiveForegroundSession && !manager.isDrainingSession
        })
        let baselineLoads = probe.bgLoads
        check("baseline grants run each command once (\(baselineLoads))", baselineLoads == 2)

        // Wake after 100 intervals (6,000s): at most 1 due run per eligible command, no backlog.
        fakeNow = fakeNow.addingTimeInterval(6_000)
        await manager.runDueBackgroundCommands()
        await settle(until: { !manager.hasActiveBackgroundSession && !manager.isDrainingSession })
        let loadsAfterWake = probe.bgLoads - baselineLoads
        check("wake after 100 intervals runs each due command once (\(loadsAfterWake))", loadsAfterWake == 2)
        let nextDelay = manager.nextBackgroundDelay()
        check(
            "post-wake nextBackgroundDelay respects minute floor and heartbeat (\(nextDelay))",
            nextDelay >= ExtensionRefreshPolicy.minimumInterval
                && nextDelay <= ExtensionRefreshPolicy.idleHeartbeat)

        // Foreground wins: running foreground blocks due background work and refuses refreshNow immediately.
        await manager.run(owner, command: viewCmd)
        await settle(until: {
            if case .rendered = manager.state { return true }
            return false
        })
        fakeNow = fakeNow.addingTimeInterval(6_000)
        await manager.runDueBackgroundCommands()
        check(
            "foreground active session prevents due background runs",
            probe.bgLoads - baselineLoads == 2)
        let alphaEntry = AppEntry(
            id: ExtensionCommandRef(extensionName: "wake-demo", commandName: "alpha").entryID,
            name: "Alpha",
            url: extDir.appendingPathComponent("alpha.js"),
            bundleID: nil,
            kind: .extensionCommand,
            subtitle: nil,
            backgroundRefresh: nil,
            keywords: [],
            iconOverride: nil,
            ownerName: "Wake Demo",
            installedAt: nil,
            acceptsArguments: false)
        let betaEntry = AppEntry(
            id: ExtensionCommandRef(extensionName: "wake-demo", commandName: "beta").entryID,
            name: "Beta",
            url: extDir.appendingPathComponent("beta.js"),
            bundleID: nil,
            kind: .extensionCommand,
            subtitle: nil,
            backgroundRefresh: nil,
            keywords: [],
            iconOverride: nil,
            ownerName: "Wake Demo",
            installedAt: nil,
            acceptsArguments: false)
        manager.refreshNow(alphaEntry)
        check(
            "busy foreground refuses refreshNow immediately without queueing",
            manager.lastRefreshRefusalForTesting != nil && manager.pendingRefreshNowCount == 0)
        await manager.stop()
        await settle(until: { !manager.isDrainingSession })

        // Busy manual refresh refuses a second concurrent refreshNow immediately without queueing.
        probe.setHoldAlpha(true)
        manager.refreshNow(alphaEntry)
        await settle(until: { probe.hasGate })
        manager.refreshNow(betaEntry)
        check(
            "busy manual refresh refuses concurrent refreshNow without queueing second task",
            manager.lastRefreshRefusalForTesting != nil && manager.pendingRefreshNowCount == 1)
        probe.setHoldAlpha(false)
        probe.releaseGate(code: bgCode)
        await settle(until: { manager.pendingRefreshNowCount == 0 && !manager.hasActiveBackgroundSession })

        // End-to-end failure backoff and grant revocation under injected `now` clock.
        manager.setBackgroundEnabled(false, extension: "wake-demo", command: "beta")
        let beforeFailureBackoff = probe.bgLoads
        probe.setForceFailAlpha(true)
        fakeNow = fakeNow.addingTimeInterval(6_000)
        await manager.runDueBackgroundCommands()
        await settle(until: { !manager.hasActiveBackgroundSession && !manager.isDrainingSession })
        check(
            "failing background command runs once on due wake",
            probe.bgLoads - beforeFailureBackoff == 1)
        // Failure 1 -> 120s backoff + jitter: 90s later must NOT be due yet.
        fakeNow = fakeNow.addingTimeInterval(90)
        await manager.runDueBackgroundCommands()
        check(
            "failed command stays deferred before 2x backoff expires",
            probe.bgLoads - beforeFailureBackoff == 1)
        // Past 120s + 6s max jitter: runs a second time (failure 2 -> 240s + jitter).
        fakeNow = fakeNow.addingTimeInterval(60)
        await manager.runDueBackgroundCommands()
        await settle(until: { !manager.hasActiveBackgroundSession && !manager.isDrainingSession })
        check(
            "failed command retries once after 2x backoff elapses",
            probe.bgLoads - beforeFailureBackoff == 2)
        // Revoking grant blocks any future scheduled runs even after 100 intervals.
        probe.setForceFailAlpha(false)
        manager.setBackgroundEnabled(false, extension: "wake-demo", command: "alpha")
        fakeNow = fakeNow.addingTimeInterval(6_000)
        await manager.runDueBackgroundCommands()
        check(
            "revoked background grants prevent scheduled runs after wake",
            probe.bgLoads - beforeFailureBackoff == 2)

        await manager.setEnabled(false)

        // 2. ExtensionRuntime hard budget limits (L-1 / L / L+1) + release on all terminals
        let host = StubHost()
        let recorder = Recorder()
        let limits = ExtensionRuntime.Limits(
            maxTimers: 3, maxHostCalls: 3, maxRenderBytes: 600, maxQueuedRenders: 3)
        let budgetRuntime = ExtensionRuntime(hostAPI: host, runtimeURL: runtimeURL(), limits: limits)
        budgetRuntime.setDelegate(recorder)
        do {
            try await budgetRuntime.boot(config: .current(supportDirectory: dir))
        } catch {
            check("budget runtime boots", false, "\(error)")
            return
        }

        // Timers L-1 / L / L+1: 3 accepted, 4th rejected with unchanged timer count; completion releases to 0.
        let timerCode = #"""
            const React = require("react");
            const { Detail } = require("@raycast/api");
            module.exports.default = () => {
              React.useEffect(() => {
                setTimeout(() => {}, 150);
                setTimeout(() => {}, 150);
                setTimeout(() => {}, 150);
                setTimeout(() => {}, 150);
              }, []);
              return React.createElement(Detail, { markdown: "TIMERS" });
            };
            """#
        await budgetRuntime.start(
            session: "t-limit", code: timerCode, file: dir.appendingPathComponent("t-limit.js"),
            mode: .view, context: launchContext())
        await settle(50)
        let timerTelemetry = budgetRuntime.budgetTelemetry
        check(
            "timer budget enforces L=3 and refuses L+1 without growing count (\(timerTelemetry))",
            budgetRuntime.diagnosticsCounts.timers == 3
                && timerTelemetry.peakTimers == 3
                && timerTelemetry.rejectedTimers == 1)
        await settle(250)
        check(
            "fired timers release outstanding count back to zero",
            budgetRuntime.diagnosticsCounts.timers == 0)
        await budgetRuntime.stop(session: "t-limit")
        await budgetRuntime.shutdownAsync()

        // Host calls L-1 / L / L+1: 3 accepted, 4th rejected explicitly in JS; shutdown releases all.
        @MainActor
        final class BlockingHostAPI: ExtensionHostAPI {
            func perform(api: String, method: String, arguments: [RenderValue]) async throws -> String {
                try await Task.sleep(for: .seconds(60))
                return ""
            }

            func sessionEnded() {}
        }
        let heldHost = BlockingHostAPI()
        let heldRecorder = Recorder()
        let hostRuntime = ExtensionRuntime(
            hostAPI: heldHost, runtimeURL: runtimeURL(), limits: limits)
        hostRuntime.setDelegate(heldRecorder)
        try? await hostRuntime.boot(config: .current(supportDirectory: dir))
        let hostCode = #"""
            const { Clipboard, LocalStorage } = require("@raycast/api");
            module.exports.default = async () => {
              const p1 = Clipboard.readText();
              const p2 = Clipboard.readText();
              const p3 = Clipboard.readText();
              let rejected = false;
              try {
                await Clipboard.readText();
              } catch (err) {
                rejected = String(err.message || err).includes("limit");
              }
              await LocalStorage.setItem("rejected", rejected ? "yes" : "no");
              await Promise.allSettled([p1, p2, p3]);
            };
            """#
        await hostRuntime.start(
            session: "h-limit", code: hostCode, file: dir.appendingPathComponent("h-limit.js"),
            mode: .noView, context: launchContext(mode: .noView))
        await settle(100)
        let hostTelemetry = hostRuntime.budgetTelemetry
        check(
            "host-call budget accepts 3 and rejects 4th with unchanged count (\(hostTelemetry))",
            hostRuntime.diagnosticsCounts.hostCalls == 3
                && hostTelemetry.peakHostCalls == 3
                && hostTelemetry.rejectedHostCalls >= 1)
        await hostRuntime.shutdownAsync()
        check(
            "shutdown releases all host-call and render reservations",
            hostRuntime.diagnosticsCounts == (0, 0, 0) && hostRuntime.budgetTelemetry.queuedRenders == 0)

        // Render payload byte budget: exact L-1 / L / L+1 boundaries + queued render cap + failed decode release.
        func screenPayload(_ text: String) -> String {
            #"{"children":[{"id":1,"type":"__screen","props":{"active":true,"markdown":"\#(text)"},"children":[]}]}"#
        }
        let lMinus1Payload = screenPayload("a")
        let lPayload = screenPayload("ab")
        let lPlus1Payload = screenPayload("abc")
        let exactLimit = lPayload.utf8.count
        let byteLimits = ExtensionRuntime.Limits(
            maxTimers: 3, maxHostCalls: 3, maxRenderBytes: exactLimit, maxQueuedRenders: 8)
        let renderRuntime = ExtensionRuntime(
            hostAPI: StubHost(), runtimeURL: runtimeURL(), limits: byteLimits)
        let renderRecorder = Recorder()
        renderRuntime.setDelegate(renderRecorder)
        try? await renderRuntime.boot(config: .current(supportDirectory: dir))

        let byteBoundaryCode = """
            const lMinus1 = \(String(reflecting: lMinus1Payload));
            const lExact = \(String(reflecting: lPayload));
            const lPlus1 = \(String(reflecting: lPlus1Payload));
            globalThis.__szcastHost.render("r-bytes", lMinus1);
            globalThis.__szcastHost.render("r-bytes", lExact);
            globalThis.__szcastHost.render("r-bytes", lPlus1);
            module.exports.default = () => {};
            """
        await renderRuntime.start(
            session: "r-bytes", code: byteBoundaryCode,
            file: dir.appendingPathComponent("r-bytes.js"),
            mode: .noView, context: launchContext(mode: .noView))
        await settle(until: {
            renderRecorder.trees.count == 2
                && !renderRecorder.failures.isEmpty
                && renderRuntime.budgetTelemetry.queuedRenders == 0
        })
        check(
            "render payload accepts L-1/L and rejects L+1 without leaking queued count",
            renderRecorder.trees.count == 2
                && renderRuntime.budgetTelemetry.rejectedRenders == 1
                && renderRuntime.budgetTelemetry.queuedRenders == 0
                && renderRecorder.failures.contains(where: { $0.contains("byte limit") }))
        await renderRuntime.shutdownAsync()

        // Queued render budget (L=3 accepted, 4th rejected) + failed decode release.
        let queueLimits = ExtensionRuntime.Limits(
            maxTimers: 3, maxHostCalls: 3, maxRenderBytes: 4096, maxQueuedRenders: 3)
        let queueRuntime = ExtensionRuntime(
            hostAPI: StubHost(), runtimeURL: runtimeURL(), limits: queueLimits)
        let queueRecorder = Recorder()
        queueRuntime.setDelegate(queueRecorder)
        try? await queueRuntime.boot(config: .current(supportDirectory: dir))
        let queueBurstCode = """
            const payload = \(String(reflecting: lPayload));
            globalThis.__szcastHost.render("q-burst", payload);
            globalThis.__szcastHost.render("q-burst", payload);
            globalThis.__szcastHost.render("q-burst", payload);
            globalThis.__szcastHost.render("q-burst", payload);
            module.exports.default = () => {};
            """
        await queueRuntime.start(
            session: "q-burst", code: queueBurstCode,
            file: dir.appendingPathComponent("q-burst.js"),
            mode: .noView, context: launchContext(mode: .noView))
        await settle(until: {
            queueRecorder.trees.count == 3
                && !queueRecorder.failures.isEmpty
                && queueRuntime.budgetTelemetry.queuedRenders == 0
        })
        let badDecodeCode = """
            globalThis.__szcastHost.render("q-bad", "{invalid-json");
            module.exports.default = () => {};
            """
        await queueRuntime.start(
            session: "q-bad", code: badDecodeCode,
            file: dir.appendingPathComponent("q-bad.js"),
            mode: .noView, context: launchContext(mode: .noView))
        await settle(until: {
            queueRecorder.logs.contains(where: { $0.contains("Could not decode the render tree") })
                && queueRuntime.budgetTelemetry.queuedRenders == 0
        })
        let queueTelemetry = queueRuntime.budgetTelemetry
        check(
            "queued render limit accepts 3, refuses 4th, and releases on decode failure and completion",
            queueTelemetry.peakQueuedRenders == 3
                && queueTelemetry.rejectedQueuedRenders == 1
                && queueTelemetry.queuedRenders == 0
                && queueRecorder.failures.contains(where: { $0.contains("Queued render limit") })
                && queueRecorder.logs.contains(where: { $0.contains("Could not decode the render tree") }))
        await queueRuntime.shutdownAsync()
    }

    @MainActor
    static func compatibilityFixesAndDistributionChecks() async {
        // 1. Stable row keys across refresh preserve PaletteSnapshot selection even when node.ids shift.
        func listTree(alphaNodeID: Int, betaNodeID: Int, reversed: Bool) -> RenderTree {
            let alpha = RenderNode(
                id: alphaNodeID, type: "List.Item",
                props: ["id": .string("alpha"), "title": .string("Alpha")])
            let beta = RenderNode(
                id: betaNodeID, type: "List.Item",
                props: ["id": .string("beta"), "title": .string("Beta")])
            let list = RenderNode(
                id: 2, type: "List", props: [:],
                children: reversed ? [beta, alpha] : [alpha, beta])
            let screen = RenderNode(
                id: 1, type: "__screen", props: ["active": .bool(true)], children: [list])
            return RenderTree(screens: [screen])
        }
        let firstScreen = ExtensionScreen(tree: listTree(alphaNodeID: 10, betaNodeID: 11, reversed: false), query: "")
        let refreshedScreen = ExtensionScreen(
            tree: listTree(alphaNodeID: 40, betaNodeID: 41, reversed: true), query: "")
        check(
            "stable semantic ids survive refresh and reorder with new node.ids",
            firstScreen.items.map(\.id) == ["id:alpha", "id:beta"]
                && refreshedScreen.items.map(\.id) == ["id:beta", "id:alpha"])
        var tracker = PaletteSnapshotTracker()
        _ = tracker.reconcile(
            mode: "extension", query: "", filter: "",
            rowIDs: firstScreen.rows.map(\.id), currentSelection: 0, landingSelection: 0,
            forceLanding: true)
        tracker.noteSelection(index: 1)
        let afterReorder = tracker.reconcile(
            mode: "extension", query: "", filter: "",
            rowIDs: refreshedScreen.rows.map(\.id), currentSelection: 1, landingSelection: 0,
            forceLanding: false)
        check(
            "PaletteSnapshotTracker keeps selected row across reordered refresh",
            afterReorder.selectedRowID == "id:beta" && afterReorder.selectedIndex == 0)

        // Duplicate semantic ids must fall back to unique item:<node.id> keys.
        let dupA = RenderNode(id: 50, type: "List.Item", props: ["id": .string("dup"), "title": .string("A")])
        let dupB = RenderNode(id: 51, type: "List.Item", props: ["id": .string("dup"), "title": .string("B")])
        let dupTree = RenderTree(screens: [
            RenderNode(
                id: 1, type: "__screen", props: ["active": .bool(true)],
                children: [RenderNode(id: 2, type: "List", props: [:], children: [dupA, dupB])])
        ])
        let dupScreen = ExtensionScreen(tree: dupTree, query: "")
        check(
            "duplicate semantic ids fall back to unique node ids",
            dupScreen.items.map(\.id) == ["item:50", "item:51"])

        // 2. Form focus preservation across push/pop.
        var formSearch = ExtensionSearchState()
        let formBeforePush = ExtensionSearchState.Screen(query: "", selection: 2)
        let pushedDetail = formSearch.navigate(to: 2, current: formBeforePush)
        _ = formSearch.navigate(to: 1, current: pushedDetail ?? .init())
        let restoredField = formSearch.restoredLandingSelection(for: "", rowCount: 4)
        let focusedOnPop = ExtensionFormField.initialFocusIndex(
            initialFocus: restoredField, autoFocusedField: 0, itemCount: 4)
        let freshFocus = ExtensionFormField.initialFocusIndex(
            initialFocus: nil, autoFocusedField: 1, itemCount: 4)
        check(
            "form pop restores focused field instead of resetting to autoFocus",
            restoredField == 2 && focusedOnPop == 2 && freshFocus == 1)

        // 3. ExtensionManager accessory selection survives re-rendered nodeID changes at same depth.
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("szcast-ext-compat-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let extDir = dir.appendingPathComponent("extensions/compat-demo", isDirectory: true)
        try? FileManager.default.createDirectory(at: extDir, withIntermediateDirectories: true)
        let dropdownCode = #"""
            const React = require("react");
            const { List } = require("@raycast/api");
            const h = React.createElement;
            module.exports.default = () => {
              const [filter, setFilter] = React.useState("all");
              const [bump, setBump] = React.useState(0);
              return h(List, {
                searchBarAccessory: h(List.Dropdown, {
                  key: String(bump),
                  tooltip: "Filter",
                  defaultValue: "all",
                  onChange: (value) => { setFilter(value); setBump((n) => n + 1); }
                },
                  h(List.Dropdown.Item, { title: "All", value: "all" }),
                  h(List.Dropdown.Item, { title: "Open", value: "open" })
                )
              }, h(List.Item, { id: filter, title: "Active:" + filter }));
            };
            """#
        try? Data(dropdownCode.utf8).write(to: extDir.appendingPathComponent("view.js"))
        guard let manifest = ExtensionManifest(json: [
            "name": "compat-demo", "title": "Compat Demo",
            "commands": [["name": "view", "title": "View", "mode": "view"]]
        ]) else {
            check("compat manifest parses", false)
            return
        }
        let owner = InstalledExtension(manifest: manifest, directory: extDir)
        let manager = ExtensionManager(
            clipboardStore: ClipboardStore(),
            runtimeURL: runtimeURL(),
            storageDirectory: dir.appendingPathComponent("storage"),
            commandMetadataFile: dir.appendingPathComponent("commands.json"),
            storeVersionsFile: dir.appendingPathComponent("versions.json"),
            supportDirectory: dir.appendingPathComponent("support"),
            catalogScanner: { [owner] })
        manager.start(appIndex: AppIndex(), coordinator: ExtensionCoordinator())
        await manager.setEnabled(true)
        await manager.run(owner, command: owner.manifest.commands[0])
        await settle(until: {
            if case .rendered(let tree) = manager.state {
                return tree.activeRoot?.firstDescendant(ofType: "List.Item")?.string("title") == "Active:all"
            }
            return false
        })
        if case .rendered(let initialTree) = manager.state,
            let acc = ExtensionSearchAccessory(node: initialTree.activeRoot?.node("searchBarAccessory"))
        {
            let firstNodeID = acc.nodeID
            manager.chooseAccessorySelection(acc, value: "open")
            await settle(until: {
                if case .rendered(let tree) = manager.state {
                    return tree.activeRoot?.firstDescendant(ofType: "List.Item")?.string("title")
                        == "Active:open"
                }
                return false
            })
            if case .rendered(let updatedTree) = manager.state,
                let updatedAcc = ExtensionSearchAccessory(
                    node: updatedTree.activeRoot?.node("searchBarAccessory"))
            {
                check(
                    "accessory selection survives remounted dropdown nodeID change",
                    updatedAcc.nodeID != firstNodeID
                        && manager.accessorySelection(updatedAcc) == "open")
            } else {
                check("accessory remounted tree renders", false)
            }
        } else {
            check("accessory compat command renders", false)
        }
        await manager.stop()
        await manager.setEnabled(false)

        // 4. Cold vs warm first-render distribution and zero leaked runtime resources.
        let clock = ContinuousClock()
        let renderCode = #"""
            const React = require("react");
            const { Detail } = require("@raycast/api");
            module.exports.default = () => React.createElement(Detail, { markdown: "READY" });
            """#
        let renderFile = dir.appendingPathComponent("render-bench.js")
        var coldMs: [Double] = []
        for idx in 0..<15 {
            let (coldRuntime, _, coldRecorder) = makeRuntime()
            let t0 = clock.now
            try? await coldRuntime.boot(config: .current(supportDirectory: dir))
            await coldRuntime.start(
                session: "cold-\(idx)", code: renderCode, file: renderFile, mode: .view,
                context: launchContext())
            await settle(until: { !coldRecorder.trees.isEmpty })
            let elapsed = t0.duration(to: clock.now)
            let ms = Double(elapsed.components.seconds) * 1000.0
                + Double(elapsed.components.attoseconds) / 1e15
            coldMs.append(ms)
            await coldRuntime.stop(session: "cold-\(idx)")
            await coldRuntime.shutdownAsync()
            if coldRuntime.diagnosticsCounts != (0, 0, 0)
                || coldRuntime.budgetTelemetry.queuedRenders != 0
            {
                check("cold render cycle \(idx) leaks zero runtime resources", false)
            }
        }

        let (warmRuntime, _, warmRecorder) = makeRuntime()
        try? await warmRuntime.boot(config: .current(supportDirectory: dir))
        // Prime one warm start outside the sample.
        await warmRuntime.start(
            session: "warm-prime", code: renderCode, file: renderFile, mode: .view,
            context: launchContext())
        await settle(until: { !warmRecorder.trees.isEmpty })
        await warmRuntime.stop(session: "warm-prime")
        var warmMs: [Double] = []
        for idx in 0..<15 {
            let before = warmRecorder.trees.count
            let t0 = clock.now
            await warmRuntime.start(
                session: "warm-\(idx)", code: renderCode, file: renderFile, mode: .view,
                context: launchContext())
            await settle(until: { warmRecorder.trees.count > before })
            let elapsed = t0.duration(to: clock.now)
            let ms = Double(elapsed.components.seconds) * 1000.0
                + Double(elapsed.components.attoseconds) / 1e15
            warmMs.append(ms)
            await warmRuntime.stop(session: "warm-\(idx)")
        }
        await warmRuntime.shutdownAsync()
        let sortedCold = coldMs.sorted()
        let sortedWarm = warmMs.sorted()
        let coldMed = sortedCold[sortedCold.count / 2]
        let coldP95 = sortedCold[min(sortedCold.count - 1, Int(Double(sortedCold.count - 1) * 0.95))]
        let warmMed = sortedWarm[sortedWarm.count / 2]
        let warmP95 = sortedWarm[min(sortedWarm.count - 1, Int(Double(sortedWarm.count - 1) * 0.95))]
        print(
            String(
                format: "first-render cold med=%.2fms p95=%.2fms | warm med=%.2fms p95=%.2fms (n=15)",
                coldMed, coldP95, warmMed, warmP95))
        check(
            "cold and warm first-render samples complete with zero warm leaks",
            coldMs.count == 15 && warmMs.count == 15
                && warmRuntime.diagnosticsCounts == (0, 0, 0)
                && warmRuntime.budgetTelemetry.queuedRenders == 0)
    }

    // MARK: - Running a real extension

    @MainActor
    static func runInstalledExtension(directory: URL, command commandName: String?) async {
        guard let manifest = try? ExtensionManifest.load(directory: directory) else {
            print("Not an extension: \(directory.path)")
            exit(1)
        }
        let runnable = manifest.commands
        guard
            let target = commandName.flatMap({ name in runnable.first { $0.name == name } })
                ?? runnable.first
        else {
            print("No runnable command in \(manifest.title)")
            exit(1)
        }
        if target.mode == .menuBar, ProcessInfo.processInfo.environment["EXT_TEST_MENU_BAR"] != nil {
            await runInstalledMenuBar(
                InstalledExtension(manifest: manifest, directory: directory), command: target)
            exit(failures == 0 ? 0 : 1)
        }
        let bundle = directory.appendingPathComponent("\(target.name).js")
        guard let code = try? String(contentsOf: bundle, encoding: .utf8) else {
            print("Missing built bundle: \(bundle.path)")
            exit(1)
        }

        print("▶ \(manifest.title) — \(target.title) (\(target.mode.rawValue))")
        let (runtime, host, recorder) = makeRuntime()
        do {
            try await runtime.boot(config: .current(supportDirectory: FileManager.default.temporaryDirectory))
        } catch {
            print("boot failed: \(error.localizedDescription)")
            exit(1)
        }

        var preferences: [String: ExtensionPreferenceValue] = [:]
        for schema in manifest.preferences + target.preferences {
            preferences[schema.name] = schema.effectiveDefault
        }
        // `EXT_TEST_PREFS` stands in for Settings: many extensions have no manifest default.
        for (key, value) in environmentPreferences() { preferences[key] = value }
        let context = launchContext(
            extensionName: manifest.name, command: target.name, mode: target.mode,
            assets: directory.appendingPathComponent("assets").path, preferences: preferences,
            arguments: target.completeArguments(environmentArguments()))
        let settleMS = UInt64(
            ProcessInfo.processInfo.environment["EXT_TEST_SETTLE_MS"].flatMap(UInt64.init) ?? 1500)

        // `EXT_TEST_RERUN=1` runs, tears down and runs again: the works-once-then-hangs case.
        if ProcessInfo.processInfo.environment["EXT_TEST_RERUN"] != nil {
            await runtime.start(
                session: "r1", code: code, file: bundle, mode: target.mode, context: context)
            await settle(settleMS)
            print("run 1: \(recorder.trees.count) render(s), \(recorder.failures.count) failure(s)")
            await runtime.stop(session: "r1")
            runtime.shutdown()
            let first = recorder.trees.count
            try? await runtime.boot(
                config: .current(supportDirectory: FileManager.default.temporaryDirectory))
            print("→ tore down after \(first) render(s); re-running in a fresh context")
        }

        await runtime.start(
            session: "s1", code: code, file: bundle, mode: target.mode, context: context)
        await settle(settleMS)

        for failure in recorder.failures { print("✗ \(failure)") }
        if ProcessInfo.processInfo.environment["EXT_TEST_VERBOSE"] != nil {
            for line in recorder.logs { print("  \(line)") }
        }
        print(
            "\(recorder.trees.count) render(s); host calls: \(Set(host.calls).sorted().joined(separator: ", "))"
        )
        for toast in host.toasts { print("  toast: \(toast)") }
        for hud in host.huds { print("  hud: \(hud)") }
        if let tree = recorder.trees.last {
            let screen = ExtensionScreen(tree: tree, query: "")
            print("root: \(screen.kind)  rows: \(screen.rows.count)  fields: \(screen.fields.count)")
            for item in screen.items.prefix(12) {
                let node = item.node
                let accessories = node.array("accessories").count
                print(
                    "  • \(node.string("title") ?? "")"
                        + (node.string("subtitle").map { "  —  \($0)" } ?? "")
                        + (accessories > 0 ? "  [\(accessories) accessories]" : "")
                        + (node.node("actions") != nil ? "  ⌘K" : ""))
            }
            if case .detail = screen.kind {
                print("  markdown: \((screen.root?.string("markdown") ?? "").prefix(200))")
            }
        }
        await runtime.stop(session: "s1")
        exit(recorder.failures.isEmpty ? 0 : 1)
    }
}

/// The accessory label rule lives in the view layer; mirror just the string case for the harness.
private func ExtensionAccessoriesView_labelForTest(_ value: RenderValue?) -> String? {
    guard let value else { return nil }
    if let text = value.stringValue { return text }
    return value.objectValue?["text"]?.stringValue
}
