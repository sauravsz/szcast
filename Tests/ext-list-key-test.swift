import SwiftUI

/// The rules a control that drops a list applies to a key press. Split from the view so the case
/// that broke in the app — ⌫ never reaching the query — is checked here rather than by hand.
enum ExtensionListKeyTests {
    static func run(check: (String, Bool, String?) -> Void) {
        print("\n# list keys, closed")
        check(
            "↓ opens the list",
            resolve(.downArrow, listOpen: false) == .openList, nil)
        check(
            "↵ opens the list",
            resolve(.return, listOpen: false) == .openList, nil)
        check(
            "keypad ⌤ opens the list",
            resolve(KeyEquivalent("\u{3}"), listOpen: false) == .openList, nil)
        check(
            "space opens the list",
            resolve(.space, characters: " ", listOpen: false) == .openList, nil)
        check(
            "← steps the value back",
            resolve(.leftArrow, listOpen: false) == .stepValue(-1), nil)
        check(
            "→ steps the value on",
            resolve(.rightArrow, listOpen: false) == .stepValue(1), nil)
        check(
            "↑ does nothing, so the form keeps it",
            resolve(.upArrow, listOpen: false) == .ignored, nil)
        check(
            "esc does nothing, so the screen keeps it",
            resolve(.escape, listOpen: false) == .ignored, nil)
        check(
            "⌫ does nothing, so the palette keeps it",
            resolve(.delete, characters: "\u{8}", listOpen: false) == .ignored, nil)
        check(
            "a letter does nothing until the list is open",
            resolve(KeyEquivalent("a"), characters: "a", listOpen: false) == .ignored, nil)

        print("\n# list keys, open")
        check("↑ moves up", resolve(.upArrow) == .moveUp, nil)
        check("↓ moves down", resolve(.downArrow) == .moveDown, nil)
        check("↵ commits", resolve(.return) == .commit, nil)
        check("keypad ⌤ commits", resolve(KeyEquivalent("\u{3}")) == .commit, nil)
        check("esc dismisses", resolve(.escape) == .dismiss, nil)
        check(
            "a letter is typed into the query",
            resolve(KeyEquivalent("a"), characters: "a") == .append("a"), nil)
        check(
            "space is typed rather than reopening",
            resolve(.space, characters: " ") == .append(" "), nil)
        check(
            "the arrows belong to the list, not to the value",
            resolve(.leftArrow) == .ignored && resolve(.rightArrow) == .ignored, nil)

        print("\n# the bug this type exists for")
        // Measured from the running app: the ⌫ key arrives as U+007F, not as SwiftUI's `.delete`
        // (U+0008), so matching the named constant alone deleted nothing at all.
        let real = resolve(KeyEquivalent("\u{7F}"), characters: "\u{7F}")
        check("the ⌫ the app really sends deletes", real == .deleteBackward, describe(real))
        let named = resolve(.delete, characters: "\u{8}")
        check("and so does the named .delete", named == .deleteBackward, describe(named))
        let forward = resolve(.deleteForward, characters: "\u{7F}")
        check("⌦ deletes too", forward == .deleteBackward, describe(forward))
        check(
            "a deletion never reaches the query as text",
            real != .append("\u{7F}") && named != .append("\u{8}"), nil)

        print("\n# keys that belong to someone else")
        check(
            "⌘K is the actions panel's, not the list's",
            resolve(KeyEquivalent("k"), characters: "k", modifiers: .command) == .ignored, nil)
        check(
            "⌥↵ is the screen's",
            resolve(.return, characters: "\r", modifiers: .option) == .ignored, nil)
        check(
            "⌥↑ stays ignored",
            resolve(.upArrow, characters: "\u{F700}", modifiers: .option) == .ignored, nil)
        check(
            "⌥↓ stays ignored",
            resolve(.downArrow, characters: "\u{F701}", modifiers: .option) == .ignored, nil)
        check(
            "⌥⇥ stays ignored",
            resolve(.tab, characters: "\t", modifiers: .option) == .ignored, nil)
        check(
            "⌥⎋ stays ignored",
            resolve(.escape, characters: "\u{1B}", modifiers: .option) == .ignored, nil)
        check(
            "⌥⌫ stays ignored",
            resolve(KeyEquivalent("\u{7F}"), characters: "\u{7F}", modifiers: .option) == .ignored,
            nil)
        check(
            "⌥é types into an open list",
            resolve(KeyEquivalent("e"), characters: "é", modifiers: .option) == .append("é"), nil)
        check(
            "⌥ß types into an open list",
            resolve(KeyEquivalent("s"), characters: "ß", modifiers: .option) == .append("ß"), nil)
        check(
            "⌥@ types into an open list",
            resolve(KeyEquivalent("2"), characters: "@", modifiers: .option) == .append("@"), nil)
        check(
            "⌥⇧€ types into an open list",
            resolve(KeyEquivalent("€"), characters: "€", modifiers: [.option, .shift])
                == .append("€"),
            nil)
        check(
            "⌥ printable stays ignored while closed",
            resolve(KeyEquivalent("e"), characters: "é", modifiers: .option, listOpen: false)
                == .ignored,
            nil)
        check(
            "⌥⌘e stays ignored",
            resolve(KeyEquivalent("e"), characters: "é", modifiers: [.option, .command])
                == .ignored,
            nil)
        check(
            "⌥⌃e stays ignored",
            resolve(KeyEquivalent("e"), characters: "é", modifiers: [.option, .control])
                == .ignored,
            nil)
        check(
            "↵ on a closed control opens its list",
            resolve(.return, listOpen: false) == .openList, nil)
        check(
            "⌃N is the palette's arrow spelling",
            resolve(KeyEquivalent("n"), characters: "n", modifiers: .control) == .ignored, nil)
        check(
            "⇥ always leaves the control",
            resolve(.tab, characters: "\t") == .ignored, nil)
        check(
            "⇧ and a letter still types, since Shift only capitalises",
            resolve(KeyEquivalent("A"), characters: "A", modifiers: .shift) == .append("A"), nil)
        check(
            "a control character never becomes text",
            resolve(KeyEquivalent("\u{1}"), characters: "\u{1}") == .ignored, nil)
    }

    private static func describe(_ key: ExtensionListKey) -> String {
        String(describing: key)
    }

    private static func resolve(
        _ key: KeyEquivalent, characters: String = "", modifiers: EventModifiers = [],
        listOpen: Bool = true
    ) -> ExtensionListKey {
        ExtensionListKey.resolve(
            key: key, characters: characters, modifiers: modifiers, listOpen: listOpen)
    }
}
