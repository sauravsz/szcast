import Foundation

enum PaletteShortcutRouter {
    enum Surface: Equatable {
        case launcher
        case ai
        case keesz
        case bitwarden
        case emoji
        case other
    }

    enum PasteAction: Equatable {
        case attachFile
        case passThrough
    }

    enum VaultAction: Equatable {
        case manageBrowserSites
        case newItem
        case lockVault
        case syncNow
        case autofill
        case copyPassword
        case copyTOTP
        case copyUsername
        case openURL
        case editItem
        case toggleRevealSecrets
    }

    static func canHandleCommandShortcut(isRepeat: Bool, hasMarkedText: Bool) -> Bool {
        !isRepeat && !hasMarkedText
    }

    static func pasteAction(
        surface: Surface,
        isRepeat: Bool,
        hasMarkedText: Bool,
        menuOpen: Bool,
        isControlListOpen: Bool,
        isEditingField: Bool,
        hasSelectedText: Bool,
        hasFileURLs: Bool
    ) -> PasteAction {
        guard surface == .ai || surface == .launcher,
            hasFileURLs,
            !isRepeat,
            !hasMarkedText,
            !menuOpen,
            !isControlListOpen,
            !isEditingField,
            !hasSelectedText
        else { return .passThrough }
        return .attachFile
    }

    static func vaultAction(
        surface: Surface,
        character: String,
        shift: Bool,
        isRepeat: Bool,
        hasMarkedText: Bool,
        menuOpen: Bool,
        isControlListOpen: Bool,
        isUnlocked: Bool,
        isConfigured: Bool = true,
        isFormActive: Bool,
        hasPendingReprompt: Bool = false,
        isPickingLogin: Bool,
        hasSelectedText: Bool,
        hasTarget: Bool
    ) -> VaultAction? {
        guard surface == .keesz || surface == .bitwarden,
            !isRepeat,
            !hasMarkedText,
            !menuOpen,
            !isControlListOpen
        else { return nil }
        let key = character.lowercased()
        if surface == .keesz, !shift, key == "d" { return .manageBrowserSites }
        guard isConfigured, isUnlocked, !isFormActive, !hasPendingReprompt else { return nil }
        if shift {
            guard surface == .bitwarden, key == "r", !isPickingLogin, hasTarget else { return nil }
            return .toggleRevealSecrets
        }
        if isPickingLogin, key != "f" { return nil }
        switch key {
        case "n": return .newItem
        case "l": return .lockVault
        case "r" where surface == .bitwarden: return .syncNow
        default: break
        }
        guard hasTarget else { return nil }
        switch key {
        case "f": return .autofill
        case "c": return hasSelectedText ? nil : .copyPassword
        case "t": return .copyTOTP
        case "b": return .copyUsername
        case "u": return .openURL
        case "e": return .editItem
        default: return nil
        }
    }

    static func canHandleLauncherWidgetShortcut(
        surface: Surface,
        query: String,
        isCompactBar: Bool,
        isRepeat: Bool,
        hasMarkedText: Bool,
        menuOpen: Bool,
        isControlListOpen: Bool,
        hasWidgets: Bool
    ) -> Bool {
        surface == .launcher
            && !isCompactBar
            && hasWidgets
            && !isRepeat
            && !hasMarkedText
            && !menuOpen
            && !isControlListOpen
            && query.trimmingCharacters(in: .whitespaces).isEmpty
    }
}
