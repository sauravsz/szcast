import AppKit
import SwiftUI

/// React owns the values; every edit dispatches back and the re-render draws it.
struct ExtensionFormView: View {
    private var form: ExtensionFormMetrics { ExtensionFormMetrics(scale: metrics.scale) }
    @Environment(\.metrics) private var metrics
    let screen: ExtensionScreen
    let assetsPath: String?
    /// The focused field, as the flat index the palette navigates with.
    let selection: Int
    var initialFocus: Int?
    let scroll: ScrollIntent
    let onSelect: (Int) -> Void
    let onChange: (RenderNode, Any) -> Void
    let onSubmit: () -> Void
    /// Told when a control owns the keyboard, so a bare backspace edits instead of backing out.
    @Environment(PaletteState.self) private var palette
    @FocusState private var focused: Int?

    private var labelWidth: CGFloat {
        form.labelWidth(for: metrics.size.panelWidth, gap: metrics.spacing.md)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: form.rowSpacing) {
                    ForEach(screen.fields) { field in
                        row(field)
                    }
                }
                // Centred as a block; the label column and controls keep their own widths.
                .frame(maxWidth: .infinity)
                .padding(.vertical, form.formVerticalPadding)
                // Behind the fields, so a press on bare form closes an open list as a menu's does.
                .background {
                    Color.clear.contentShape(Rectangle())
                        .onTapGesture { palette.dismissControlList() }
                        .onRightClick { palette.dismissControlList() }
                }
                .hideNativeScrollers()
                .scrollOriginAnchor()
            }
            .edgeDissolve()
            .thinScrollbar()
            .scrollFollowsSelection(
                scroll, row: focusedRowID, atOrigin: selection == 0, proxy: proxy)
        }
        // A form arrives with restored pop focus when returning, or its own autoFocus field when fresh.
        .onAppear {
            if let target = ExtensionFormField.initialFocusIndex(
                initialFocus: initialFocus,
                autoFocusedField: screen.autoFocusedField,
                itemCount: screen.items.count)
            {
                focus(target)
            }
        }
        .onDisappear { palette.noteEditingField(false) }
        // The palette moves the selection with ↑/↓ and ⇥; focus follows it, and a click leads it.
        .onChange(of: selection) { focus(selection) }
        .onChange(of: focused) { _, field in
            palette.noteEditingField(field != nil)
            if let field, field != selection { onSelect(field) }
        }
    }

    private func focus(_ index: Int) {
        guard screen.items.indices.contains(index) else { return }
        focused = index
        if index != selection { onSelect(index) }
    }

    private var focusedRowID: String? {
        screen.items.indices.contains(selection) ? screen.items[selection].id : nil
    }

    @ViewBuilder
    private func row(_ field: RenderNode) -> some View {
        if let item = screen.focusItem(for: field) {
            fieldView(field, index: item.index)
                .id(item.id)
                .selectionFrame(item.index == selection)
        } else {
            fieldView(field, index: nil)
        }
    }

    /// `index` is nil for a field nothing lands on — a separator, a description, an accessory.
    @ViewBuilder
    private func fieldView(_ field: RenderNode, index: Int?) -> some View {
        switch field.type {
        case "Form.Separator":
            Rectangle()
                .fill(Theme.Colors.separator)
                .frame(maxWidth: .infinity, minHeight: 1, maxHeight: 1)
                .padding(.vertical, form.separatorSpacing)

        case "Form.Description":
            labelled(field, showTitle: field.string("title") != nil) {
                Text(field.string("text") ?? "")
                    .font(metrics.typography.rowTrailing)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    // Bare text still takes a control's height, so its label sits level.
                    .padding(.vertical, form.verticalInset)
                    .frame(minHeight: form.controlHeight, alignment: .leading)
            }

        case "Form.TextField", "Form.PasswordField":
            labelled(field) {
                ExtensionTextField(
                    node: field, secure: field.type == "Form.PasswordField", index: index,
                    focus: $focused, onChange: onChange, onSubmit: onSubmit)
            }

        case "Form.TextArea":
            labelled(field) {
                ExtensionTextArea(
                    node: field, index: index, focus: $focused, onChange: onChange,
                    onSubmit: onSubmit)
            }

        case "Form.Checkbox":
            labelled(field, showTitle: field.string("title") != nil) {
                ExtensionCheckbox(
                    node: field, index: index, focus: $focused, onChange: onChange,
                    onSubmit: onSubmit)
            }

        case "Form.Dropdown":
            labelled(field) {
                ExtensionPickerField(
                    items: ExtensionPickerItem.items(in: field),
                    chosen: [field.string("value") ?? ""].filter { !$0.isEmpty },
                    placeholder: field.string("placeholder") ?? String(localized: "Select…"),
                    title: field.string("title") ?? String(localized: "Dropdown"),
                    info: field.string("info"),
                    error: field.string("error"),
                    assetsPath: assetsPath,
                    allowsMultipleSelection: false,
                    index: index, focus: $focused,
                    onChange: { onChange(field, $0.first ?? "") }, onSubmit: onSubmit)
            }

        case "Form.TagPicker":
            labelled(field) {
                ExtensionPickerField(
                    items: ExtensionPickerItem.items(in: field),
                    chosen: field.array("value").compactMap(\.stringValue),
                    placeholder: field.string("placeholder") ?? String(localized: "Select…"),
                    title: field.string("title") ?? String(localized: "Tags"),
                    info: field.string("info"),
                    error: field.string("error"),
                    assetsPath: assetsPath,
                    allowsMultipleSelection: true,
                    index: index, focus: $focused,
                    onChange: { onChange(field, $0) }, onSubmit: onSubmit)
            }

        case "Form.DatePicker":
            labelled(field) {
                ExtensionDateField(
                    node: field, index: index, focus: $focused, onChange: onChange,
                    onSubmit: onSubmit)
            }

        case "Form.FilePicker":
            labelled(field) {
                ExtensionFilePicker(
                    node: field, index: index, focus: $focused, onChange: onChange,
                    onSubmit: onSubmit)
            }

        case "Form.LinkAccessory":
            EmptyView()

        default:
            labelled(field) {
                Text("\(field.type) isn't supported yet")
                    .font(metrics.typography.rowTrailing)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// Labels sit left of controls without moving the control away from the palette centre.
    @ViewBuilder
    private func labelled<Content: View>(
        _ field: RenderNode, showTitle: Bool = true, @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(alignment: .top, spacing: metrics.spacing.md) {
            HStack(spacing: metrics.spacing.xxs) {
                Spacer(minLength: 0)
                Text(showTitle ? (field.string("title") ?? "") : "")
                    .font(metrics.typography.rowTrailing)
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .multilineTextAlignment(.trailing)
                if let info = field.string("info"), !info.isEmpty {
                    Image(systemName: "info.circle")
                        .font(metrics.typography.disclosure)
                        .foregroundStyle(Theme.Colors.textTertiary)
                        .tooltip(info)
                        // The control carries this text as its hint, so the glyph is decoration.
                        .accessibilityHidden(true)
                }
            }
            .frame(width: labelWidth, alignment: .trailing)
            // Centred on a control's height but free to grow, so a long label wraps.
            .frame(minHeight: form.controlHeight)

            VStack(alignment: .leading, spacing: metrics.spacing.xs) {
                content()
                if let error = field.string("error"), !error.isEmpty {
                    Text(error)
                        .font(metrics.typography.rowTrailing)
                        .foregroundStyle(DashboardPalette.errorText)
                        // Spoken by the control it belongs to, so this text is its echo.
                        .accessibilityHidden(true)
                }
            }
        }
        // Leading, so content narrower than a control can't pull its label towards the centre.
        .frame(
            width: labelWidth + metrics.spacing.md
                + form.controlWidth,
            alignment: .leading
        )
        .frame(maxWidth: .infinity)
        .offset(x: -(labelWidth + metrics.spacing.md) / 2)
    }
}

/// Local state absorbs typing so the caret never jumps; a programmatic reset wins.
private struct ExtensionTextField: View {
    @Environment(\.metrics) private var metrics
    let node: RenderNode
    let secure: Bool
    let index: Int?
    @FocusState.Binding var focus: Int?
    let onChange: (RenderNode, Any) -> Void
    let onSubmit: () -> Void
    @State private var text: String = ""
    /// The last edit dispatched, so an echo of an older one cannot overwrite newer typing.
    @State private var sent: String?

    var body: some View {
        Group {
            if secure {
                SecureField("", text: $text, prompt: prompt)
            } else {
                TextField("", text: $text, prompt: prompt)
            }
        }
        .textFieldStyle(.plain)
        .font(metrics.typography.rowTitle)
        .clipped()
        .focused($focus, equals: index)
        .extensionFieldChrome(focused: focus == index)
        .modifier(ExtensionFormKeys(field: .text, onActivate: {}, onSubmit: onSubmit))
        // The visible label is a Text in the row beside it, which the field cannot claim itself.
        .accessibilityLabel(
            Text(node.string("title") ?? node.string("placeholder") ?? String(localized: "Text"))
        )
        .extensionFieldHint(node.string("info"), error: node.string("error"))
        .onAppear { text = node.string("value") ?? "" }
        .onChange(of: node.string("value") ?? "") { _, incoming in
            adopt(incoming)
        }
        .onChange(of: text) { _, outgoing in
            guard outgoing != (node.string("value") ?? "") else { return }
            sent = outgoing
            onChange(node, outgoing)
        }
    }

    /// React answers a render late, so an echo mid-word is older than what was typed since.
    private func adopt(_ incoming: String) {
        if let sent {
            guard incoming == sent else { return }
            self.sent = nil
            return
        }
        if incoming != text { text = incoming }
    }

    private var prompt: Text {
        Text(node.string("placeholder") ?? "").foregroundStyle(Theme.Colors.textTertiary)
    }
}

private struct ExtensionTextArea: View {
    let node: RenderNode
    let index: Int?
    @FocusState.Binding var focus: Int?
    let onChange: (RenderNode, Any) -> Void
    let onSubmit: () -> Void
    @State private var text: String = ""
    /// The last edit dispatched; see `ExtensionTextField.adopt` for why an echo can be stale.
    @State private var sent: String?
    @State private var editorFocused = false

    var body: some View {
        ExtensionTextAreaEditor(
            text: $text,
            placeholder: node.string("placeholder") ?? "",
            accessibilityLabel: node.string("title") ?? String(localized: "Text area"),
            wantsFocus: focus == index,
            onFocusChanged: { isFocused in
                editorFocused = isFocused
                if isFocused {
                    if focus != index { focus = index }
                } else if focus == index {
                    focus = nil
                }
            },
            onSubmit: onSubmit
        )
        .extensionFieldChrome(focused: focus == index || editorFocused, multiline: true)
        .modifier(ExtensionFormKeys(field: .textArea, onActivate: {}, onSubmit: onSubmit))
        .extensionFieldHint(node.string("info"), error: node.string("error"))
        .onAppear { text = node.string("value") ?? "" }
        .onChange(of: node.string("value") ?? "") { _, incoming in
            if let sent {
                guard incoming == sent else { return }
                self.sent = nil
                return
            }
            if incoming != text { text = incoming }
        }
        .onChange(of: text) { _, outgoing in
            guard outgoing != (node.string("value") ?? "") else { return }
            sent = outgoing
            onChange(node, outgoing)
        }
    }
}

/// Owned here so extension text editing keeps native IME and placeholder behavior.
private struct ExtensionTextAreaEditor: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let accessibilityLabel: String
    let wantsFocus: Bool
    let onFocusChanged: (Bool) -> Void
    let onSubmit: () -> Void

    @Environment(\.metrics) private var metrics

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        let textView = PlaceholderTextView()
        textView.delegate = context.coordinator
        textView.drawsBackground = false
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainerInset = .zero
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.lineFragmentPadding = 0
        textView.string = text
        textView.onFocusChanged = { [weak coordinator = context.coordinator] focused in
            coordinator?.editor.onFocusChanged(focused)
        }
        textView.onWindowAttached = { [weak textView, weak coordinator = context.coordinator] in
            guard let textView, let coordinator, coordinator.editor.wantsFocus,
                !coordinator.lastWantsFocus, textView.window?.firstResponder !== textView
            else { return }
            coordinator.lastWantsFocus = true
            textView.window?.makeFirstResponder(textView)
        }
        scroll.documentView = textView
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.editor = self
        guard let textView = scroll.documentView as? PlaceholderTextView else { return }
        context.coordinator.isUpdating = true
        defer { context.coordinator.isUpdating = false }
        let font = Self.bodyFont(for: metrics)
        if textView.font != font { textView.font = font }
        let color = NSColor(Theme.Colors.textPrimary)
        if textView.textColor != color { textView.textColor = color }
        if textView.insertionPointColor != color { textView.insertionPointColor = color }
        let placeholderColor = NSColor(Theme.Colors.textTertiary)
        if textView.placeholder != placeholder || textView.placeholderColor != placeholderColor {
            textView.placeholder = placeholder
            textView.placeholderColor = placeholderColor
            textView.needsDisplay = true
        }
        textView.setAccessibilityLabel(accessibilityLabel)
        if !textView.hasMarkedText(), textView.string != text { textView.string = text }
        if !wantsFocus {
            context.coordinator.lastWantsFocus = false
        } else if !context.coordinator.lastWantsFocus, textView.window != nil {
            context.coordinator.lastWantsFocus = true
            if textView.window?.firstResponder !== textView {
                textView.window?.makeFirstResponder(textView)
            }
        }
    }

    private static func bodyFont(for metrics: InterfaceMetrics) -> NSFont {
        let size =
            metrics.scale == 1
            ? metrics.rowTitleSize : (metrics.rowTitleSize * metrics.scale).rounded()
        if let family = metrics.fontFamily, !family.isEmpty, let font = NSFont(name: family, size: size) {
            return font
        }
        return .systemFont(ofSize: size, weight: .regular)
    }

    final class PlaceholderTextView: NSTextView {
        var placeholder = ""
        var placeholderColor = NSColor.tertiaryLabelColor
        var onFocusChanged: ((Bool) -> Void)?
        var onWindowAttached: (() -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { onWindowAttached?() }
        }

        override func becomeFirstResponder() -> Bool {
            guard super.becomeFirstResponder() else { return false }
            onFocusChanged?(true)
            return true
        }

        override func resignFirstResponder() -> Bool {
            guard super.resignFirstResponder() else { return false }
            onFocusChanged?(false)
            return true
        }

        override func draw(_ dirtyRect: NSRect) {
            super.draw(dirtyRect)
            guard string.isEmpty, !hasMarkedText(), !placeholder.isEmpty else { return }
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize),
                .foregroundColor: placeholderColor,
            ]
            let origin = NSPoint(
                x: textContainerOrigin.x + (textContainer?.lineFragmentPadding ?? 0),
                y: textContainerOrigin.y)
            (placeholder as NSString).draw(at: origin, withAttributes: attrs)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var editor: ExtensionTextAreaEditor
        var isUpdating = false
        var lastWantsFocus = false

        init(_ editor: ExtensionTextAreaEditor) { self.editor = editor }

        func textDidChange(_ notification: Notification) {
            guard !isUpdating, let textView = notification.object as? NSTextView,
                !textView.hasMarkedText()
            else { return }
            editor.text = textView.string
        }

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            if commandSelector == #selector(NSResponder.insertNewline(_:)),
                NSApp.currentEvent?.modifierFlags.contains(.command) == true
            {
                editor.onSubmit()
                return true
            }
            return false
        }
    }
}

