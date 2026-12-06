import AppKit
import SwiftUI

// The few pieces more than one Settings pane or editor needs; everything else stays feature-owned.

struct SettingsTabIcon: View {
    let systemImage: String
    var tint: Color?
    var size = Theme.Size.settingsSidebarGlyph + Theme.Spacing.xs * 2
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.paletteThemePreset) private var themePreset

    var body: some View {
        let _ = themePreset
        let resolvedTint = tint ?? Theme.Colors.settingsAccent
        let scale = size / (Theme.Size.settingsSidebarGlyph + Theme.Spacing.xs * 2)
        Image(systemName: SystemSymbolName.resolve(systemImage, isDark: colorScheme == .dark))
            .resizable()
            .scaledToFit()
            .frame(
                width: Theme.Size.settingsSidebarGlyph * scale,
                height: Theme.Size.settingsSidebarGlyph * scale
            )
            .foregroundStyle(resolvedTint)
            .padding((Theme.Spacing.xs * scale).rounded())
            .background(
                resolvedTint.opacity(0.1),
                in: RoundedRectangle(
                    cornerRadius: Theme.Radius.thumbnail * scale, style: .continuous))
    }
}

struct SettingsFeatureToggleLabel: View {
    @Environment(AppSettings.self) private var settings
    let anchor: SettingsAnchor
    let title: LocalizedStringResource
    let subtitle: LocalizedStringResource

    var body: some View {
        let _ = settings.appThemePreset
        HStack(spacing: Theme.Spacing.lg) {
            SettingsTabIcon(
                systemImage: anchor.tab.systemImage, tint: Theme.Colors.settingsAccent,
                size: Theme.Size.settingsRowIcon * 1.5)
            VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                SettingsRowTitle(anchor, title)
                    .fontWeight(.semibold)
                Text(subtitle)
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// Not `LabeledContent`: its selectable text field eats the taps a `ShortcutRecorder` needs.
struct SettingsRow<Icon: View, Trailing: View>: View {
    @Environment(AppSettings.self) private var settings
    let title: String
    var subtitle: String?
    var subtitleLineLimit = 1
    var alignment: VerticalAlignment = .center
    var labelOpacity = 1.0
    /// Set when a search result points at this row, so its title can carry the pulse.
    var anchor: SettingsAnchor?
    @ViewBuilder var icon: Icon
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: alignment, spacing: Theme.Spacing.lg) {
            icon.opacity(labelOpacity)
            VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                Group {
                    if let anchor {
                        SettingsRowTitle(anchor, verbatim: title)
                    } else {
                        Text(title)
                            .dashboardFont(size: settings.settingsRowTitleFontSize)
                    }
                }
                .lineLimit(1)
                if let subtitle {
                    Text(subtitle)
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(.secondary)
                        .lineLimit(subtitleLineLimit)
                        .fixedSize(horizontal: false, vertical: true)
                        .truncationMode(.middle)
                        .help(subtitle)
                }
            }
            .opacity(labelOpacity)
            Spacer(minLength: Theme.Spacing.lg)
            trailing
        }
    }
}

enum SettingsListMetrics {
    static let iconSize = Theme.Size.settingsRowIcon + Theme.Spacing.xs
}

extension SettingsRow where Icon == EmptyView {
    init(
        title: String, subtitle: String? = nil, subtitleLineLimit: Int = 1,
        alignment: VerticalAlignment = .center, labelOpacity: Double = 1,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.init(
            title: title, subtitle: subtitle, subtitleLineLimit: subtitleLineLimit,
            alignment: alignment, labelOpacity: labelOpacity, icon: { EmptyView() },
            trailing: trailing)
    }

    /// A fixed row a search result lands on, so its title is always szcast's own text.
    init(
        title: LocalizedStringResource, subtitle: String? = nil, subtitleLineLimit: Int = 1,
        alignment: VerticalAlignment = .center, anchor: SettingsAnchor,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.init(
            title: title.resolved(), subtitle: subtitle,
            subtitleLineLimit: subtitleLineLimit, alignment: alignment, anchor: anchor,
            icon: { EmptyView() }, trailing: trailing)
    }
}

struct SettingsScopeRow: View {
    let scope: String
    let path: String
    let isMissing: Bool
    let onRemove: () -> Void

    private var isFolder: Bool { (path as NSString).pathExtension != "app" }

    var body: some View {
        LabeledContent {
            HStack(spacing: Theme.Spacing.sm) {
                if isMissing {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .help("This location no longer exists.")
                }
                Button(action: onRemove) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove \(scope)")
            }
        } label: {
            HStack(spacing: Theme.Spacing.md) {
                Image(nsImage: IconCache.icon(forFile: path))
                    .resizable()
                    .renderingMode(.original)
                    .interpolation(.high)
                    .id(IconCache.style.generation)
                    .frame(
                        width: SettingsListMetrics.iconSize
                            - (isFolder ? Theme.Spacing.xxs + 1 : 0),
                        height: SettingsListMetrics.iconSize - (isFolder ? 1 : 0)
                    )
                    .frame(
                        width: SettingsListMetrics.iconSize,
                        height: SettingsListMetrics.iconSize
                    )
                    .accessibilityHidden(true)
                Text(scope)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(isMissing ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary))
            }
        }
    }
}

