import SwiftUI

@MainActor
enum AppActionsMenu {
    static func content(
        app: AppEntry, searchQuery: String, core: AppCore, running: Bool,
        favorites: FavoriteActions, onResetRanking: @escaping () -> Void,
        onHideFromSearch: @escaping () -> Void
    ) -> PopoverMenuContent {
        var items = leadingItems(app: app, searchQuery: searchQuery, core: core)
        if !items.isEmpty {
            items[0].sectionTitle = String(localized: "Primary Actions")
        }
        // A query-driven row lives only for its query, so no preference could outlive it.
        let isPersistent = !CommandCatalog.isQueryDriven(app)
        if isPersistent, !favorites.items.isEmpty {
            var favItems = favorites.items
            favItems[0].startsSection = true
            favItems[0].sectionTitle = String(localized: "Shortcuts & Favorites")
            items.append(contentsOf: favItems)
        }
        if let deepLink = core.launcherCoordinator.deepLink(for: app) {
            items.append(
                PopoverMenuItem(
                    title: String(localized: "Copy Deeplink"), systemImage: "link", shortcut: "⇧⌘C"
                ) {
                    core.launcherCoordinator.copyDeepLink(deepLink)
                })
        }
        if core.launcherRanking.hasRanking(for: app.preferenceKey) {
            items.append(
                PopoverMenuItem(
                    title: String(localized: "Reset Ranking"), systemImage: "arrow.counterclockwise"
                ) {
                    onResetRanking()
                })
        }
        // These carry their own Show in root search switch rather than a pane checkbox.
        let hidesFromRoot = app.kind == .quicklink || app.kind == .customCommand
        if isPersistent, app.canHideFromSearch || hidesFromRoot {
            let title =
                hidesFromRoot
                ? String(localized: "Hide from Root Search") : String(localized: "Hide from Search")
            items.append(
                PopoverMenuItem(
                    title: title, systemImage: "eye.slash", shortcut: "⇧⌘H", action: onHideFromSearch))
        }
        if running, app.kind == .application {
            items.append(
                PopoverMenuItem(
                    title: String(localized: "Restart Application"), systemImage: "arrow.clockwise",
                    sectionTitle: String(localized: "Process Control"),
                    startsSection: true, shortcut: "⌘R"
                ) {
                    core.launcherCoordinator.restart(app)
                })
            items.append(
                PopoverMenuItem(
                    title: String(localized: "Quit Application"), systemImage: "power", shortcut: "⌃⇧Q"
                ) {
                    core.launcherCoordinator.quit(app)
                })
            items.append(
                PopoverMenuItem(
                    title: String(localized: "Force Quit Application"), systemImage: "xmark.circle",
                    shortcut: "⌃⌥⇧Q"
                ) {
                    core.launcherCoordinator.quit(app, force: true)
                })
        }
        if app.kind == .application, app.primaryInstallationID == nil {
            items.append(
                PopoverMenuItem(
                    title: String(localized: "Uninstall Application"), systemImage: "trash",
                    sectionTitle: String(localized: "Danger Zone"),
                    startsSection: true, isDestructive: true
                ) {
                    core.uninstallCoordinator.beginUninstall(app)
                })
        }
        if app.kind == .quicklink, let quicklink = core.quicklinks.quicklink(entryID: app.id) {
            items.append(
                PopoverMenuItem(
                    title: String(localized: "Copy Link"), systemImage: "doc.on.clipboard",
                    startsSection: true, shortcut: "⌃⌘C"
                ) {
                    core.quicklinkCoordinator.copyQuicklink(id: quicklink.id)
                })
            items.append(
                PopoverMenuItem(
                    title: String(localized: "Edit Quicklink"), systemImage: "pencil", shortcut: "⌘E"
                ) {
                    core.quicklinkCoordinator.editQuicklink(quicklink)
                })
        }
        if app.kind == .extensionCommand {
            if core.extensions.isBackgroundSchedulable(for: app) {
                let enabled = core.extensions.isBackgroundEnabled(for: app)
                items.append(
                    PopoverMenuItem(
                        title: enabled
                            ? String(localized: "Disable Background Refresh")
                            : String(localized: "Enable Background Refresh"),
                        systemImage: enabled ? "pause.circle" : "play.circle", startsSection: true
                    ) {
                        core.extensions.toggleBackgroundRefresh(for: app)
                    })
                if enabled {
                    items.append(
                        PopoverMenuItem(
                            title: String(localized: "Refresh Now"), systemImage: "arrow.clockwise"
                        ) {
                            core.extensions.refreshNow(app)
                        })
                }
            }
            items.append(
                PopoverMenuItem(
                    title: String(localized: "Uninstall Extension"), systemImage: "trash",
                    startsSection: true, isDestructive: true
                ) {
                    core.extensionCoordinator.confirmUninstall(app)
                })
        }
        if isPersistent {
            let configTitle: String
            switch app.kind {
            case .systemSettings:
                configTitle = String(localized: "Configure Setting")
            case .application:
                configTitle = String(localized: "Configure Application")
            case .extensionCommand:
                configTitle = String(localized: "Configure Extension")
            default:
                configTitle = String(localized: "Configure Command")
            }

            items.append(
                PopoverMenuItem(
                    title: configTitle,
                    systemImage: "slider.horizontal.3",
                    sectionTitle: String(localized: "Configuration"),
                    startsSection: true,
                    shortcut: "⇧⌘,"
                ) {
                    core.launcherCoordinator.configure(app: app)
                })

            if let action = app.hotKeyAction {
                if core.hotKeys.binding(for: action) != nil {
                    items.append(
                        PopoverMenuItem(
                            title: String(localized: "Change Hotkey…"),
                            systemImage: "keyboard",
                            shortcut: "⌥⌘K"
                        ) {
                            core.launcherCoordinator.beginRecordHotKey(for: app)
                        })
                    items.append(
                        PopoverMenuItem(
                            title: String(localized: "Remove Hotkey"),
                            systemImage: "xmark.circle",
                            isDestructive: true
                        ) {
                            core.hotKeys.setBinding(nil, for: action)
                            core.showMessage(String(localized: "Hotkey removed for \(app.name)"), tone: .neutral)
                        })
                } else {
                    items.append(
                        PopoverMenuItem(
                            title: String(localized: "Record Hotkey…"),
                            systemImage: "keyboard",
                            shortcut: "⌥⌘K"
                        ) {
                            core.launcherCoordinator.beginRecordHotKey(for: app)
                        })
                }
            }

            let currentAlias = core.aliases.alias(for: app.preferenceKey)
            if let currentAlias, !currentAlias.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                items.append(
                    PopoverMenuItem(
                        title: String(localized: "Change Alias…"),
                        systemImage: "character",
                        shortcut: "⇧⌘A"
                    ) {
                        core.launcherCoordinator.beginSetAlias(for: app)
                    })
                items.append(
                    PopoverMenuItem(
                        title: String(localized: "Remove Alias"),
                        systemImage: "xmark.circle",
                        isDestructive: true
                    ) {
                        core.aliases.setAlias("", for: app.preferenceKey)
                        core.showMessage(String(localized: "Alias removed for \(app.name)"), tone: .neutral)
                    })
            } else {
                items.append(
                    PopoverMenuItem(
                        title: String(localized: "Set Alias…"),
                        systemImage: "character",
                        shortcut: "⇧⌘A"
                    ) {
                        core.launcherCoordinator.beginSetAlias(for: app)
                    })
            }
        }
        return PopoverMenuContent(header: app.name, items: items)
    }

    private static func leadingItems(
        app: AppEntry, searchQuery: String, core: AppCore
    ) -> [PopoverMenuItem] {
        if app.kind == .meeting, let meeting = core.calendarCoordinator.meeting(entryID: app.id) {
            return MeetingActionsMenu.content(meeting: meeting, core: core).items
        }
        if app.kind == .customCommand, let command = core.customCommands.command(entryID: app.id) {
            return CustomCommandActionsMenu.leadingItems(
                command: command, coordinator: core.customCommandCoordinator
            ) {
                core.launcherCoordinator.launch(app, searchQuery: searchQuery)
            }
        }
        let primarySymbol =
            switch app.kind {
            case .application, .command, .extensionCommand: "list.dash.header.rectangle"
            default: "list.bullet.rectangle"
            }
        let primaryVerb: String
        if app.kind == .snippet {
            switch core.settings.snippetsDefaultAction {
            case .paste: primaryVerb = String(localized: "Paste Snippet")
            case .copy: primaryVerb = String(localized: "Copy to Clipboard")
            case .copyAndPaste: primaryVerb = String(localized: "Copy and Paste")
            }
        } else {
            primaryVerb = app.kind.descriptor.openVerb.resolved()
        }
        var items = [
            PopoverMenuItem(
                title: primaryVerb, systemImage: primarySymbol,
                shortcut: "↵"
            ) { core.launcherCoordinator.launch(app, searchQuery: searchQuery) }
        ]
        if app.kind == .snippet, let id = StoredSnippet.id(fromEntryID: app.id),
            let record = core.snippetsStore.record(id: id)
        {
            let defaultAction = core.settings.snippetsDefaultAction
            if defaultAction != .copy {
                items.append(
                    PopoverMenuItem(
                        title: String(localized: "Copy to Clipboard"), systemImage: "doc.on.doc", shortcut: "⌘C"
                    ) {
                        core.snippetCoordinator.expandSnippetFromPalette(id: record.id, action: .copy)
                    })
            }
            if defaultAction != .paste {
                items.append(
                    PopoverMenuItem(
                        title: String(localized: "Paste Snippet"), systemImage: "text.quote",
                        shortcut: defaultAction == .copy ? "⌘V" : nil
                    ) {
                        core.snippetCoordinator.expandSnippetFromPalette(id: record.id, action: .paste)
                    })
            }
            if defaultAction != .copyAndPaste {
                items.append(
                    PopoverMenuItem(
                        title: String(localized: "Copy and Paste"), systemImage: "doc.on.clipboard", shortcut: "⌥↵"
                    ) {
                        core.snippetCoordinator.expandSnippetFromPalette(id: record.id, action: .copyAndPaste)
                    })
            }
            items.append(
                PopoverMenuItem(
                    title: String(localized: "Edit Snippet"), systemImage: "pencil", shortcut: "⌘E"
                ) {
                    core.snippetCoordinator.editSnippet(record)
                })
            items.append(
                PopoverMenuItem(
                    title: String(localized: "Duplicate Snippet"), systemImage: "plus.square.on.square", shortcut: "⌘D"
                ) {
                    core.snippetCoordinator.duplicateSnippet(record)
                })
        }
        if app.canRevealInFinder {
            items.append(
                PopoverMenuItem(
                    title: String(localized: "Open With…"), systemImage: "arrow.up.forward.app", shortcut: "⌘O",
                    keepsMenuOpen: true
                ) {
                    core.launcherCoordinator.openWith(app)
                })
            items.append(
                PopoverMenuItem(
                    title: String(localized: "Show in Finder"), systemImage: "folder", shortcut: "⌘↵"
                ) {
                    core.launcherCoordinator.showInFinder(app)
                })
            items.append(
                PopoverMenuItem(
                    title: String(localized: "Show Info in Finder"), systemImage: "info.circle", shortcut: "⌘I"
                ) {
                    core.launcherCoordinator.showInfo(app)
                })
            items.append(
                PopoverMenuItem(
                    title: String(localized: "Copy File"), systemImage: "doc.on.clipboard", shortcut: "⌘C"
                ) {
                    PasteboardFiles.write(app.url, to: .general)
                    core.showMessage(String(localized: "Copied file"))
                })
            items.append(
                PopoverMenuItem(
                    title: String(localized: "Copy Path"), systemImage: "doc.on.clipboard", shortcut: "⇧⌘C"
                ) {
                    Paster.copyPlainText(app.url.path)
                    core.showMessage(String(localized: "Path copied to clipboard"), tone: .neutral)
                })
        }
        return items
    }
}

