import Foundation

/// Ordered like a bare backspace: a screen is only left once the search field is empty.
enum PaletteEscapeAction: Equatable {
    case passThroughToIME
    case dismissControlList
    case clearMenuQuery
    case closeMenu
    case cancelReprompt
    case cancelForm
    case clearResumedItem
    case closeAutofillPicker
    case cancelNativeEditor
    case leaveArgumentField
    case clearQuery
    case exitExtensionScreen
    case goBack
    case collapsePalette
    case hidePalette

    static func resolve(
        menuOpen: Bool, menuQuery: String, argumentFocused: Bool, query: String, mode: PaletteMode,
        canGoBack: Bool, behavior: EscapeKeyBehavior, compactRootExpanded: Bool = false,
        isComposing: Bool = false, isControlListOpen: Bool = false, isEditingField: Bool = false,
        hasPendingReprompt: Bool = false, isFormActive: Bool = false,
        hasResumedItem: Bool = false, isPickingLogin: Bool = false, isNativeEditor: Bool = false
    ) -> Self {
        if isComposing { return .passThroughToIME }
        if menuOpen { return menu(query: menuQuery) }
        if isControlListOpen { return .dismissControlList }
        // An argument field is a step deeper than the query, so it is left before anything clears.
        if argumentFocused { return .leaveArgumentField }
        if isNativeEditor || mode.isNativeEditor {
            if mode == .systemsReaderSave {
                return behavior == .navigateBackOrClose && canGoBack ? .goBack : .hidePalette
            }
            return .cancelNativeEditor
        }
        if hasPendingReprompt { return .cancelReprompt }
        if isFormActive { return .cancelForm }
        if hasResumedItem { return .clearResumedItem }
        let hasQuery = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if isPickingLogin && !hasQuery { return .closeAutofillPicker }
        // The bar is compact mode's resting state, so returning to it also empties the field.
        if compactRootExpanded { return .collapsePalette }
        if !isEditingField && hasQuery { return .clearQuery }
        guard behavior == .navigateBackOrClose else { return .hidePalette }
        // An extension pops its own navigation stack before the command is left.
        if mode == .extensionCommand { return .exitExtensionScreen }
        return (canGoBack || mode != .launcher) ? .goBack : .hidePalette
    }

    static func menu(query: String) -> Self {
        query.isEmpty ? .closeMenu : .clearMenuQuery
    }
}
