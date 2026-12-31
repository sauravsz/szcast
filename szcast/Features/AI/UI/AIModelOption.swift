import AppKit
import Foundation
import SwiftUI

struct AIModelOption: Identifiable {
    let selection: AIModelSelection
    let title: String
    let sourceTitle: String
    let menuIcon: PopoverMenuIcon

    static let appleIntelligenceIcon = PopoverMenuIcon.symbol("apple.intelligence")

    @MainActor
    static func availableGroups(
        settings: AISettingsStore, subscription: ChatGPTSubscriptionManager,
        installedAI: InstalledAIManager
    ) -> [AIModelOptionGroup] {
        let enabled = settings.enabledInstalledProviders
        let claude = installedAI.status(for: .claude)
        let grok = installedAI.status(for: .grok)
        let openCode = installedAI.status(for: .openCode)
        let cursor = installedAI.status(for: .cursor)
        let pi = installedAI.status(for: .pi)
        // The default stays listed even when unticked, or the picker could not show what it holds.
        func shown(_ model: String, _ source: AIModelSource) -> Bool {
            settings.isModelShown(model, in: source)
                || (settings.defaultModel?.source == source && settings.defaultModel?.model == model)
        }
        func shown(_ models: [InstalledAIModel], _ source: AIModelSource) -> [InstalledAIModel] {
            models.filter { shown($0.id, source) }
        }
        return groupedCatalog(
            appleIntelligence: settings.isAppleIntelligenceAvailable()
                && settings.isRouteEnabled(.appleIntelligence),
            localTextModels: settings.isRouteEnabled(.localText)
                ? DictationTextModel.allCases.filter {
                    DictationLlamaServerManager.resolveGGUFModel(for: $0) != nil
                        && shown($0.rawValue, .localText)
                }
                : [],
            codex: enabled.contains(.codex) && subscription.isConnected
                ? subscription.models.filter { shown($0.id, .codex) } : [],
            claude: enabled.contains(.claude) && claude.isReady ? shown(claude.models, .claude) : [],
            grok: enabled.contains(.grok) && grok.isReady ? shown(grok.models, .grok) : [],
            openCode: enabled.contains(.openCode) && openCode.isReady
                ? shown(openCode.models, .openCode) : [],
            cursor: enabled.contains(.cursor) && cursor.isReady ? shown(cursor.models, .cursor) : [],
            pi: enabled.contains(.pi) && pi.isReady ? shown(pi.models, .pi) : [],
            connections: settings.connections.compactMap { connection in
                guard settings.isRouteEnabled(.api(connection.id)) else { return nil }
                var trimmed = connection
                trimmed.models.removeAll { !shown($0, .api(connection.id)) }
                return trimmed
            })
    }

    /// An unrecognised model keeps the generic sparkle rather than borrowing someone's mark.
    static func icon(_ brand: AIBrand?) -> PopoverMenuIcon {
        brand.map { .asset($0.assetName) } ?? .symbol("sparkles")
    }

    static func icon(for provider: AIProviderKind, model: String = "") -> PopoverMenuIcon {
        if provider == .openRouter { return .asset(AIBrand.openRouter.assetName) }
        if let brand = AIBrand.resolve(provider: provider, model: model) {
            return .asset(brand.assetName)
        }
        switch provider {
        case .groq: return .symbol("bolt.fill")
        case .commandCode: return .symbol("terminal")
        case .ollama: return .symbol("desktopcomputer")
        default: return .symbol("sparkles")
        }
    }

    static let cursorIcon = PopoverMenuIcon.asset(AIBrand.cursor.assetName)
    static let piIcon = PopoverMenuIcon.symbol("terminal")

    /// Every route the Mac can reach, on-device first: it is the one an unconfigured Mac has.
    private static func catalog(
        appleIntelligence: Bool,
        localTextModels: [DictationTextModel],
        codex: [ChatGPTSubscription.Model],
        claude: [InstalledAIModel],
        grok: [InstalledAIModel],
        openCode: [InstalledAIModel],
        cursor: [InstalledAIModel],
        pi: [InstalledAIModel],
        connections: [AIConnection]
    ) -> [AIModelOption] {
        let onDevice =
            appleIntelligence
            ? [
                AIModelOption(
                    selection: .appleIntelligence, title: AppleIntelligence.title,
                    sourceTitle: String(localized: "On device"), menuIcon: appleIntelligenceIcon)
            ] : []
        let localGGUF = localTextModels.map { textModel in
            AIModelOption(
                selection: .localText(model: textModel.rawValue),
                title: textModel.title,
                sourceTitle: String(localized: "Local Text Models"),
                menuIcon: icon(AIBrand.resolve(model: textModel.rawValue))
            )
        }
        let codex = codex.map { model in
            AIModelOption(
                selection: .codex(model: model.id, effort: nil),
                title: model.name,
                sourceTitle: "Codex",
                menuIcon: .asset(AIBrand.openAI.assetName))
        }
        let claude = claude.map { model in
            AIModelOption(
                selection: .claude(model: model.id, effort: nil), title: model.name,
                sourceTitle: "Claude", menuIcon: .asset(AIBrand.claude.assetName))
        }
        let grok = grok.map { model in
            AIModelOption(
                selection: .grok(model: model.id, effort: nil), title: model.name,
                sourceTitle: "Grok", menuIcon: .asset(AIBrand.grok.assetName))
        }
        let openCode = openCode.map { model in
            AIModelOption(
                selection: .openCode(model: model.id, effort: nil), title: model.name,
                sourceTitle: "OpenCode", menuIcon: icon(AIBrand.resolve(model: model.id)))
        }
        let cursor = cursor.map { model in
            AIModelOption(
                selection: .cursor(model: model.id, effort: nil), title: model.name,
                sourceTitle: "Cursor", menuIcon: cursorIcon)
        }
        let pi = pi.map { model in
            AIModelOption(
                selection: .pi(model: model.id, effort: nil), title: model.name,
                sourceTitle: "Pi", menuIcon: piIcon)
        }
        let api = connections.flatMap { connection in
            connection.models.map { model in
                AIModelOption(
                    selection: .api(connection: connection.id, model: model, effort: nil),
                    title: connection.displayName(for: model),
                    sourceTitle: connection.title,
                    menuIcon: icon(for: connection.provider, model: model))
            }
        }
        return onDevice + localGGUF + codex + claude + grok + openCode + cursor + pi + api
    }