extension View {
    func settingsOptionSegment(isSelected: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.barControl, style: .continuous)
        return
            self
            .frame(
                width: Theme.Size.settingsControlHeight,
                height: Theme.Size.settingsControlHeight
            )
            .contentShape(shape)
            .background {
                shape.fill(isSelected ? Theme.Colors.controlSurface : Color.clear)
            }
    }

    /// Dims as well as disables; `.disabled` alone leaves the title at full strength.
    func settingsEnabled(_ isEnabled: Bool) -> some View {
        disabled(!isEnabled).opacity(isEnabled ? 1 : 0.45)
    }

    func settingsEditorTextField() -> some View {
        modifier(SettingsEditorTextField())
    }

    func settingsEditorTextArea(height: CGFloat) -> some View {
        modifier(SettingsEditorTextArea(height: height))
    }

    /// `controlsOnGlass: false` draws the glass behind, so a control keeps its accent colour.
    func settingsEditorPanelSurface(controlsOnGlass: Bool = true) -> some View {
        modifier(SettingsEditorPanelSurface(controlsOnGlass: controlsOnGlass))
    }

    /// The one place that says hiding a row from the launcher never unbinds its shortcut.
    func launcherVisibilityHelp() -> some View {
        help("Show in launcher. Its shortcut works either way.")
    }

    func settingsSidebarRowHighlight(isSelected: Bool, appearsActive: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: DashboardPalette.controlCornerRadius, style: .continuous)
        return listRowBackground(
            Group {
                if isSelected {
                    shape
                        .fill(appearsActive ? DashboardPalette.surfaceStrong : DashboardPalette.surfaceSoft)
                        .overlay(
                            shape.strokeBorder(
                                appearsActive ? DashboardPalette.hairline : DashboardPalette.hairlineSoft,
                                lineWidth: 1)
                        )
                        .overlay(alignment: .leading) {
                            Capsule()
                                .fill(appearsActive ? DashboardPalette.rausch : DashboardPalette.mutedSoft)
                                .frame(width: 3, height: 14)
                                .padding(.leading, 4)
                        }
                        .padding(.horizontal, Theme.Spacing.lg)
                }
            }
        )
    }
}

struct SettingsEditorHeader: View {
    let title: LocalizedStringResource
    var subtitle: LocalizedStringResource?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .dashboardFont(size: 20, weight: .semibold)
                .tracking(-0.18)
                .foregroundStyle(DashboardPalette.ink)
            if let subtitle {
                Text(subtitle)
                    .dashboardFont(size: 14)
                    .foregroundStyle(DashboardPalette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct SettingsEditorField<Content: View>: View {
    @Environment(\.settingsFontFamily) private var settingsFontFamily
    let title: LocalizedStringResource
    var labelFont: Font?
    @ViewBuilder var content: Content

    init(
        _ title: LocalizedStringResource, labelFont: Font? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.labelFont = labelFont
        self.content = content()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            Text(title)
                .font(
                    labelFont
                        ?? DashboardFonts.font(
                            size: 13,
                            weight: .medium,
                            family: settingsFontFamily ?? Theme.settingsFontFamily
                        )
                )
                .foregroundStyle(DashboardPalette.ink)
                .frame(width: 122, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            content
                .labelsHidden()
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }
}

private struct SettingsEditorTextField: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: DashboardPalette.controlCornerRadius, style: .continuous)
        content
            .textFieldStyle(.plain)
            .focusEffectDisabled()
            .dashboardFont(size: 14)
            .foregroundStyle(DashboardPalette.ink)
            .padding(.horizontal, 12)
            .frame(height: 38)
            .background(shape.fill(DashboardPalette.surfaceCard))
            .overlay(shape.strokeBorder(DashboardPalette.hairline, lineWidth: 1))
    }
}

private struct SettingsEditorTextArea: ViewModifier {
    let height: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: DashboardPalette.controlCornerRadius, style: .continuous)
        content
            .scrollContentBackground(.hidden)
            .dashboardFont(size: 14)
            .foregroundStyle(DashboardPalette.ink)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(height: height)
            .background(shape.fill(DashboardPalette.surfaceCard))
            .overlay(shape.strokeBorder(DashboardPalette.hairline, lineWidth: 1))
    }
}

private struct SettingsEditorPanelSurface: ViewModifier {
    let controlsOnGlass: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: DashboardPalette.modalCornerRadius, style: .continuous)
        content
            .labeledContentStyle(DashboardLabeledContentStyle())
            .background(WindowDragBackground())
            .background(DashboardPalette.surfaceCard, in: shape)
            .overlay(shape.strokeBorder(DashboardPalette.hairline, lineWidth: 1))
    }
}

struct FeatureSwitchSection: View {
    let anchor: SettingsAnchor
    let enableTitle: LocalizedStringResource
    var enableSubtitle: LocalizedStringResource?
    @Binding var isEnabled: Bool
    @Binding var showsInLauncher: Bool
    var showsIcon = false
    var showsHeader = true
    /// Optional line under both switches, for a behaviour the toggles do not make obvious.
    var footer: LocalizedStringResource?

    var body: some View {
        if showsHeader {
            section
        } else {
            section.settingsAnchor(anchor)
        }
    }

