import AppKit
import Foundation
import LocalAuthentication
import OSLog

@MainActor
final class KeePassXCService: Observable {
    private static let logger = Logger(subsystem: "com.sauravsz.szcast", category: "KeePassXC")
    private static let masterPasswordKey = "masterPassword"

    private let keychain: KeychainSecretStore

    var onHidePalette: (() -> Void)?
    var onShowMessage: ((String) -> Void)?

    var resumedEntry: KeePassXCEntry?
    var selectedEntry: KeePassXCEntry?
    var entries: [KeePassXCEntry] = []
    var filteredEntries: [KeePassXCEntry] = []
    var isLoading: Bool = false
    var errorMessage: String?
    var isAuthenticatingTouchID: Bool = false
    var touchIDErrorMessage: String?

    private var sessionPassword: String?
    private var hasStoredPasswordCache: Bool
    private var entryDetailCache: [String: KeePassXCEntry] = [:]

    init(keychain: KeychainSecretStore = .keepassXCSecrets) {
        self.keychain = keychain
        self.hasStoredPasswordCache = (try? keychain.hasSecret(for: Self.masterPasswordKey)) ?? false
    }

    var databasePath: String {
        get { UserDefaults.standard.string(forKey: "keepassxc.databasePath") ?? "" }
        set {
            UserDefaults.standard.set(newValue, forKey: "keepassxc.databasePath")
            resetCachedState(lockSession: true)
        }
    }

    var keyfilePath: String {
        get { UserDefaults.standard.string(forKey: "keepassxc.keyfilePath") ?? "" }
        set {
            UserDefaults.standard.set(newValue, forKey: "keepassxc.keyfilePath")
            resetCachedState(lockSession: true)
        }
    }

    var customCliPath: String {
        get { UserDefaults.standard.string(forKey: "keepassxc.cliPath") ?? "" }
        set {
            UserDefaults.standard.set(newValue, forKey: "keepassxc.cliPath")
            errorMessage = nil
        }
    }

