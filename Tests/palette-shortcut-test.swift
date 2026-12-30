import Foundation

@main
@MainActor
struct PaletteShortcutTests {
    static var failures = 0
    static var passes = 0

    static func expect(_ actual: PaletteShortcut?, _ expected: PaletteShortcut?, _ message: String) {
        if actual == expected {
            passes += 1
        } else {
            failures += 1
            let got = String(describing: actual)
            print("FAIL: \(message) — got \(got), want \(String(describing: expected))")
        }
    }

    static func expect(_ condition: Bool, _ message: String) {
        if condition {
            passes += 1
        } else {
            failures += 1
            print("FAIL: \(message)")
        }
    }

    static func resolve(
        _ key: Character?, command: Bool = false, shift: Bool = false, option: Bool = false,
        control: Bool = false, delete: Bool = false
    ) -> PaletteShortcut? {
        PaletteShortcut.resolve(
            command: command, shift: shift, option: option, control: control, isDeleteKey: delete,
            matches: { $0 == key })
    }

    static func main() {
        expect(resolve(nil, command: true, delete: true), .commandDelete, "⌘⌫ deletes the row")
        expect(resolve(nil, delete: true), nil, "a bare backspace stays with the field")
        expect(resolve(nil, control: true, delete: true), nil, "⌃⌫ is no row chord")

        expect(resolve("c", command: true, shift: true), .copyPath, "⇧⌘C copies the path")
        expect(resolve("c", command: true, option: true), .copyName, "⌥⌘C copies the name")
        expect(resolve("c", command: true, control: true), .copyPath, "⌃⌘C copies the path")
        expect(resolve("c", command: true), .copyFile, "bare ⌘C copies the file")
        expect(
            resolve("c", command: true, shift: true, option: true, control: true), .copyPath,
            "Shift is read first when several second modifiers are held")
        expect(
            resolve("c", command: true, option: true, control: true), .copyName,
            "Option is read before Control")

        expect(resolve("v", command: true, shift: true), .pasteFile, "⇧⌘V pastes the file")
        expect(resolve("v", command: true), nil, "bare ⌘V stays with the search field")
        expect(resolve("t", command: true, shift: true), .copyText, "⇧⌘T copies an image's text")
        expect(resolve("t", command: true), nil, "bare ⌘T stays with the search field")
        expect(
            resolve("t", command: true, shift: true, option: true), .copyText,
            "an extra Option still reads ⇧⌘T")
        expect(resolve("y", command: true), .quickLook, "⌘Y is the Quick Look chord")
        expect(resolve("y", command: true, shift: true), .quickLook, "an extra Shift still reads ⌘Y")
        expect(resolve("o", command: true), .openInApp, "⌘O opens the row in its own app")
        expect(resolve("o", command: true, shift: true), nil, "⇧⌘O is not the open chord")
        expect(resolve("i", command: true), .showDetails, "⌘I shows the row's details")
        expect(resolve("i", command: true, shift: true), nil, "⇧⌘I is not the details chord")

        expect(resolve("x", control: true), .delete, "⌃X deletes the row")
        expect(resolve("x", shift: true, control: true), .deleteAll, "⌃⇧X deletes everything")
        expect(resolve("x", command: true, control: true), .delete, "an extra ⌘ still reads ⌃X")
        expect(resolve("x", command: true), nil, "⌘X stays with the search field")

        expect(resolve("f", command: true, shift: true), .toggleFavorite, "⇧⌘F toggles a favorite")
        expect(
            resolve("f", command: true, shift: true, control: true), .toggleFavorite,
            "an extra Control still reads ⇧⌘F")
        expect(resolve("f", command: true), .showInFinder, "⌘F shows the row in Finder")
        expect(resolve("h", command: true, shift: true), .hideFromSearch, "⇧⌘H hides the row")
        expect(resolve("h", command: true), nil, "⌘H is not the hide chord")
        expect(
            resolve("h", command: true, shift: true, option: true), .hideFromSearch,
            "an extra Option still reads ⇧⌘H")
        expect(
            resolve("h", command: true, shift: true, control: true), nil,
            "⌃⇧⌘H does not ambiguously collide between hideFromSearch and hideApp")
        expect(resolve("q", shift: true, control: true), .quit, "⌃⇧Q quits the app")
        expect(resolve("q", control: true), nil, "⌃Q is not the quit chord")
        expect(
            resolve("q", shift: true, option: true, control: true), .forceQuit,
            "⌃⌥⇧Q force quits the app")
        expect(resolve("m", shift: true, control: true), .minimizeWindow, "⌃⇧M minimizes the window")
        expect(resolve("m", command: true), nil, "⌘M stays the app menu's Minimize")
        expect(resolve("h", shift: true, control: true), .hideApp, "⌃⇧H hides the app")
        expect(
            resolve("h", shift: true, option: true, control: true), .hideApp,
            "an extra Option still reads ⌃⇧H")
        expect(resolve("r", command: true), .restart, "⌘R restarts the app")
        expect(resolve("r", command: true, shift: true), .restart, "an extra Shift still reads ⌘R")

        expect(resolve("j", command: true), .continueInChat, "⌘J continues Quick AI in AI Chat")
        expect(resolve("n", command: true), .newItem, "⌘N starts a new one")
        expect(resolve("n", command: true, shift: true), nil, "⇧⌘N is not the new-item chord")
        expect(resolve("e", command: true), .edit, "⌘E edits the row")
        expect(resolve("e"), nil, "typing E stays with the field")
        expect(resolve("e", command: true, shift: true), nil, "⇧⌘E is not the edit chord")
        expect(resolve("e", command: true, option: true), nil, "⌥⌘E is not the edit chord")
        expect(resolve("e", command: true, control: true), nil, "⌃⌘E is not the edit chord")
        expect(resolve("d", command: true), .duplicate, "⌘D duplicates the row")
        expect(resolve("d", command: true, shift: true), nil, "⇧⌘D is not the duplicate chord")
        expect(resolve("s", command: true), .saveSnippet, "⌘S saves the row as a snippet")
        expect(resolve("s", command: true, shift: true), nil, "⇧⌘S is not the save snippet chord")
        expect(resolve("s", command: true, option: true), nil, "⌥⌘S is not the save snippet chord")
        expect(resolve("s", command: true, control: true), nil, "⌃⌘S is not the save snippet chord")
        expect(resolve("k", command: true, option: true), .recordHotKey, "⌥⌘K records hotkey")
        expect(resolve("a", command: true, shift: true), .setAlias, "⇧⌘A sets alias")
        expect(resolve(",", command: true, shift: true), .configureCommand, "⇧⌘, configures command")
        expect(resolve(",", command: true, option: true), .settings, "⌥⌘, opens the screen's settings")
        expect(resolve(",", command: true), nil, "⌘, stays the app's own Settings")

        expect(resolve("k", command: true), nil, "⌘K belongs to the Actions menu")
        expect(resolve("p", command: true), nil, "⌘P belongs to the header filter")
        expect(resolve("p", command: true, shift: true), .pin, "⇧⌘P pins or unpins the row")
        expect(resolve("p", command: true, shift: true, option: true), nil, "⌥⇧⌘P is not the pin chord")
        expect(resolve("p", command: true, shift: true, control: true), nil, "⌃⇧⌘P is not the pin chord")
        expect(resolve("a"), nil, "typing is never a chord")

        let expanded: [PaletteShortcut] = [
            .copyFile, .copyName, .copyPath, .copyText, .pasteFile, .quickLook, .openInApp,
            .showDetails, .toggleFavorite, .hideFromSearch, .quit, .forceQuit, .minimizeWindow,
            .hideApp, .restart, .edit, .duplicate, .showInFinder, .saveSnippet,
            .recordHotKey, .setAlias, .configureCommand
        ]
        let anywhere: [PaletteShortcut] = [
            .commandDelete, .delete, .deleteAll, .pin, .favoriteSlot(0), .continueInChat, .newItem,
            .settings, .copyCalculation
        ]
        for shortcut in expanded {
            expect(shortcut.requiresExpanded, "\(shortcut) is skipped in the compact bar")
        }
        for shortcut in anywhere {
            expect(!shortcut.requiresExpanded, "\(shortcut) also acts in the compact bar")
        }

        let closing: [PaletteShortcut] = [
            .delete, .deleteAll, .copyFile, .copyName, .copyPath, .copyText, .copyCalculation,
            .quickLook, .openInApp, .showDetails, .toggleFavorite, .hideFromSearch, .minimizeWindow,
            .newItem, .settings, .edit, .duplicate, .showInFinder, .saveSnippet,
            .recordHotKey, .setAlias, .configureCommand
        ]
        let leaving: [PaletteShortcut] = [
            .commandDelete, .pasteFile, .quit, .forceQuit, .hideApp, .restart, .pin, .favoriteSlot(0),
            .continueInChat
        ]
        for shortcut in closing {
            expect(shortcut.closesMenu, "\(shortcut) closes an open menu")
        }
        for shortcut in leaving {
            expect(!shortcut.closesMenu, "\(shortcut) leaves an open menu as it is")
        }

        shortcutRouterChecks()

        print("\(passes) passed, \(failures) failed")
        if failures > 0 { exit(1) }
    }