    private var section: some View {
        Section {
            Toggle(isOn: $isEnabled) {
                if showsIcon, let enableSubtitle {
                    SettingsFeatureToggleLabel(
                        anchor: anchor, title: enableTitle, subtitle: enableSubtitle)
                } else {
                    SettingsRowTitle(anchor, enableTitle)
                    if let enableSubtitle { Text(enableSubtitle) }
                }
            }
            Toggle("Show in launcher", isOn: $showsInLauncher)
                // The switch above stays live so the feature can always be turned back on.
                .settingsEnabled(isEnabled)
        } header: {
            if showsHeader { SettingsSectionHeader(anchor) }
        } footer: {
            if let footer {
                Text(footer)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// The filter row above a long list, shaped like a search field rather than a form text field.
struct SettingsFilterField: View {
    let prompt: LocalizedStringResource
    @Binding var query: String
    /// The plain field has no bezel: without this only the glyphs are a target.
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: Theme.Spacing.sm) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            // `prompt:` + `labelsHidden`, or the form makes the placeholder a left-column heading.
            TextField("", text: $query, prompt: Text(prompt))
                .textFieldStyle(.plain)
                .labelsHidden()
                .focused($focused)
                .pointerStyle(.horizontalText)
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.vertical, Theme.Spacing.xxs)
        .contentShape(.rect)
        .onTapGesture { focused = true }
    }
}

private struct AliasTextField: NSViewRepresentable {
    @Binding var text: String
    @Binding var focused: Bool
    let onCancel: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextView {
        let editor = NSTextView()
        editor.delegate = context.coordinator
        editor.isRichText = false
        editor.importsGraphics = false
        editor.allowsUndo = true
        editor.drawsBackground = false
        editor.backgroundColor = .clear
        editor.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        editor.textContainerInset = NSSize(width: 0, height: 5.5)
        editor.textContainer?.lineFragmentPadding = 0
        editor.textContainer?.maximumNumberOfLines = 1
        editor.textContainer?.lineBreakMode = .byTruncatingTail
        editor.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        editor.setAccessibilityRole(.textField)
        return editor
    }

    func updateNSView(_ editor: NSTextView, context: Context) {
        context.coordinator.field = self
        if editor.string != text { editor.string = text }
        editor.isEditable = isEnabled
        editor.isSelectable = isEnabled
        editor.textColor = isEnabled ? .labelColor : .disabledControlTextColor
        if !focused, editor.window?.firstResponder === editor {
            editor.window?.makeFirstResponder(nil)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var field: AliasTextField

        init(_ field: AliasTextField) {
            self.field = field
        }

        func textDidChange(_ notification: Notification) {
            guard let editor = notification.object as? NSTextView else { return }
            field.text = editor.string
        }

        func textView(
            _ textView: NSTextView, shouldChangeTextIn range: NSRange,
            replacementString: String?
        ) -> Bool {
            guard let replacementString, replacementString.contains(where: \.isNewline) else {
                return true
            }
            textView.insertText(
                String(replacementString.map { $0.isNewline ? " " : $0 }),
                replacementRange: range)
            return false
        }

        func textDidBeginEditing(_ notification: Notification) {
            field.focused = true
        }

        func textDidEndEditing(_ notification: Notification) {
            field.focused = false
        }

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            switch commandSelector {
            case #selector(NSResponder.insertNewline(_:)):
                textView.window?.makeFirstResponder(nil)
                return true
            case #selector(NSResponder.insertTab(_:)):
                textView.window?.recalculateKeyViewLoop()
                textView.window?.selectNextKeyView(textView)
                return true
            case #selector(NSResponder.insertBacktab(_:)):
                textView.window?.recalculateKeyViewLoop()
                textView.window?.selectPreviousKeyView(textView)
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                field.onCancel()
                textView.window?.makeFirstResponder(nil)
                return true
            default:
                return false
            }
        }
    }
}

/// Dressed like `ShortcutRecorder`; the persistent AppKit field preserves focus across updates.
struct AliasField: View {
    /// The owner's `preferenceKey`, taken raw so a row without an `AppEntry` can carry one too.
    let key: String
    let name: String
    @Environment(AliasStore.self) private var aliases
    @State private var draft = ""
    @State private var focused = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.menu, style: .continuous)
        HStack(spacing: Theme.Spacing.xs) {
            ZStack(alignment: .leading) {
                if draft.isEmpty {
                    Text("Add Alias")
                        .font(Theme.Typography.keyCap)
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                AliasTextField(text: $draft, focused: $focused, onCancel: revert)
                    .focusEffectDisabled()
                    // The pane's `releasesFocusOnOutsideClick` resigns; this catches it landing.
                    .onChange(of: focused) { _, now in
                        if !now { commit() }
                    }
            }
            if !draft.isEmpty {
                Button(action: clear) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear alias for \(name)")
            }
        }
        .onAppear { draft = aliases.alias(for: key) ?? "" }
        // A backup import replaces the table out from under an unfocused row.
        .onChange(of: aliases.revision) { _, _ in
            if !focused { draft = aliases.alias(for: key) ?? "" }
        }
        // A reused table row hands the field another entry; unsaved text belongs to the old one.
        .onChange(of: key) { old, new in
            if focused {
                aliases.setAlias(draft, for: old)
                focused = false
            }
            draft = aliases.alias(for: new) ?? ""
        }
        .padding(.horizontal, Theme.Spacing.sm + 1)
        .frame(width: Theme.Size.shortcutRecorder, height: 24)
        .background(shape.fill(Theme.Colors.cardFill))
        .overlay(shape.strokeBorder(Theme.Colors.cardStroke, lineWidth: 1))
        .clipShape(shape)
        .accessibilityLabel("Alias for \(name)")
    }

    /// The one commit path — ↵ or focus landing elsewhere; a blank draft removes the alias.
    private func commit() {
        aliases.setAlias(draft, for: key)
        draft = aliases.alias(for: key) ?? ""
    }

    private func revert() {
        draft = aliases.alias(for: key) ?? ""
        focused = false
    }

    private func clear() {
        draft = ""
        commit()
    }
}

extension AliasField {
    init(entry: AppEntry) {
        self.init(key: entry.preferenceKey, name: entry.name)
    }
}

// MARK: - Unified Dashboard Components

