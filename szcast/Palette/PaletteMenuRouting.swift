import AppKit

enum PaletteMenuRouting: Equatable {
    case consume, passThrough, activate, secondary, tertiary, copyCalculation, pasteKeepingOpen
    case toggleActions, filter, forwardCommand
    case move(Int)
    case shortcut(PaletteShortcut)

    @MainActor static func resolve(_ event: NSEvent, actionsOpen: Bool) -> Self {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let repeated = event.isARepeat
        switch event.specialKey {
        case .some(.downArrow) where flags.isEmpty: return .move(1)
        case .some(.upArrow) where flags.isEmpty: return .move(-1)
        case .some(.carriageReturn), .some(.enter):
            if repeated { return .consume }
            if flags.contains([.command, .control]) { return .tertiary }
            if flags.contains([.command, .shift]) { return .copyCalculation }
            if flags.contains(.command) { return .secondary }
            if flags.contains(.option) { return .pasteKeepingOpen }
            return .activate
        case .some(.tab), .some(.backTab): return .consume
        default: break
        }
        guard !flags.isDisjoint(with: [.command, .control]) else { return .passThrough }
        let key = ASCIIKeyboardLayout.character(for: event)?.lowercased()
            ?? event.charactersIgnoringModifiers?.lowercased()
        if flags.contains(.control) {
            if key == "n" { return .move(1) }
            if key == "p" { return .move(-1) }
        }
        if flags == .command, key == "k" { return repeated ? .consume : .toggleActions }
        if flags == .command, key == "p" { return repeated ? .consume : .filter }
        if actionsOpen, let shortcut = PaletteShortcut.resolve(
            command: flags.contains(.command), shift: flags.contains(.shift),
            option: flags.contains(.option), control: flags.contains(.control),
            isDeleteKey: false, matches: { key == String($0).lowercased() }) {
            return repeated ? .consume : .shortcut(shortcut)
        }
        return flags.contains(.command) && !repeated ? .forwardCommand : .passThrough
    }

    static func nextRow(from row: Int, delta: Int, count: Int, selectable: (Int) -> Bool) -> Int? {
        guard delta == 1 || delta == -1, count > 0, row >= -1, row < Int.max else { return nil }
        var next = row + delta
        while (0..<count).contains(next) {
            if selectable(next) { return next }
            next += delta
        }
        return nil
    }
}