struct OpenWithCandidate: Equatable {
    let name: String
    let url: URL
    let isRecommended: Bool
    let isDefault: Bool
}

enum OpenWithMenu {
    static func candidates(
        for targetURL: URL,
        defaultApp: URL?,
        recommendedApps: [URL],
        installedApps: [(name: String, url: URL)]
    ) -> [OpenWithCandidate] {
        let normalizedTarget = targetURL.standardizedFileURL
        let normalizedDefault = defaultApp?.standardizedFileURL
        var seen = Set<URL>()
        var result: [OpenWithCandidate] = []

        func appName(for url: URL, fallback: String? = nil) -> String {
            if let fallback, !fallback.isEmpty { return fallback }
            let raw = FileManager.default.displayName(atPath: url.path)
            return raw.hasSuffix(".app") ? String(raw.dropLast(4)) : raw
        }

        func append(_ url: URL, name: String? = nil, recommended: Bool) {
            let standardized = url.standardizedFileURL
            guard standardized != normalizedTarget, seen.insert(standardized).inserted else { return }
            result.append(
                OpenWithCandidate(
                    name: appName(for: url, fallback: name),
                    url: url,
                    isRecommended: recommended,
                    isDefault: recommended && standardized == normalizedDefault
                ))
        }

        if let defaultApp {
            append(defaultApp, recommended: true)
        }
        for appURL in recommendedApps {
            append(appURL, recommended: true)
        }
        let remaining = installedApps
            .filter { !seen.contains($0.url.standardizedFileURL) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        for entry in remaining {
            append(entry.url, name: entry.name, recommended: false)
        }
        return result
    }

    @MainActor
    static func content(for targetURL: URL, core: AppCore) -> PopoverMenuContent {
        let defaultApp = NSWorkspace.shared.urlForApplication(toOpen: targetURL)
        let recommendedApps = NSWorkspace.shared.urlsForApplications(toOpen: targetURL)
        let installedApps = core.appIndex.apps
            .filter { $0.kind == .application }
            .map { ($0.name, $0.url) }
        let ranked = candidates(
            for: targetURL,
            defaultApp: defaultApp,
            recommendedApps: recommendedApps,
            installedApps: installedApps)

        let firstRecommendedIndex = ranked.firstIndex(where: \.isRecommended)
        let firstOtherIndex = ranked.firstIndex(where: { !$0.isRecommended })
        var items = ranked.enumerated().map { index, candidate in
            let sectionTitle: String? =
                if index == firstRecommendedIndex {
                    String(localized: "Recommended")
                } else if index == firstOtherIndex {
                    String(localized: "Other Applications")
                } else {
                    nil
                }
            return PopoverMenuItem(
                title: candidate.name,
                icon: .file(path: candidate.url.path),
                sectionTitle: sectionTitle,
                startsSection: index == firstOtherIndex && firstRecommendedIndex != nil,
                detail: candidate.isDefault ? String(localized: "Default") : nil
            ) {
                core.launcherCoordinator.launch(targetURL, withApplicationAt: candidate.url)
            }
        }

        if items.isEmpty {
            items.append(
                PopoverMenuItem(
                    title: String(localized: "Choose Application…"),
                    systemImage: "folder"
                ) {
                    core.launcherCoordinator.browseOpenWithPanel(for: targetURL)
                })
        }

        return PopoverMenuContent(
            header: String(localized: "Open “\(targetURL.lastPathComponent)” With"),
            items: items)
    }
}