enum DashboardCardMotion {
    static let pop = Animation.spring(response: 0.22, dampingFraction: 0.80)
    static let gentle = Animation.easeOut(duration: 0.16)
}

struct DashboardBentoStatCard: View {
    @Environment(\.paletteThemePreset) private var themePreset
    let eyebrow: String
    let title: String
    let statusText: String
    let statusColor: Color
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        let _ = themePreset
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Text(eyebrow)
                        .dashboardFont(size: 10, weight: .bold)
                        .tracking(0.4)
                        .foregroundStyle(DashboardPalette.muted)
                    Spacer()
                    Circle()
                        .fill(statusColor)
                        .frame(width: 6, height: 6)
                }

                Text(title)
                    .dashboardFont(size: 14, weight: .semibold)
                    .foregroundStyle(DashboardPalette.ink)
                    .lineLimit(1)

                Text(statusText)
                    .dashboardFont(size: 11)
                    .foregroundStyle(DashboardPalette.muted)
                    .lineLimit(1)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DashboardPalette.surfaceCard)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        isSelected
                            ? DashboardPalette.rausch
                            : (isHovered ? DashboardPalette.hairlineHover : DashboardPalette.hairline),
                        lineWidth: isSelected ? 1.5 : 1
                    )
            )
            .scaleEffect(isHovered ? 1.01 : 1.0)
            .shadow(
                color: isHovered ? DashboardPalette.hoverShadow : .clear,
                radius: isHovered ? 8 : 0,
                x: 0,
                y: isHovered ? 4 : 0
            )
        }
        .buttonStyle(.plain)
        .animation(DashboardCardMotion.pop, value: isHovered)
        .onHover { isHovered = $0 }
    }
}

struct DashboardUnderlineTab: View {
    @Environment(\.paletteThemePreset) private var themePreset
    let title: String
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        let _ = themePreset
        Button(action: action) {
            VStack(spacing: 8) {
                Text(title)
                    .dashboardFont(size: 13, weight: isSelected ? .semibold : .medium)
                    .foregroundStyle(
                        isSelected ? DashboardPalette.ink : (isHovered ? DashboardPalette.body : DashboardPalette.muted)
                    )
                Rectangle()
                    .fill(isSelected ? DashboardPalette.ink : Color.clear)
                    .frame(height: 2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

struct SettingsInteractiveCard<Content: View>: View {
    @Environment(\.paletteThemePreset) private var themePreset
    let isActive: Bool
    @ViewBuilder let content: () -> Content

    @State private var isHovered = false

    var body: some View {
        let _ = themePreset
        content()
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(DashboardPalette.surfaceCard)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        isActive
                            ? DashboardPalette.rausch
                            : (isHovered ? DashboardPalette.hairlineHover : DashboardPalette.hairline),
                        lineWidth: isActive ? 1.5 : 1
                    )
            )
            .offset(y: isHovered ? -1.5 : 0)
            .shadow(
                color: isHovered ? DashboardPalette.hoverShadow : .clear,
                radius: isHovered ? 8 : 0,
                x: 0,
                y: isHovered ? 4 : 0
            )
            .animation(DashboardCardMotion.pop, value: isHovered)
            .onHover { isHovered = $0 }
    }
}

struct DashboardSecondaryPillButton<Label: View>: View {
    @Environment(\.paletteThemePreset) private var themePreset
    let disabled: Bool
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    @State private var isHovered = false

    init(disabled: Bool = false, action: @escaping () -> Void, @ViewBuilder label: @escaping () -> Label) {
        self.disabled = disabled
        self.action = action
        self.label = label
    }

    var body: some View {
        let _ = themePreset
        Button(action: action) {
            label()
                .dashboardFont(size: 12, weight: .medium)
                .foregroundStyle(disabled ? DashboardPalette.muted : DashboardPalette.ink)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(
                    Capsule().fill(isHovered && !disabled ? DashboardPalette.surfaceStrong : DashboardPalette.surfaceSoft)
                )
                .overlay(Capsule().strokeBorder(DashboardPalette.hairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.55 : 1)
        .onHover { isHovered = $0 }
    }
}

extension DashboardSecondaryPillButton where Label == Text {
    init(_ title: String, disabled: Bool = false, action: @escaping () -> Void) {
        self.init(disabled: disabled, action: action) { Text(title) }
    }
}

struct DashboardPrimaryPillButton<Label: View>: View {
    @Environment(\.paletteThemePreset) private var themePreset
    let disabled: Bool
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    @State private var isHovered = false

    init(disabled: Bool = false, action: @escaping () -> Void, @ViewBuilder label: @escaping () -> Label) {
        self.disabled = disabled
        self.action = action
        self.label = label
    }

    var body: some View {
        let _ = themePreset
        Button(action: action) {
            label()
                .dashboardFont(size: 12, weight: .semibold)
                .foregroundStyle(DashboardPalette.onAccent)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(
                    Capsule().fill(
                        disabled
                            ? DashboardPalette.rausch.opacity(0.45)
                            : (isHovered ? DashboardPalette.rauschPressed : DashboardPalette.rausch)
                    )
                )
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .onHover { isHovered = $0 }
    }
}

extension DashboardPrimaryPillButton where Label == Text {
    init(_ title: String, disabled: Bool = false, action: @escaping () -> Void) {
        self.init(disabled: disabled, action: action) { Text(title) }
    }
}

struct DashboardCircleIconButton: View {
    @Environment(\.paletteThemePreset) private var themePreset
    let systemImage: String
    let helpText: String
    var tint: Color?
    var disabled = false
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        let _ = themePreset
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(disabled ? DashboardPalette.muted : (tint ?? DashboardPalette.ink))
                .frame(width: 28, height: 28)
                .background(
                    Circle().fill(isHovered && !disabled ? DashboardPalette.surfaceStrong : DashboardPalette.surfaceSoft)
                )
                .overlay(Circle().strokeBorder(DashboardPalette.hairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.5 : 1)
        .help(helpText)
        .accessibilityLabel(helpText)
        .onHover { isHovered = $0 }
    }
}

struct DashboardStatusBadge: View {
    @Environment(\.paletteThemePreset) private var themePreset

    enum Style {
        case rausch
        case rauschSoft
        case greenSoft
        case amberSoft
        case neutral
    }

    let text: String
    let style: Style

    var body: some View {
        let _ = themePreset
        Text(text)
            .dashboardFont(size: 10, weight: .semibold)
            .foregroundStyle(foreground)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(background))
    }

    private var foreground: Color {
        switch style {
        case .rausch: DashboardPalette.onAccent
        case .rauschSoft: DashboardPalette.rausch
        case .greenSoft: DashboardPalette.liveGreen
        case .amberSoft: DashboardPalette.rawAmber
        case .neutral: DashboardPalette.muted
        }
    }

    private var background: Color {
        switch style {
        case .rausch: DashboardPalette.rausch
        case .rauschSoft: DashboardPalette.rauschSoft
        case .greenSoft: DashboardPalette.liveGreen.opacity(0.14)
        case .amberSoft: DashboardPalette.rawAmber.opacity(0.14)
        case .neutral: DashboardPalette.surfaceSoft
        }
    }
}

struct DashboardAnchorHeader<Trailing: View>: View {
    let anchor: SettingsAnchor
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            SettingsSectionHeader(anchor)
                .dashboardFont(size: 18, weight: .semibold)
                .foregroundStyle(DashboardPalette.ink)
            Spacer()
            trailing()
        }
    }
}

struct DashboardAnchorTrailingText: View {
    let text: String?

    var body: some View {
        if let text {
            Text(text)
                .dashboardFont(size: 12)
                .foregroundStyle(DashboardPalette.muted)
        }
    }
}

extension DashboardAnchorHeader where Trailing == DashboardAnchorTrailingText {
    init(anchor: SettingsAnchor, trailingText: String?) {
        self.init(anchor: anchor) {
            DashboardAnchorTrailingText(text: trailingText)
        }
    }
}

struct DashboardSearchPill<Accessory: View>: View {
    let placeholder: String
    @Binding var text: String
    var clearAccessibilityLabel: String = String(localized: "Clear search")
    @ViewBuilder let accessory: () -> Accessory

    init(
        _ placeholder: String,
        text: Binding<String>,
        clearAccessibilityLabel: String = String(localized: "Clear search"),
        @ViewBuilder accessory: @escaping () -> Accessory
    ) {
        self.placeholder = placeholder
        _text = text
        self.clearAccessibilityLabel = clearAccessibilityLabel
        self.accessory = accessory
    }

    @Environment(\.paletteThemePreset) private var themePreset

    var body: some View {
        let _ = themePreset
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(DashboardPalette.muted)

            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .dashboardFont(size: 13)
                .foregroundStyle(DashboardPalette.ink)

            accessory()

            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(DashboardPalette.onAccent)
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(DashboardPalette.rausch))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(clearAccessibilityLabel)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 42)
        .background(DashboardPalette.surfaceCard)
        .clipShape(Capsule())
        .overlay(Capsule().strokeBorder(DashboardPalette.hairline, lineWidth: 1))
    }
}