    private static func groupedCatalog(
        appleIntelligence: Bool,
        localTextModels: [DictationTextModel],
        codex: [ChatGPTSubscription.Model],
        claude: [InstalledAIModel],
        grok: [InstalledAIModel],
        openCode: [InstalledAIModel],
        cursor: [InstalledAIModel],
        pi: [InstalledAIModel],
        connections: [AIConnection]
    ) -> [AIModelOptionGroup] {
        var groups: [AIModelOptionGroup] = []
        for option in catalog(
            appleIntelligence: appleIntelligence, localTextModels: localTextModels,
            codex: codex, claude: claude, grok: grok,
            openCode: openCode, cursor: cursor, pi: pi, connections: connections)
        {
            if groups.last?.id == option.selection.source {
                groups[groups.count - 1].options.append(option)
            } else {
                groups.append(
                    AIModelOptionGroup(
                        source: option.selection.source, title: option.sourceTitle,
                        options: [option]))
            }
        }
        return groups
    }

    /// The model list only names a route; the effort it comes with is the one that route defaults to.
    @MainActor
    static func withDefaultEffort(
        _ selection: AIModelSelection, settings: AISettingsStore,
        subscription: ChatGPTSubscriptionManager, installedAI: InstalledAIManager
    ) -> AIModelSelection {
        let model = selection.model
        let effort: String?
        switch selection.source {
        case .appleIntelligence, .localText:
            return selection
        case .codex:
            effort = subscription.models.first { $0.id == model }?.resolvedEffort(nil)
        case .claude, .grok, .openCode, .cursor, .pi:
            effort = installedAI.models(for: selection.source)
                .first { $0.id == model }?.resolvedEffort(nil)
        case .api(let connection):
            effort = settings.connection(id: connection)?
                .reasoningOptions(for: model)?.resolvedEffort(nil)
        }
        return selection.withEffort(effort)
    }

    @MainActor
    static func efforts(
        for selection: AIModelSelection?, settings: AISettingsStore,
        subscription: ChatGPTSubscriptionManager, installedAI: InstalledAIManager
    ) -> [ChatGPTSubscription.Effort] {
        guard let selection else { return [] }
        let model = selection.model
        switch selection.source {
        case .appleIntelligence, .localText:
            return []
        case .codex:
            return subscription.models.first { $0.id == model }?.efforts ?? []
        case .claude, .grok, .openCode, .cursor, .pi:
            return installedAI.models(for: selection.source).first { $0.id == model }?.efforts ?? []
        case .api(let connection):
            return settings.connection(id: connection)?.reasoningOptions(for: model)?
                .efforts.map { ChatGPTSubscription.Effort(id: $0, detail: nil) } ?? []
        }
    }

    var id: AIModelSelection { selection }
    func matches(_ other: AIModelSelection) -> Bool {
        selection.source == other.source && selection.model == other.model
    }
}

struct AIModelOptionGroup: Identifiable {
    let source: AIModelSource
    let title: String
    var options: [AIModelOption]
    var id: AIModelSource { source }
}

/// A menu draws an image at its own size, so a brand mark is redrawn at the symbols' size.
struct MenuIconImage: View {
    let icon: PopoverMenuIcon
    var edge: CGFloat = 16

    var body: some View {
        switch icon {
        case .symbol(let name):
            Image(systemName: name)
        case .asset(let name):
            if let image = Self.sized(name, edge: edge) {
                Image(nsImage: image)
            } else {
                Image(systemName: "sparkles")
            }
        case .file, .thumbnail, .blank:
            Image(systemName: "sparkles")
        }
    }

    private static func sized(_ name: String, edge: CGFloat) -> NSImage? {
        guard let source = NSImage(named: name) else { return nil }
        let size = NSSize(width: edge, height: edge)
        let image = NSImage(size: size, flipped: false) { rect in
            source.draw(in: rect)
            return true
        }
        image.isTemplate = true
        return image
    }
}
