import SwiftUI
import UniformTypeIdentifiers

enum GammaControlTab: String, CaseIterable, Identifiable {
    case black = "Black"
    case middle = "Middle"
    case white = "White"

    var id: String { rawValue }
}

struct DisplayTweaksSettingsView: View {
    @Environment(AppSettings.self) private var settings
    private let service = DisplayTweaksService.shared
    @State private var displays: [DisplayTweaksService.DisplayChoice] = []
    @State private var gammaTab: GammaControlTab = .black
    @State private var gammaSet = DisplayTweaksService.GammaSetData()
    @State private var sliderSuppressionCount = 0

    var body: some View {
        @Bindable var bSettings = settings
        let tables = service.calculateGammaSetTables(gammaSet)

        DashboardSettingsPage(tab: .displayTweaks) {
            DashboardPageHeader(
                "Display Tweaks",
                subtitle: "Direct GPU transfer curves, 3-point calibration, and OLED contrast tuning."
            )

            if !displays.isEmpty {
                DashboardSettingsCard(anchor: .displayTweaksSelection) {
                    SettingsRow(
                        title: "Target display",
                        subtitle: "Choose which screen to calibrate."
                    ) {
                        Picker("", selection: $bSettings.displayTweaksDisplayID) {
                            ForEach(displays) { display in
                                Text(display.name).tag(display.id)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 220)
                        .onChange(of: settings.displayTweaksDisplayID) { _, _ in
                            if settings.displayTweaksEnabled {
                                service.applyGammaSet(gammaSet, displayID: settings.displayTweaksDisplayID)
                            }
                        }
                    }
                }
            } else {
                Color.clear
                    .frame(height: 0)
                    .settingsAnchor(.displayTweaksSelection)
            }

            // MARK: - Gamma Control Native 3-Point Inspector
            DashboardSettingsCard(
                anchor: .displayTweaksGamma,
                trailingText: settings.displayTweaksEnabled ? String(localized: "Active") : String(localized: "Bypassed")
            ) {
                SettingsRow(
                    title: "Software Gamma Tables",
                    subtitle: "Hardware Look-Up Table adjustments matching Gamma Control .gammaset profiles."
                ) {
                    HStack(spacing: 8) {
                        Button(settings.displayTweaksEnabled ? "Enabled" : "Disabled") {
                            bSettings.displayTweaksEnabled.toggle()
                            if settings.displayTweaksEnabled {
                                gammaSet.updateResolvedPoints()
                                settings.displayTweaksGammaSet = gammaSet
                                service.applyGammaSet(gammaSet, displayID: settings.displayTweaksDisplayID)
                            } else {
                                service.restoreGamma()
                            }
                        }
                        .buttonStyle(.brandInk(compact: true))

                        Button("Reset") {
                            resetToDefaults()
                        }
                        .buttonStyle(.brandSecondary(compact: true))

                        Button("Import .gammaset…") {
                            importGammaSetFile()
                        }
                        .buttonStyle(.brandSecondary(compact: true))
                    }
                }

                DashboardDivider()

                // 3-Point Underline Switcher (Black / Middle / White)
                HStack(spacing: 18) {
                    ForEach(GammaControlTab.allCases) { tab in
                        DashboardUnderlineTab(
                            title: tab.rawValue,
                            isSelected: gammaTab == tab
                        ) {
                            gammaTab = tab
                        }
                    }
                    Spacer(minLength: 0)
                }
                .overlay(alignment: .bottom) {
                    DashboardDivider()
                }

                // Active Tab Sliders
                VStack(spacing: 8) {
                    switch gammaTab {
                    case .black:
                        GammaControlSliderRow(
                            title: "Black Point Luminance",
                            value: $gammaSet.masterBlack,
                            range: 0.00...0.40
                        ) { onGammaSetChanged() }

                        GammaControlSliderRow(
                            title: "Red",
                            titleColor: Color(red: 0.90, green: 0.36, blue: 0.36),
                            value: $gammaSet.gammaPointBlackR,
                            range: 0.00...1.00
                        ) { onGammaSetChanged() }

                        GammaControlSliderRow(
                            title: "Green",
                            titleColor: Color(red: 0.25, green: 0.70, blue: 0.36),
                            value: $gammaSet.gammaPointBlackG,
                            range: 0.00...1.00
                        ) { onGammaSetChanged() }

                        GammaControlSliderRow(
                            title: "Blue",
                            titleColor: Color(red: 0.32, green: 0.48, blue: 0.88),
                            value: $gammaSet.gammaPointBlackB,
                            range: 0.00...1.00
                        ) { onGammaSetChanged() }

                    case .middle:
                        GammaControlSliderRow(
                            title: "Gray Balance",
                            value: $gammaSet.masterMiddle,
                            range: 0.50...2.00
                        ) { onGammaSetChanged() }

                        GammaControlSliderRow(
                            title: "Red",
                            titleColor: Color(red: 0.90, green: 0.36, blue: 0.36),
                            value: $gammaSet.gammaPointMiddleR,
                            range: 0.50...1.50
                        ) { onGammaSetChanged() }

                        GammaControlSliderRow(
                            title: "Green",
                            titleColor: Color(red: 0.25, green: 0.70, blue: 0.36),
                            value: $gammaSet.gammaPointMiddleG,
                            range: 0.50...1.50
                        ) { onGammaSetChanged() }

                        GammaControlSliderRow(
                            title: "Blue",
                            titleColor: Color(red: 0.32, green: 0.48, blue: 0.88),
                            value: $gammaSet.gammaPointMiddleB,
                            range: 0.50...1.50
                        ) { onGammaSetChanged() }

                    case .white:
                        GammaControlSliderRow(
                            title: "White Point Luminance",
                            value: $gammaSet.masterWhite,
                            range: 0.50...1.00
                        ) { onGammaSetChanged() }

                        GammaControlSliderRow(
                            title: "Red",
                            titleColor: Color(red: 0.90, green: 0.36, blue: 0.36),
                            value: $gammaSet.gammaPointWhiteR,
                            range: 0.50...1.50
                        ) { onGammaSetChanged() }

                        GammaControlSliderRow(
                            title: "Green",
                            titleColor: Color(red: 0.25, green: 0.70, blue: 0.36),
                            value: $gammaSet.gammaPointWhiteG,
                            range: 0.50...1.50
                        ) { onGammaSetChanged() }

                        GammaControlSliderRow(
                            title: "Blue",
                            titleColor: Color(red: 0.32, green: 0.48, blue: 0.88),
                            value: $gammaSet.gammaPointWhiteB,
                            range: 0.50...1.50
                        ) { onGammaSetChanged() }
                    }
                }

                // Neutral Matte Lab Stage enclosing optical calibration checker targets
                VStack(alignment: .leading, spacing: 6) {
                    Text("OPTICAL REFERENCE STAGE")
                        .dashboardFont(size: 10, weight: .bold)
                        .tracking(0.4)
                        .foregroundStyle(Color.white.opacity(0.65))
                    GammaControlReferenceBar()
                }
                .padding(14)
                .background(DashboardPalette.labStage)
                .clipShape(RoundedRectangle(cornerRadius: DashboardPalette.cardCornerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: DashboardPalette.cardCornerRadius, style: .continuous)
                        .strokeBorder(DashboardPalette.hairline, lineWidth: 1)
                )
            }

            // MARK: - Curve Preview & Presets
            DashboardSettingsCard(anchor: .displayTweaksCurve) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("HARDWARE TRANSFER CURVE")
                        .dashboardFont(size: 10, weight: .bold)
                        .tracking(0.4)
                        .foregroundStyle(Color.white.opacity(0.65))
                    GammaCurveCanvas(redTable: tables.r, greenTable: tables.g, blueTable: tables.b)
                }
                .padding(14)
                .background(DashboardPalette.labStage)
                .clipShape(RoundedRectangle(cornerRadius: DashboardPalette.cardCornerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: DashboardPalette.cardCornerRadius, style: .continuous)
                        .strokeBorder(DashboardPalette.hairline, lineWidth: 1)
                )

                DashboardDivider()

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(DisplayTweaksPreset.allCases) { preset in
                            let selected = settings.displayTweaksPreset == preset.rawValue
                            Button {
                                applyPreset(preset)
                            } label: {
                                Text(preset.rawValue)
                                    .dashboardFont(size: 12, weight: selected ? .semibold : .medium)
                                    .foregroundStyle(
                                        selected ? DashboardPalette.selectedSegmentInk : DashboardPalette.body
                                    )
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(
                                        Capsule().fill(
                                            selected ? DashboardPalette.selectedSegmentBg : DashboardPalette.surfaceSoft
                                        )
                                    )
                                    .overlay(
                                        Capsule().strokeBorder(
                                            selected ? DashboardPalette.selectedSegmentBg : DashboardPalette.hairline,
                                            lineWidth: 1
                                        )
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .task {
            displays = service.enumerateDisplays()
            if settings.displayTweaksDisplayID == 0, let first = displays.first {
                settings.displayTweaksDisplayID = first.id
            }

            withSuppressedSliderCallbacks {
                gammaSet = settings.displayTweaksGammaSet
                gammaSet.updateResolvedPoints()
            }

            if settings.displayTweaksEnabled {
                service.applyGammaSet(gammaSet, displayID: settings.displayTweaksDisplayID)
            } else if service.hasAppliedTweaks {
                service.restoreGamma()
            }
        }
    }

    private func withSuppressedSliderCallbacks(_ update: () -> Void) {
        sliderSuppressionCount += 1
        update()
        Task { @MainActor in
            sliderSuppressionCount = max(0, sliderSuppressionCount - 1)
        }
    }

    private func onGammaSetChanged() {
        guard sliderSuppressionCount == 0 else { return }
        gammaSet.updateResolvedPoints()
        settings.displayTweaksPreset = "Custom"
        if !settings.displayTweaksEnabled {
            settings.displayTweaksEnabled = true
        }
        settings.displayTweaksGammaSet = gammaSet
        service.applyGammaSet(gammaSet, displayID: settings.displayTweaksDisplayID)
    }

    private func resetToDefaults() {
        withSuppressedSliderCallbacks {
            gammaSet = DisplayTweaksService.GammaSetData.make(for: .neutral)
            settings.displayTweaksPreset = "Default"
            settings.displayTweaksEnabled = false
            settings.displayTweaksGammaSet = gammaSet
            service.restoreGamma()
        }
    }

    private func applyPreset(_ preset: DisplayTweaksPreset) {
        if preset == .neutral {
            resetToDefaults()
            return
        }

        withSuppressedSliderCallbacks {
            gammaSet = DisplayTweaksService.GammaSetData.make(for: preset)
            settings.displayTweaksPreset = preset.rawValue
            settings.displayTweaksEnabled = true
            settings.displayTweaksGammaSet = gammaSet
            service.applyGammaSet(gammaSet, displayID: settings.displayTweaksDisplayID)
        }
    }

    private func importGammaSetFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "gammaset") ?? .data]
        panel.prompt = "Import"
        panel.message = "Choose a Gamma Control .gammaset file to import"
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                if let data = DisplayTweaksService.GammaSetData.parse(from: url) {
                    withSuppressedSliderCallbacks {
                        gammaSet = data
                        gammaSet.updateResolvedPoints()
                        settings.displayTweaksPreset = "Gamma Control"
                        settings.displayTweaksEnabled = true
                        settings.displayTweaksGammaSet = gammaSet
                        service.applyGammaSet(gammaSet, displayID: settings.displayTweaksDisplayID)
                    }
                }
            }
        }
    }
}