extension DashboardSearchPill where Accessory == EmptyView {
    init(
        _ placeholder: String,
        text: Binding<String>,
        clearAccessibilityLabel: String = String(localized: "Clear search")
    ) {
        self.init(placeholder, text: text, clearAccessibilityLabel: clearAccessibilityLabel) {
            EmptyView()
        }
    }
}

struct DashboardToggleRow<Title: View>: View {
    @Environment(\.paletteThemePreset) private var themePreset
    @Binding var isOn: Bool
    let subtitle: String?
    @ViewBuilder let title: () -> Title

    init(isOn: Binding<Bool>, subtitle: String? = nil, @ViewBuilder title: @escaping () -> Title) {
        _isOn = isOn
        self.subtitle = subtitle
        self.title = title
    }

    var body: some View {
        let _ = themePreset
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                title()
                    .dashboardFont(size: 13, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                if let subtitle {
                    Text(subtitle)
                        .dashboardFont(size: 11)
                        .foregroundStyle(DashboardPalette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(DashboardPalette.switchTint)
                .controlSize(.small)
        }
    }
}

struct DashboardLabeledRow<Label: View, Control: View>: View {
    @ViewBuilder let label: () -> Label
    @ViewBuilder let control: () -> Control

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                label()
            }
            Spacer(minLength: 12)
            control()
        }
    }
}

// MARK: - Unified Settings Card & Form Primitives

/// Soft horizontal rule separating rows inside a Settings card (`1px #EBEBEB` light).
struct DashboardDivider: View {
    @Environment(\.paletteThemePreset) private var themePreset

    var body: some View {
        let _ = themePreset
        Rectangle()
            .fill(DashboardPalette.hairlineSoft)
            .frame(height: 1)
    }
}

/// Unified scrolling page shell replacing stock macOS `.formStyle(.grouped)` panes.
struct DashboardSettingsPage<Content: View>: View {
    @Environment(\.paletteThemePreset) private var themePreset
    let tab: SettingsTab
    var spacing: CGFloat = 20
    var maxContentWidth: CGFloat? = 960
    @ViewBuilder let content: () -> Content

