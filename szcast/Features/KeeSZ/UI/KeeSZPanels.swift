import AppKit
import UniformTypeIdentifiers

/// Shared file open and save dialogs used across KeeSZ Palette and Settings views.
@MainActor
enum KeeSZPanels {
    static func chooseDatabase() -> URL? {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Select KeeSZ Database (.kdbx / .kdb)")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        NSApp.activate(ignoringOtherApps: true)
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func saveNewDatabase(defaultName: String = "Passwords.kdbx") -> URL? {
        let panel = NSSavePanel()
        panel.title = String(localized: "Create KeeSZ Vault")
        panel.nameFieldStringValue = defaultName.hasSuffix(".kdbx")
            ? defaultName
            : "\(defaultName).kdbx"
        if let kdbxType = UTType(filenameExtension: "kdbx") {
            panel.allowedContentTypes = [kdbxType]
        }
        panel.canCreateDirectories = true
        NSApp.activate(ignoringOtherApps: true)
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func chooseKeyfile() -> URL? {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Select Keyfile")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        NSApp.activate(ignoringOtherApps: true)
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func saveNewKeyfile(defaultName: String = "KeeSZ.keyx") -> URL? {
        let panel = NSSavePanel()
        panel.title = String(localized: "Generate Keyfile")
        panel.nameFieldStringValue = defaultName
        panel.canCreateDirectories = true
        NSApp.activate(ignoringOtherApps: true)
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func chooseAttachment() -> URL? {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Attach File")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        NSApp.activate(ignoringOtherApps: true)
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func saveAttachment(defaultName: String) -> URL? {
        let panel = NSSavePanel()
        panel.title = String(localized: "Save Attachment")
        panel.nameFieldStringValue = defaultName
        panel.canCreateDirectories = true
        NSApp.activate(ignoringOtherApps: true)
        return panel.runModal() == .OK ? panel.url : nil
    }
}
