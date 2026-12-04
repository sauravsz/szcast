import SwiftUI

struct SystemsReaderSaveScreen: PaletteScreen {
    let service: SystemsReaderService

    struct EmptyRow: Identifiable {
        let id = "systems-reader-save"
    }

    var rows: [EmptyRow] { [] }
    let primaryActionTitle = String(localized: "Save to Systems Reader")
    let hidesSearchField = true
    let actsWithoutRows = true

    func hasPrimaryAction(at selection: Int) -> Bool { service.activeDraft != nil }
    func isPrimaryActionEnabled(at selection: Int) -> Bool { service.activeDraft?.canSubmit == true }
    func hasActions(at selection: Int) -> Bool { false }
    func ownsVerticalKeys(at selection: Int) -> Bool { true }

    func tab(at selection: Int, backwards: Bool) -> Bool {
        service.activeDraft?.advanceFocus(backwards: backwards, needsAPIKey: !service.hasAPIKey)
        return true
    }

    func activate(at selection: Int) {
        service.submitActiveDraft()
    }

    func secondary(at selection: Int) -> Bool { false }

    func body(selection: Int, scroll: ScrollIntent) -> AnyView {
        guard let draft = service.activeDraft else {
            return AnyView(Color.clear)
        }
        return AnyView(
            SystemsReaderFormView(draft: draft, service: service)
                .id(ObjectIdentifier(draft))
        )
    }
}