    var body: some View {
        let _ = themePreset
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: spacing) {
                content()
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
            .frame(maxWidth: maxContentWidth, alignment: .topLeading)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(DashboardPalette.canvas)
        .labeledContentStyle(DashboardLabeledContentStyle())
        .settingsScrollTarget(tab)
    }
}

private struct DashboardLabeledContentStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .center, spacing: 12) {
            configuration.label
            Spacer(minLength: 12)
            configuration.content
        }
    }
}

/// Editorial page header (`display-lg` 22pt medium, `-0.44` tracking, calm muted subtitle).
struct DashboardPageHeader<Trailing: View>: View {
    @Environment(\.paletteThemePreset) private var themePreset
    let title: LocalizedStringResource
    var subtitle: LocalizedStringResource?
    var badge: String?
    @ViewBuilder let trailing: () -> Trailing

    init(
        _ title: LocalizedStringResource,
        subtitle: LocalizedStringResource? = nil,
        badge: String? = nil,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.title = title
        self.subtitle = subtitle
        self.badge = badge
        self.trailing = trailing
    }

    var body: some View {
        let _ = themePreset
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(title)
                        .dashboardFont(size: 22, weight: .medium)
                        .tracking(-0.44)
                        .foregroundStyle(DashboardPalette.ink)
                    if let badge {
                        DashboardStatusBadge(text: badge, style: .neutral)
                    }
                }
                if let subtitle {
                    Text(subtitle)
                        .dashboardFont(size: 13)
                        .foregroundStyle(DashboardPalette.muted)
                }
            }
            Spacer(minLength: 12)
            trailing()
        }
    }
}

extension DashboardPageHeader where Trailing == EmptyView {
    init(
        _ title: LocalizedStringResource,
        subtitle: LocalizedStringResource? = nil,
        badge: String? = nil
    ) {
        self.init(title, subtitle: subtitle, badge: badge) { EmptyView() }
    }
}

/// Rounded `14pt` white/dark-companion card container with optional Search/Anchor header and footer.
struct DashboardSettingsCard<Content: View>: View {
    @Environment(\.paletteThemePreset) private var themePreset
    var anchor: SettingsAnchor?
    var title: LocalizedStringResource?
    var trailingText: String?
    var footer: LocalizedStringResource?
    var padding: CGFloat = 16
    var spacing: CGFloat = 12
    @ViewBuilder let content: () -> Content

    var body: some View {
        let _ = themePreset
        VStack(alignment: .leading, spacing: 10) {
            if let anchor {
                DashboardAnchorHeader(anchor: anchor, trailingText: trailingText)
            } else if let title {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(title)
                        .dashboardFont(size: 16, weight: .semibold)
                        .foregroundStyle(DashboardPalette.ink)
                    Spacer(minLength: 0)
                    if let trailingText {
                        Text(trailingText)
                            .dashboardFont(size: 11, weight: .medium)
                            .foregroundStyle(DashboardPalette.muted)
                    }
                }
            }

            VStack(alignment: .leading, spacing: spacing) {
                content()
            }
            .dashboardSurfaceCard(padding: padding, alignment: .leading)

            if let footer {
                Text(footer)
                    .dashboardFont(size: 12)
                    .foregroundStyle(DashboardPalette.muted)
            }
        }
        .modifier(OptionalSettingsAnchor(anchor: anchor))
    }
}

private struct OptionalSettingsAnchor: ViewModifier {
    let anchor: SettingsAnchor?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let anchor {
            content.settingsAnchor(anchor)
        } else {
            content
        }
    }
}

/// Card replacement for legacy `FeatureSwitchSection`: feature toggle + optional "Show in launcher" row.
struct DashboardFeatureSwitchCard: View {
    @Environment(\.paletteThemePreset) private var themePreset
    let anchor: SettingsAnchor
    let enableTitle: LocalizedStringResource
    var enableSubtitle: LocalizedStringResource?
    @Binding var isEnabled: Bool
    var showsInLauncher: Binding<Bool>?
    var showsIcon = true
    var showsHeader = true
    var footer: LocalizedStringResource?

    var body: some View {
        let _ = themePreset
        VStack(alignment: .leading, spacing: 10) {
            if showsHeader {
                DashboardAnchorHeader(
                    anchor: anchor,
                    trailingText: isEnabled ? String(localized: "Enabled") : String(localized: "Disabled")
                )
            }

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    if showsIcon {
                        SettingsTabIcon(
                            systemImage: anchor.tab.systemImage,
                            tint: isEnabled ? DashboardPalette.rausch : DashboardPalette.muted
                        )
                    }
                    if let enableSubtitle {
                        SettingsFeatureToggleLabel(
                            anchor: anchor,
                            title: enableTitle,
                            subtitle: enableSubtitle
                        )
                    } else {
                        SettingsRowTitle(anchor, enableTitle)
                            .foregroundStyle(DashboardPalette.ink)
                    }
                    Spacer(minLength: 12)
                    DashboardStatusBadge(
                        text: isEnabled ? String(localized: "Active") : String(localized: "Off"),
                        style: isEnabled ? .greenSoft : .neutral
                    )
                    Toggle("", isOn: $isEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(DashboardPalette.switchTint)
                }

                if let showsInLauncher {
                    DashboardDivider()
                    SettingsRow(title: "Show in launcher", anchor: anchor) {
                        Toggle("Show in launcher", isOn: showsInLauncher)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .tint(DashboardPalette.switchTint)
                    }
                    .settingsEnabled(isEnabled)
                }
            }
            .dashboardSurfaceCard(padding: 16, alignment: .leading)

            if let footer {
                Text(footer)
                    .dashboardFont(size: 12)
                    .foregroundStyle(DashboardPalette.muted)
            }
        }
        .settingsAnchor(anchor)
    }
}