    var touchIDEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: "keepassxc.touchIDEnabled") == nil {
                return true
            }
            return UserDefaults.standard.bool(forKey: "keepassxc.touchIDEnabled")
        }
        set {
            UserDefaults.standard.set(newValue, forKey: "keepassxc.touchIDEnabled")
            touchIDErrorMessage = nil
        }
    }

    var masterPassword: String? {
        get {
            if let sessionPassword { return sessionPassword }
            return try? keychain.secret(for: Self.masterPasswordKey)
        }
        set {
            if let newValue = newValue, !newValue.isEmpty {
                try? keychain.setSecret(newValue, for: Self.masterPasswordKey)
                hasStoredPasswordCache = true
                resetCachedState(lockSession: false)
                sessionPassword = newValue
            } else {
                try? keychain.removeSecret(for: Self.masterPasswordKey)
                hasStoredPasswordCache = false
                resetCachedState(lockSession: true)
            }
        }
    }

    private func resetCachedState(lockSession: Bool = false) {
        entryDetailCache.removeAll()
        entries.removeAll()
        filteredEntries.removeAll()
        resumedEntry = nil
        selectedEntry = nil
        errorMessage = nil
        touchIDErrorMessage = nil
        if lockSession {
            sessionPassword = nil
        }
    }

    var isConfigured: Bool {
        !databasePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var hasStoredPassword: Bool {
        hasStoredPasswordCache
    }

    var hasKeyfile: Bool {
        let kf = keyfilePath.trimmingCharacters(in: .whitespacesAndNewlines)
        return !kf.isEmpty && FileManager.default.fileExists(atPath: kf)
    }

    var isTouchIDAvailable: Bool {
        let context = LAContext()
        var error: NSError?
        return context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
    }

    var isSessionUnlocked: Bool {
        sessionPassword != nil || hasKeyfile
    }

    var requiresTouchIDUnlock: Bool {
        hasStoredPasswordCache && sessionPassword == nil && !hasKeyfile && touchIDEnabled && isTouchIDAvailable
    }

    var isUnlocked: Bool {
        if sessionPassword != nil || hasKeyfile { return true }
        return hasStoredPasswordCache && !(touchIDEnabled && isTouchIDAvailable)
    }

    func unlockWithSessionPassword(_ password: String, saveToKeychain: Bool) {
        guard !password.isEmpty else { return }
        if saveToKeychain {
            try? keychain.setSecret(password, for: Self.masterPasswordKey)
            hasStoredPasswordCache = true
        }
        resetCachedState(lockSession: false)
        sessionPassword = password
    }

    func lockVault() {
        resetCachedState(lockSession: true)
    }

    @discardableResult
    func authenticateWithTouchID() async -> Bool {
        guard !isAuthenticatingTouchID, hasStoredPasswordCache, isTouchIDAvailable else { return false }
        isAuthenticatingTouchID = true
        touchIDErrorMessage = nil
        defer { isAuthenticatingTouchID = false }

        let context = LAContext()
        context.localizedFallbackTitle = String(localized: "Use Password")
        do {
            let reason = String(localized: "Unlock KeePassXC Vault")
            let verified = try await context.evaluatePolicy(
                .deviceOwnerAuthenticationWithBiometrics, localizedReason: reason)
            guard verified else { return false }
            guard let secret = try? keychain.secret(for: Self.masterPasswordKey), !secret.isEmpty else {
                touchIDErrorMessage = String(localized: "Stored password could not be read from Keychain.")
                return false
            }
            sessionPassword = secret
            await loadEntries()
            return true
        } catch let laError as LAError {
            switch laError.code {
            case .userCancel, .appCancel, .systemCancel, .userFallback:
                break
            default:
                touchIDErrorMessage = laError.localizedDescription
            }
            return false
        } catch {
            touchIDErrorMessage = error.localizedDescription
            return false
        }
    }

    private func resolveActivePassword() -> String {
        if let sessionPassword { return sessionPassword }
        guard !requiresTouchIDUnlock else { return "" }
        guard hasStoredPasswordCache, let secret = try? keychain.secret(for: Self.masterPasswordKey), !secret.isEmpty else {
            return ""
        }
        sessionPassword = secret
        return secret
    }

    func resolveCliPath() -> String? {
        let custom = customCliPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty && FileManager.default.isExecutableFile(atPath: custom) {
            return custom
        }
        let candidates = [
            "/Applications/KeePassXC.app/Contents/MacOS/keepassxc-cli",
            "/opt/homebrew/bin/keepassxc-cli",
            "/usr/local/bin/keepassxc-cli",
            "/usr/bin/keepassxc-cli"
        ]
        for candidate in candidates {
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    enum KeePassXCError: LocalizedError {
        case cliNotFound
        case databaseNotFound(String)
        case executionFailed(Int32, String)
        case missingPassword
        case invalidEntry

        var errorDescription: String? {
            switch self {
            case .cliNotFound:
                return String(localized: "keepassxc-cli binary not found. Please install KeePassXC via Homebrew (brew install keepassxc).")
            case .databaseNotFound(let path):
                return String(localized: "KeePassXC database not found at path: \(path)")
            case .executionFailed(let code, let msg):
                return String(localized: "KeePassXC CLI error (\(code)): \(msg)")
            case .missingPassword:
                return String(localized: "Master password is required to unlock the database.")
            case .invalidEntry:
                return String(localized: "Specified KeePassXC entry could not be found.")
            }
        }
    }

    // MARK: - Process Execution

    private func executeCli(arguments: [String], input: String?) async throws -> String {
        guard let cli = resolveCliPath() else {
            throw KeePassXCError.cliNotFound
        }

        let db = databasePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard FileManager.default.fileExists(atPath: db) else {
            throw KeePassXCError.databaseNotFound(db)
        }

        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: cli)
                process.arguments = arguments

                var env = ProcessInfo.processInfo.environment
                let lang = env["LANG"] ?? ""
                let lcAll = env["LC_ALL"] ?? ""
                if lcAll.isEmpty && (lang.isEmpty || lang == "C" || lang == "POSIX") {
                    env["LANG"] = "en_US.UTF-8"
                }
                process.environment = env

                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                process.standardOutput = stdoutPipe
                process.standardError = stderrPipe
                let stdinPipe = input != nil ? Pipe() : nil
                process.standardInput = stdinPipe ?? FileHandle.nullDevice

                do {
                    let exit = try process.runObservingExit()
                    if let input = input, let data = (input + "\n").data(using: .utf8), let stdinPipe {
                        let writer = stdinPipe.fileHandleForWriting
                        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
                        try? writer.write(contentsOf: data)
                        try? writer.close()
                    } else {
                        try? stdinPipe?.fileHandleForWriting.close()
                    }

                    final class PipeBuffer: @unchecked Sendable {
                        var data = Data()
                    }
                    let outBox = PipeBuffer()
                    let errBox = PipeBuffer()
                    let pipeGroup = DispatchGroup()

                    pipeGroup.enter()
                    DispatchQueue.global().async {
                        outBox.data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                        pipeGroup.leave()
                    }

                    pipeGroup.enter()
                    DispatchQueue.global().async {
                        errBox.data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                        pipeGroup.leave()
                    }

                    pipeGroup.wait()
                    exit.wait()

                    let outString = String(data: outBox.data, encoding: .utf8) ?? ""
                    let errString = String(data: errBox.data, encoding: .utf8) ?? ""

                    if process.terminationStatus == 0 {
                        continuation.resume(returning: outString)
                    } else {
                        let combined = (errString.isEmpty ? outString : errString).trimmingCharacters(in: .whitespacesAndNewlines)
                        let message = combined.isEmpty
                            ? String(localized: "Unable to unlock database. Check your password, keyfile, and database path.")
                            : combined
                        continuation.resume(throwing: KeePassXCError.executionFailed(process.terminationStatus, message))
                    }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    // MARK: - Entry Listing & Filtering

    static func isRecycleBinPath(_ path: String, group: String? = nil) -> Bool {
        let pathGroups = path
            .split(separator: "/", omittingEmptySubsequences: true)
            .dropLast()
        if pathGroups.contains(where: isRecycleBinGroupName) {
            return true
        }
        if let group {
            let explicitGroups = group.split(separator: "/", omittingEmptySubsequences: true)
            if explicitGroups.contains(where: isRecycleBinGroupName) {
                return true
            }
        }
        return false
    }

    private static func isRecycleBinGroupName(_ segment: Substring) -> Bool {
        let trimmed = segment.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.caseInsensitiveCompare("Recycle Bin") == .orderedSame
    }

    static func parseEntries(
        fromCliOutput output: String,
        existingEntries: [KeePassXCEntry] = []
    ) -> [KeePassXCEntry] {
        let lines = output.components(separatedBy: .newlines)
        var loaded: [KeePassXCEntry] = []

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            // Filter out empty lines, group directory lines ending in "/", and Recycle Bin items.
            guard !trimmed.isEmpty, !trimmed.hasSuffix("/") else { continue }
            let normalizedPath = trimmed.hasPrefix("/") ? String(trimmed.dropFirst()) : trimmed
            guard !normalizedPath.isEmpty, !isRecycleBinPath(normalizedPath) else { continue }
            if let existing = existingEntries.first(where: { $0.path == normalizedPath }) {
                loaded.append(existing)
                continue
            }
            let parts = normalizedPath
                .split(separator: "/", omittingEmptySubsequences: true)
                .map(String.init)
            guard let title = parts.last, !title.isEmpty else { continue }
            let group = parts.count > 1 ? parts.dropLast().joined(separator: "/") : nil
            loaded.append(KeePassXCEntry(path: normalizedPath, title: title, group: group))
        }

        return loaded
    }

    func loadEntries() async {
        guard isConfigured else {
            errorMessage = String(localized: "Please configure your KeePassXC database path in Settings.")
            return
        }
        let password = resolveActivePassword()
        guard !password.isEmpty || hasKeyfile else {
            errorMessage = String(localized: "Database is locked. Please enter your master password or select a keyfile.")
            return
        }
        guard !isLoading else { return }

        isLoading = true
        errorMessage = nil

        let db = databasePath.trimmingCharacters(in: .whitespacesAndNewlines)
        var args = ["ls", "-q", "-R", "-f"]
        let kf = keyfilePath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !kf.isEmpty && FileManager.default.fileExists(atPath: kf) {
            args.append(contentsOf: ["-k", kf])
        }
        if password.isEmpty && hasKeyfile {
            args.append("--no-password")
        }
        args.append(db)

        do {
            let output = try await executeCli(arguments: args, input: password.isEmpty ? nil : password)
            let loaded = Self.parseEntries(fromCliOutput: output)

            self.entries = loaded
            self.filteredEntries = loaded
            self.selectedEntry = loaded.first
            self.isLoading = false
            Self.logger.info("Loaded \(loaded.count) KeePassXC entries")
        } catch {
            self.isLoading = false
            self.errorMessage = error.localizedDescription
            Self.logger.error("Failed to load KeePassXC entries: \(error.localizedDescription)")
        }
    }

    func searchCli(term: String) async throws -> [KeePassXCEntry] {
        guard isConfigured, isUnlocked else { return [] }
        let db = databasePath.trimmingCharacters(in: .whitespacesAndNewlines)
        var args = ["search", "-q"]
        let kf = keyfilePath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !kf.isEmpty && FileManager.default.fileExists(atPath: kf) {
            args.append(contentsOf: ["-k", kf])
        }
        let password = resolveActivePassword()
        if password.isEmpty && hasKeyfile {
            args.append("--no-password")
        }
        args.append(contentsOf: [db, term])
        let output = try await executeCli(arguments: args, input: password.isEmpty ? nil : password)
        return Self.parseEntries(fromCliOutput: output, existingEntries: entries)
    }

    func filterEntries(query: String) {
        let activeEntries = entries.filter { !Self.isRecycleBinPath($0.path, group: $0.group) }
        let clean = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if clean.isEmpty {
            filteredEntries = activeEntries
        } else {
            let matched = activeEntries.filter { entry in
                entry.title.localizedCaseInsensitiveContains(clean) ||
                entry.path.localizedCaseInsensitiveContains(clean) ||
                (entry.username.localizedCaseInsensitiveContains(clean)) ||
                (entry.group?.localizedCaseInsensitiveContains(clean) ?? false) ||
                (entryDetailCache[entry.path]?.username.localizedCaseInsensitiveContains(clean) ?? false)
            }
            filteredEntries = matched
            if matched.isEmpty && isUnlocked {
                Task { @MainActor [weak self] in
                    guard let self = self else { return }
                    if let results = try? await self.searchCli(term: query), !results.isEmpty {
                        var combined = self.filteredEntries
                        for r in results where !Self.isRecycleBinPath(r.path, group: r.group)
                            && !combined.contains(where: { $0.path == r.path }) {
                            combined.append(r)
                        }
                        self.filteredEntries = combined
                    }
                }
            }
        }
    }

    // MARK: - Entry Details & Attributes

    func cachedEntry(for path: String) -> KeePassXCEntry? {
        entryDetailCache[path]
    }

    func fetchEntryDetails(entryPath: String) async throws -> KeePassXCEntry {
        if let cached = entryDetailCache[entryPath], !cached.password.isEmpty {
            return cached
        }

        let password = resolveActivePassword()
        guard !password.isEmpty || hasKeyfile else {
            throw KeePassXCError.missingPassword
        }

        let db = databasePath.trimmingCharacters(in: .whitespacesAndNewlines)
        var args = ["show", "-q", "-s", "--all"]
        let kf = keyfilePath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !kf.isEmpty && FileManager.default.fileExists(atPath: kf) {
            args.append(contentsOf: ["-k", kf])
        }
        if password.isEmpty && hasKeyfile {
            args.append("--no-password")
        }
        args.append(contentsOf: [db, entryPath])

        let output = try await executeCli(arguments: args, input: password.isEmpty ? nil : password)
        var entry = KeePassXCEntry(path: entryPath)

        for line in output.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let colonIndex = trimmed.firstIndex(of: ":") else { continue }
            let key = trimmed[..<colonIndex].trimmingCharacters(in: .whitespaces).lowercased()
            let value = trimmed[trimmed.index(after: colonIndex)...].trimmingCharacters(in: .whitespaces)

            switch key {
            case "title": entry.title = value
            case "username": entry.username = value
            case "password": entry.password = value
            case "url": entry.url = value
            case "notes": entry.notes = value
            case "uuid": entry.uuid = value
            default: break
            }
        }

        entryDetailCache[entryPath] = entry
        if let idx = entries.firstIndex(where: { $0.path == entryPath }) {
            entries[idx].username = entry.username
            entries[idx].title = entry.title
            entries[idx].url = entry.url
        }
        return entry
    }

    func fetchTOTP(entryPath: String) async throws -> String {
        let password = resolveActivePassword()
        guard !password.isEmpty || hasKeyfile else {
            throw KeePassXCError.missingPassword
        }

        let db = databasePath.trimmingCharacters(in: .whitespacesAndNewlines)
        var args = ["show", "-q", "-s", "-t"]
        let kf = keyfilePath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !kf.isEmpty && FileManager.default.fileExists(atPath: kf) {
            args.append(contentsOf: ["-k", kf])
        }
        if password.isEmpty && hasKeyfile {
            args.append("--no-password")
        }
        args.append(contentsOf: [db, entryPath])

        let output = try await executeCli(arguments: args, input: password.isEmpty ? nil : password)
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains("has no TOTP set up") || trimmed.isEmpty {
            throw KeePassXCError.executionFailed(1, "No TOTP configured for \(entryPath)")
        }
        return trimmed
    }

    // MARK: - Shortcut Actions (cmd+C, cmd+T, cmd+B, cmd+U)

    func handleShortcutCopyPassword(entry: KeePassXCEntry? = nil) {
        guard let target = entry ?? resumedEntry ?? selectedEntry else { return }
        Task { @MainActor in
            do {
                let password: String
                let fullEntry: KeePassXCEntry
                if !target.password.isEmpty {
                    password = target.password
                    fullEntry = target
                } else {
                    let fetched = try await self.fetchEntryDetails(entryPath: target.path)
                    password = fetched.password
                    fullEntry = fetched
                }
                guard !password.isEmpty else {
                    self.onShowMessage?("No password stored for \(target.title)")
                    return
                }
                self.copyConcealed(password)
                self.resumedEntry = fullEntry
                self.onShowMessage?("Copied password for \(target.title)")
                self.onHidePalette?()
            } catch {
                self.onShowMessage?("Failed to copy password: \(error.localizedDescription)")
            }
        }
    }

    func handleShortcutCopyTOTP(entry: KeePassXCEntry? = nil) {
        guard let target = entry ?? resumedEntry ?? selectedEntry else { return }
        Task { @MainActor in
            do {
                let totp = try await self.fetchTOTP(entryPath: target.path)
                self.copyConcealed(totp)
                self.resumedEntry = target
                self.onShowMessage?("Copied TOTP code: \(totp)")
                self.onHidePalette?()
            } catch {
                self.onShowMessage?("No TOTP found for \(target.title)")
            }
        }
    }

    func handleShortcutCopyUsername(entry: KeePassXCEntry? = nil) {
        guard let target = entry ?? resumedEntry ?? selectedEntry else { return }
        Task { @MainActor in
            do {
                let username: String
                let fullEntry: KeePassXCEntry
                if !target.username.isEmpty {
                    username = target.username
                    fullEntry = target
                } else {
                    let fetched = try await self.fetchEntryDetails(entryPath: target.path)
                    username = fetched.username
                    fullEntry = fetched
                }
                guard !username.isEmpty else {
                    self.onShowMessage?("No username stored for \(target.title)")
                    return
                }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(username, forType: .string)
                self.resumedEntry = fullEntry
                self.onShowMessage?("Copied username: \(username)")
                self.onHidePalette?()
            } catch {
                self.onShowMessage?("Failed to copy username: \(error.localizedDescription)")
            }
        }
    }

    func handleShortcutOpenURL(entry: KeePassXCEntry? = nil) {
        guard let target = entry ?? resumedEntry ?? selectedEntry else { return }
        Task { @MainActor in
            do {
                let rawURL: String
                let fullEntry: KeePassXCEntry
                if !target.url.isEmpty {
                    rawURL = target.url
                    fullEntry = target
                } else {
                    let fetched = try await self.fetchEntryDetails(entryPath: target.path)
                    rawURL = fetched.url
                    fullEntry = fetched
                }
                var cleanURL = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleanURL.isEmpty else {
                    self.onShowMessage?("No URL stored for \(target.title)")
                    return
                }
                if !cleanURL.contains("://") {
                    cleanURL = "https://" + cleanURL
                }
                if let url = URL(string: cleanURL) {
                    NSWorkspace.shared.open(url)
                    self.resumedEntry = fullEntry
                    self.onShowMessage?("Opened \(target.title) URL")
                    self.onHidePalette?()
                } else {
                    self.onShowMessage?("Invalid URL: \(cleanURL)")
                }
            } catch {
                self.onShowMessage?("Failed to open URL: \(error.localizedDescription)")
            }
        }
    }

    func clearResumedEntry() {
        resumedEntry = nil
    }

    private func copyConcealed(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
        let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
        let autoGenerated = NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType")
        let peterMaurer = NSPasteboard.PasteboardType("de.petermaurer.TransientPasteboardType")
        let appleSensitive = NSPasteboard.PasteboardType("com.apple.is-sensitive")
        let internalType = NSPasteboard.PasteboardType("com.sauravsz.szcast.internal")
        pb.declareTypes([.string, concealed, transient, autoGenerated, peterMaurer, appleSensitive, internalType], owner: nil)
        pb.setString(text, forType: .string)
        pb.setData(Data(), forType: concealed)
        pb.setData(Data(), forType: transient)
        pb.setData(Data(), forType: autoGenerated)
        pb.setData(Data(), forType: peterMaurer)
        pb.setData(Data(), forType: appleSensitive)
        pb.setData(Data(), forType: internalType)
    }
}