/// Its own control, not `Toggle`: a `Toggle` takes focus only under Full Keyboard Access.
private struct ExtensionCheckbox: View {
    private var form: ExtensionFormMetrics { ExtensionFormMetrics(scale: metrics.scale) }
    @Environment(\.metrics) private var metrics
    let node: RenderNode
    let index: Int?
    @FocusState.Binding var focus: Int?
    let onChange: (RenderNode, Any) -> Void
    let onSubmit: () -> Void
    @State private var hovered = false

    private var isOn: Bool { node.bool("value") ?? false }

    var body: some View {
        HStack(spacing: metrics.spacing.sm) {
            box
            Text(node.string("label") ?? "")
                .font(metrics.typography.rowTitle)
                .foregroundStyle(Theme.Colors.textPrimary)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .frame(width: form.controlWidth, alignment: .leading)
        .frame(height: form.controlHeight)
        .contentShape(Rectangle())
        .focusable()
        .focused($focus, equals: index)
        .focusEffectDisabled()
        .onHover { hovered = $0 }
        .onTapGesture { toggle() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            Text(node.string("label") ?? node.string("title") ?? String(localized: "Checkbox"))
        )
        // A toggle announces what it is and what it holds, not just that it can be pressed.
        .accessibilityAddTraits(isOn ? [.isToggle, .isSelected] : .isToggle)
        .accessibilityValue(Text(isOn ? "On" : "Off"))
        .extensionFieldHint(node.string("info"), error: node.string("error"))
        .accessibilityAction { toggle() }
        .modifier(ExtensionFormKeys(field: .checkbox, onActivate: toggle, onSubmit: onSubmit))
    }

    /// Drawn, not an SF Symbol pair: those differ in weight and jitter as they tick.
    private var box: some View {
        RoundedRectangle(cornerRadius: 4, style: .continuous)
            .fill(isOn ? Color.accentColor : ExtensionColors.fieldFill)
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(
                        borderColor, lineWidth: focus == index ? form.focusStrokeWidth : 1)
            )
            .overlay {
                if isOn {
                    Image(systemName: "checkmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                }
            }
            .frame(
                width: form.checkboxSize,
                height: form.checkboxSize)
    }

    private var borderColor: Color {
        if focus == index { return ExtensionColors.fieldStroke }
        if isOn { return .clear }
        return hovered ? ExtensionColors.fieldStroke : ExtensionColors.checkboxStroke
    }

    /// A click takes focus too, so the keyboard carries on from where the pointer left off.
    private func toggle() {
        focus = index
        onChange(node, !isOn)
    }
}

private struct ExtensionFilePicker: View {

    @Environment(\.metrics) private var metrics
    let node: RenderNode
    let index: Int?
    @FocusState.Binding var focus: Int?
    let onChange: (RenderNode, Any) -> Void
    let onSubmit: () -> Void

    private var paths: [String] { node.array("value").compactMap(\.stringValue) }

    private var label: String {
        guard !paths.isEmpty else { return String(localized: "Choose…") }
        return paths.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")
    }

    var body: some View {
        HStack(spacing: metrics.spacing.sm) {
            Image(systemName: "doc")
                .font(metrics.typography.rowTrailing)
                .foregroundStyle(Theme.Colors.textSecondary)
            Text(label)
                .font(metrics.typography.rowTitle)
                .foregroundStyle(paths.isEmpty ? Theme.Colors.textTertiary : Theme.Colors.textPrimary)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .extensionFieldChrome(focused: focus == index)
        .contentShape(Rectangle())
        .focusable()
        .focused($focus, equals: index)
        .focusEffectDisabled()
        .onTapGesture { choose() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(node.string("title") ?? String(localized: "File")))
        .accessibilityValue(Text(label))
        .accessibilityAddTraits(.isButton)
        .extensionFieldHint(node.string("info"), error: node.string("error"))
        .accessibilityAction { choose() }
        .modifier(ExtensionFormKeys(field: .filePicker, onActivate: choose, onSubmit: onSubmit))
    }

    private func choose() {
        focus = index
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = node.bool("allowMultipleSelection") ?? true
        panel.canChooseDirectories = node.bool("canChooseDirectories") ?? false
        panel.canChooseFiles = node.bool("canChooseFiles") ?? true
        // An accessory app's panel opens behind the frontmost app without this.
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { response in
            guard response == .OK else { return }
            let paths = panel.urls.map(\.path)
            Task { @MainActor in
                onChange(node, paths)
            }
        }
    }
}