/// Card replacement for `LauncherCategorySwitchSection`.
struct LauncherCategorySwitchCard: View {
    @Environment(\.paletteThemePreset) private var themePreset
    let anchor: SettingsAnchor
    let title: LocalizedStringResource
    let subtitle: LocalizedStringResource
    @Binding var showsInLauncher: Bool

    var body: some View {
        let _ = themePreset
        DashboardSettingsCard(
            anchor: anchor,
            trailingText: showsInLauncher ? String(localized: "Shown") : String(localized: "Hidden")
        ) {
            HStack(spacing: 12) {
                SettingsTabIcon(
                    systemImage: anchor.tab.systemImage,
                    tint: showsInLauncher ? DashboardPalette.rausch : DashboardPalette.muted
                )
                SettingsFeatureToggleLabel(
                    anchor: anchor,
                    title: title,
                    subtitle: subtitle
                )
                Spacer(minLength: 12)
                Toggle("", isOn: $showsInLauncher)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(DashboardPalette.switchTint)
            }
        }
    }
}

/// Card replacement for `FeatureCommandsSection`.
struct FeatureCommandsCard: View {
    let owner: SettingsTab
    let anchor: SettingsAnchor
    var excluding: Set<CommandID> = []
    var footer: LocalizedStringResource?

    var body: some View {
        let entries = CommandCatalog.entries(ownedBy: owner).filter { entry in
            !excluding.contains { $0.rawValue == entry.id }
        }
        DashboardSettingsCard(
            anchor: anchor,
            trailingText: "\(entries.count)",
            footer: footer,
            padding: 16,
            spacing: 0
        ) {
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                if index > 0 {
                    DashboardDivider()
                        .padding(.vertical, 8)
                }
                FeatureCommandRow(entry: entry)
            }
        }
    }
}

/// Desktop-scaled brand button styles (`8pt` radius, crisp Ink/Coral-Rose/Outline states).
enum DashboardButtonKind {
    case primary
    case secondary
    case ink
    case destructive
    case tertiaryLink
}

struct DashboardActionButtonStyle: ButtonStyle {
    let kind: DashboardButtonKind
    var compact = false
    var fillsWidth = false

    func makeBody(configuration: Configuration) -> some View {
        DashboardButtonBody(
            configuration: configuration,
            kind: kind,
            compact: compact,
            fillsWidth: fillsWidth
        )
    }
}

private struct DashboardButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let kind: DashboardButtonKind
    let compact: Bool
    let fillsWidth: Bool

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.settingsFontFamily) private var settingsFontFamily
    @Environment(\.paletteThemePreset) private var themePreset
    @State private var isHovered = false

    var body: some View {
        let _ = themePreset
        let height: CGFloat = compact ? 28 : (fillsWidth ? 38 : 34)
        let horizontalPadding: CGFloat = kind == .tertiaryLink ? 4 : (compact ? 12 : 16)
        configuration.label
            .font(
                DashboardFonts.font(
                    size: compact ? 12 : (fillsWidth ? 14 : 13),
                    weight: fontWeight,
                    family: settingsFontFamily ?? Theme.settingsFontFamily
                )
            )
            .foregroundStyle(foreground)
            .underline(kind == .tertiaryLink && isHovered, color: DashboardPalette.ink)
            .padding(.horizontal, horizontalPadding)
            .frame(maxWidth: fillsWidth ? .infinity : nil)
            .frame(height: kind == .tertiaryLink ? nil : height)
            .background(background)
            .clipShape(RoundedRectangle(cornerRadius: DashboardPalette.controlCornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: DashboardPalette.controlCornerRadius, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: borderWidth)
            )
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
            .animation(DashboardCardMotion.gentle, value: isHovered)
    }

    private var fontWeight: Font.Weight {
        switch kind {
        case .primary, .ink, .destructive: .semibold
        case .secondary, .tertiaryLink: .medium
        }
    }

    private var foreground: Color {
        switch kind {
        case .primary:
            return DashboardPalette.onAccent
        case .ink:
            return isEnabled ? DashboardPalette.selectedSegmentInk : DashboardPalette.muted
        case .destructive:
            return Color.white
        case .secondary, .tertiaryLink:
            return isEnabled ? DashboardPalette.ink : DashboardPalette.mutedSoft
        }
    }

    private var background: Color {
        switch kind {
        case .primary:
            if !isEnabled { return DashboardPalette.rauschDisabled }
            return (configuration.isPressed || isHovered)
                ? DashboardPalette.rauschPressed
                : DashboardPalette.rausch
        case .ink:
            if !isEnabled { return DashboardPalette.surfaceStrong }
            return configuration.isPressed
                ? DashboardPalette.ink.opacity(0.85)
                : (isHovered ? DashboardPalette.selectedSegmentBg.opacity(0.9) : DashboardPalette.selectedSegmentBg)
        case .destructive:
            if !isEnabled { return DashboardPalette.errorText.opacity(0.35) }
            return (configuration.isPressed || isHovered)
                ? DashboardPalette.errorText.opacity(0.88)
                : DashboardPalette.errorText
        case .secondary:
            if !isEnabled { return DashboardPalette.surfaceSoft }
            return (configuration.isPressed || isHovered)
                ? DashboardPalette.surfaceSoft
                : DashboardPalette.surfaceCard
        case .tertiaryLink:
            return .clear
        }
    }

    private var borderColor: Color {
        switch kind {
        case .secondary:
            return isEnabled
                ? (isHovered ? DashboardPalette.ink : DashboardPalette.borderStrong)
                : DashboardPalette.hairline
        case .primary, .ink, .destructive, .tertiaryLink:
            return .clear
        }
    }

    private var borderWidth: CGFloat {
        kind == .secondary ? 1 : 0
    }
}