// MARK: - Gamma Control Slider Row

struct GammaControlSliderRow: View {
    let title: String
    var titleColor: Color = DashboardPalette.ink
    @Binding var value: Double
    var range: ClosedRange<Double>
    var onChanged: () -> Void

    private var interactiveValue: Binding<Double> {
        Binding(
            get: { value },
            set: { newValue in
                guard newValue != value else { return }
                value = newValue
                onChanged()
            }
        )
    }

    var body: some View {
        HStack(spacing: 12) {
            Text(title)
                .dashboardFont(size: 13, weight: .semibold)
                .foregroundColor(titleColor == .primary ? DashboardPalette.ink : titleColor)
                .frame(width: 170, alignment: .leading)

            Slider(value: interactiveValue, in: range, step: 0.01)

            Text(String(format: "%.2f", value))
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(DashboardPalette.ink)
                .frame(width: 46, alignment: .trailing)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(DashboardPalette.surfaceSoft)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(DashboardPalette.hairline, lineWidth: 1)
                )
        }
        .frame(height: 28)
    }
}

// MARK: - Gamma Control Calibration Bar

struct GammaControlReferenceBar: View {
    var body: some View {
        VStack(spacing: 5) {
            // 5-box checker pattern (Gray, Red, Green, Blue, White)
            HStack(spacing: 6) {
                CheckeredBox(color: Color(white: 0.5))
                CheckeredBox(color: Color.red)
                CheckeredBox(color: Color.green)
                CheckeredBox(color: Color.blue)
                CheckeredBox(color: Color.white)
            }
            .frame(height: 34)

            // Grayscale gradient ramp
            LinearGradient(
                colors: [.black, .white],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(height: 10)
            .cornerRadius(2)
            .overlay(
                RoundedRectangle(cornerRadius: 2)
                    .stroke(Color.secondary.opacity(0.4), lineWidth: 0.5)
            )

            // RGB color gradient ramp
            LinearGradient(
                stops: [
                    .init(color: .black, location: 0.0),
                    .init(color: .red, location: 0.33),
                    .init(color: .green, location: 0.66),
                    .init(color: .blue, location: 1.0)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(height: 10)
            .cornerRadius(2)
            .overlay(
                RoundedRectangle(cornerRadius: 2)
                    .stroke(Color.secondary.opacity(0.4), lineWidth: 0.5)
            )
        }
        .padding(.vertical, 4)
    }
}

struct CheckeredBox: View {
    let color: Color
    var body: some View {
        ZStack {
            Rectangle()
                .fill(Color.black.opacity(0.4))
            GeometryReader { geo in
                let w = geo.size.width / 2
                let h = geo.size.height / 2
                Path { p in
                    p.addRect(CGRect(x: 0, y: 0, width: w, height: h))
                    p.addRect(CGRect(x: w, y: h, width: w, height: h))
                }
                .fill(color)
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 2)
                .stroke(Color.secondary.opacity(0.4), lineWidth: 0.5)
        )
    }
}