    static func shortcutRouterChecks() {
        expect(
            PaletteShortcutRouter.canHandleCommandShortcut(isRepeat: false, hasMarkedText: false),
            "fresh command shortcut without IME composition is eligible")
        expect(
            !PaletteShortcutRouter.canHandleCommandShortcut(isRepeat: true, hasMarkedText: false),
            "repeated command shortcut is rejected")
        expect(
            !PaletteShortcutRouter.canHandleCommandShortcut(isRepeat: false, hasMarkedText: true),
            "IME marked text blocks command shortcuts")

        expect(
            PaletteShortcutRouter.pasteAction(
                surface: .ai, isRepeat: false, hasMarkedText: false, menuOpen: false,
                isControlListOpen: false, isEditingField: false, hasSelectedText: false,
                hasFileURLs: true) == .attachFile,
            "AI attaches pasted file URLs when no text is selected")
        expect(
            PaletteShortcutRouter.pasteAction(
                surface: .launcher, isRepeat: false, hasMarkedText: false, menuOpen: false,
                isControlListOpen: false, isEditingField: false, hasSelectedText: false,
                hasFileURLs: true) == .attachFile,
            "launcher attaches pasted file URLs when not editing or selecting text")
        expect(
            PaletteShortcutRouter.pasteAction(
                surface: .ai, isRepeat: false, hasMarkedText: false, menuOpen: false,
                isControlListOpen: false, isEditingField: false, hasSelectedText: true,
                hasFileURLs: true) == .passThrough,
            "selected text preserves normal Cmd-V replacement")
        expect(
            PaletteShortcutRouter.pasteAction(
                surface: .launcher, isRepeat: false, hasMarkedText: false, menuOpen: false,
                isControlListOpen: false, isEditingField: true, hasSelectedText: false,
                hasFileURLs: true) == .passThrough,
            "editing an argument field skips file attachment hijack")
        expect(
            PaletteShortcutRouter.pasteAction(
                surface: .launcher, isRepeat: false, hasMarkedText: true, menuOpen: false,
                isControlListOpen: false, isEditingField: false, hasSelectedText: false,
                hasFileURLs: true) == .passThrough,
            "IME composition skips file attachment hijack")
        expect(
            PaletteShortcutRouter.pasteAction(
                surface: .bitwarden, isRepeat: false, hasMarkedText: false, menuOpen: false,
                isControlListOpen: false, isEditingField: false, hasSelectedText: false,
                hasFileURLs: true) == .passThrough,
            "other surfaces pass Cmd-V straight through")
        expect(
            PaletteShortcutRouter.pasteAction(
                surface: .ai, isRepeat: false, hasMarkedText: false, menuOpen: false,
                isControlListOpen: false, isEditingField: false, hasSelectedText: false,
                hasFileURLs: false) == .passThrough,
            "plain text paste passes through when pasteboard has no file URLs")

        expect(
            PaletteShortcutRouter.vaultAction(
                surface: .bitwarden, character: "c", shift: false, isRepeat: false,
                hasMarkedText: false, menuOpen: false, isControlListOpen: false, isUnlocked: true,
                isFormActive: false, isPickingLogin: false, hasSelectedText: true, hasTarget: true)
                == nil,
            "Cmd-C keeps copying selected search text instead of the password")
        expect(
            PaletteShortcutRouter.vaultAction(
                surface: .bitwarden, character: "c", shift: false, isRepeat: false,
                hasMarkedText: false, menuOpen: false, isControlListOpen: false, isUnlocked: true,
                isFormActive: false, isPickingLogin: false, hasSelectedText: false, hasTarget: true)
                == .copyPassword,
            "Cmd-C copies password when no search text is selected")
        expect(
            PaletteShortcutRouter.vaultAction(
                surface: .bitwarden, character: "r", shift: false, isRepeat: false,
                hasMarkedText: true, menuOpen: false, isControlListOpen: false, isUnlocked: true,
                isFormActive: false, isPickingLogin: false, hasSelectedText: false, hasTarget: true)
                == nil,
            "IME composition blocks vault shortcuts")
        expect(
            PaletteShortcutRouter.vaultAction(
                surface: .bitwarden, character: "r", shift: true, isRepeat: false,
                hasMarkedText: false, menuOpen: false, isControlListOpen: false, isUnlocked: true,
                isFormActive: false, isPickingLogin: false, hasSelectedText: false, hasTarget: true)
                == .toggleRevealSecrets,
            "Shift-Cmd-R reveals Bitwarden secrets outside picker and forms")
        expect(
            PaletteShortcutRouter.vaultAction(
                surface: .bitwarden, character: "r", shift: false, isRepeat: false,
                hasMarkedText: false, menuOpen: false, isControlListOpen: false, isUnlocked: true,
                isFormActive: false, isPickingLogin: false, hasSelectedText: false, hasTarget: false)
                == .syncNow,
            "Cmd-R syncs Bitwarden even with no selected row")
        expect(
            PaletteShortcutRouter.vaultAction(
                surface: .keesz, character: "d", shift: false, isRepeat: false,
                hasMarkedText: false, menuOpen: false, isControlListOpen: false, isUnlocked: false,
                isConfigured: false, isFormActive: false, isPickingLogin: false,
                hasSelectedText: false, hasTarget: false) == .manageBrowserSites,
            "KeeSZ Cmd-D remains available while locked")
        expect(
            PaletteShortcutRouter.vaultAction(
                surface: .bitwarden, character: "n", shift: false, isRepeat: false,
                hasMarkedText: false, menuOpen: false, isControlListOpen: false, isUnlocked: true,
                isFormActive: false, isPickingLogin: true, hasSelectedText: false, hasTarget: true)
                == nil,
            "login picker blocks non-autofill vault shortcuts")

        expect(
            PaletteShortcutRouter.canHandleLauncherWidgetShortcut(
                surface: .launcher, query: "   ", isCompactBar: false, isRepeat: false,
                hasMarkedText: false, menuOpen: false, isControlListOpen: false, hasWidgets: true),
            "widget shortcuts work on empty expanded launcher with widgets")
        expect(
            !PaletteShortcutRouter.canHandleLauncherWidgetShortcut(
                surface: .launcher, query: "", isCompactBar: false, isRepeat: false,
                hasMarkedText: true, menuOpen: false, isControlListOpen: false, hasWidgets: true),
            "IME composition blocks widget shortcuts")
        expect(
            !PaletteShortcutRouter.canHandleLauncherWidgetShortcut(
                surface: .launcher, query: "", isCompactBar: false, isRepeat: false,
                hasMarkedText: false, menuOpen: true, isControlListOpen: false, hasWidgets: true),
            "open menu blocks widget shortcuts")
        expect(
            !PaletteShortcutRouter.canHandleLauncherWidgetShortcut(
                surface: .launcher, query: "", isCompactBar: false, isRepeat: false,
                hasMarkedText: false, menuOpen: false, isControlListOpen: true, hasWidgets: true),
            "open control list blocks widget shortcuts")
    }
}