extension ButtonStyle where Self == DashboardActionButtonStyle {
    static var brandPrimary: DashboardActionButtonStyle {
        DashboardActionButtonStyle(kind: .primary)
    }

    static var brandSecondary: DashboardActionButtonStyle {
        DashboardActionButtonStyle(kind: .secondary)
    }

    static var brandInk: DashboardActionButtonStyle {
        DashboardActionButtonStyle(kind: .ink)
    }

    static var brandDestructive: DashboardActionButtonStyle {
        DashboardActionButtonStyle(kind: .destructive)
    }

    static var brandTertiaryLink: DashboardActionButtonStyle {
        DashboardActionButtonStyle(kind: .tertiaryLink)
    }

    static func brandPrimary(compact: Bool) -> DashboardActionButtonStyle {
        DashboardActionButtonStyle(kind: .primary, compact: compact)
    }

    static func brandSecondary(compact: Bool) -> DashboardActionButtonStyle {
        DashboardActionButtonStyle(kind: .secondary, compact: compact)
    }

    static func brandInk(compact: Bool) -> DashboardActionButtonStyle {
        DashboardActionButtonStyle(kind: .ink, compact: compact)
    }

    static func brandDestructive(compact: Bool) -> DashboardActionButtonStyle {
        DashboardActionButtonStyle(kind: .destructive, compact: compact)
    }

    static func brandPrimary(fillsWidth: Bool) -> DashboardActionButtonStyle {
        DashboardActionButtonStyle(kind: .primary, fillsWidth: fillsWidth)
    }

    static func brandSecondary(fillsWidth: Bool) -> DashboardActionButtonStyle {
        DashboardActionButtonStyle(kind: .secondary, fillsWidth: fillsWidth)
    }

    static func brandInk(fillsWidth: Bool) -> DashboardActionButtonStyle {
        DashboardActionButtonStyle(kind: .ink, fillsWidth: fillsWidth)
    }

    static func brandDestructive(fillsWidth: Bool) -> DashboardActionButtonStyle {
        DashboardActionButtonStyle(kind: .destructive, fillsWidth: fillsWidth)
    }
}

/// Clean input chrome: `8pt` radius, `1px` resting stroke, `2px` ink focus border.
private struct DashboardTextInputModifier: ViewModifier {
    @Environment(\.paletteThemePreset) private var themePreset
    let isFocused: Bool
    let height: CGFloat

    func body(content: Content) -> some View {
        let _ = themePreset
        let shape = RoundedRectangle(cornerRadius: DashboardPalette.controlCornerRadius, style: .continuous)
        content
            .textFieldStyle(.plain)
            .focusEffectDisabled()
            .padding(.horizontal, 12)
            .frame(height: height)
            .background(shape.fill(DashboardPalette.surfaceCard))
            .overlay(
                shape.strokeBorder(
                    isFocused ? DashboardPalette.ink : DashboardPalette.hairline,
                    lineWidth: isFocused ? 2 : 1
                )
            )
    }
}

extension View {
    func dashboardTextInput(isFocused: Bool = false, compact: Bool = false) -> some View {
        modifier(DashboardTextInputModifier(isFocused: isFocused, height: compact ? 32 : 36))
    }

    func dashboardFont(size: CGFloat, weight: Font.Weight = .regular) -> some View {
        modifier(DashboardFontModifier(size: size, weight: weight))
    }

    func dashboardJakartaFont(size: CGFloat, weight: Font.Weight = .regular) -> some View {
        font(DashboardFonts.plusJakartaSans(size: size, weight: weight))
    }
}

enum DashboardFonts {
    static func font(
        size: CGFloat,
        weight: Font.Weight = .regular,
        family: String? = Theme.settingsFontFamily
    ) -> Font {
        if let family, !family.isEmpty {
            return .custom(family, size: size).weight(weight)
        }
        return .system(size: size, weight: weight)
    }

    static func plusJakartaSans(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .custom(BundledFontCatalog.plusJakartaSans, size: size).weight(weight)
    }
}

private struct DashboardFontModifier: ViewModifier {
    @Environment(\.settingsFontFamily) private var settingsFontFamily
    let size: CGFloat
    let weight: Font.Weight

    func body(content: Content) -> some View {
        content.font(
            DashboardFonts.font(
                size: size,
                weight: weight,
                family: settingsFontFamily ?? Theme.settingsFontFamily
            )
        )
    }
}

extension EnvironmentValues {
    @Entry var settingsFontFamily: String?
}

/// Shared picker menu options keeping System Default first and bundled optional fonts featured.
struct BundledFontPickerOptions: View {
    var systemDefaultTitle: String = String(localized: "System Default")

    var body: some View {
        Text(systemDefaultTitle).tag(nil as String?)
        let featured = BundledFontCatalog.featuredAvailableFamilies()
        if !featured.isEmpty {
            Divider()
            ForEach(featured, id: \.self) { family in
                Text("\(family) (Bundled)").tag(Optional(family))
            }
        }
        Divider()
        ForEach(BundledFontCatalog.systemAvailableFamilies(), id: \.self) { family in
            Text(family).tag(Optional(family))
        }
    }
}
