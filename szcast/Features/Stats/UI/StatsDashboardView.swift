import SwiftUI

struct StatsDashboardView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(\.metrics) private var metrics
    var monitor: StatsMonitor = .shared

    var body: some View {
        _ = settings.appThemePreset
        let snap = monitor.snapshot
        return ScrollView {
            VStack(alignment: .leading, spacing: metrics.spacing.lg) {
                // Top Row: CPU & Memory
                HStack(alignment: .top, spacing: metrics.spacing.md) {
                    if settings.statsCPUEnabled {
                        CPUMetricCard(cpu: snap.cpu, history: monitor.cpuHistory)
                    }
                    if settings.statsRAMEnabled {
                        RAMMetricCard(ram: snap.ram, history: monitor.ramHistory)
                    }
                }

                // Middle Row: Disk, Battery & Network
                HStack(alignment: .top, spacing: metrics.spacing.md) {
                    if settings.statsDiskEnabled {
                        DiskMetricCard(disk: snap.disk)
                    }
                    if settings.statsBatteryEnabled {
                        BatteryMetricCard(battery: snap.battery)
                    }
                    if settings.statsNetworkEnabled {
                        NetworkMetricCard(
                            network: snap.network,
                            downloadHistory: monitor.networkDownloadHistory,
                            uploadHistory: monitor.networkUploadHistory
                        )
                    }
                }

                // Bottom Section: Top Resource Processes
                TopProcessesCard(
                    byCPU: snap.topProcessesByCPU,
                    byRAM: snap.topProcessesByRAM
                )
            }
            .padding(metrics.spacing.lg)
        }
        .onAppear {
            monitor.isDashboardActive = true
            monitor.start(interval: settings.statsRefreshInterval)
        }
        .onDisappear {
            monitor.isDashboardActive = false
            if !settings.statsEnabled {
                monitor.stop()
            }
        }
    }

    nonisolated static func ramBarWidths(
        app: UInt64, wired: UInt64, compressed: UInt64, total: UInt64, width: CGFloat
    ) -> (app: CGFloat, wired: CGFloat, compressed: CGFloat) {
        guard total > 0, width.isFinite, width > 0 else { return (0, 0, 0) }
        let totalDouble = Double(total)
        let rawApp = max(0, Double(app) / totalDouble)
        let rawWired = max(0, Double(wired) / totalDouble)
        let rawCompressed = max(0, Double(compressed) / totalDouble)
        let safeApp = rawApp.isFinite ? rawApp : 0
        let safeWired = rawWired.isFinite ? rawWired : 0
        let safeCompressed = rawCompressed.isFinite ? rawCompressed : 0
        let sum = safeApp + safeWired + safeCompressed
        guard sum > 0 else { return (0, 0, 0) }
        let scale = sum > 1 ? 1 / sum : 1
        // Clamp against remaining width so rounding never pushes the total past width.
        let clampedApp = min(width, max(0, width * CGFloat(safeApp * scale)))
        let clampedWired = min(max(0, width - clampedApp), max(0, width * CGFloat(safeWired * scale)))
        let clampedCompressed = min(
            max(0, width - clampedApp - clampedWired),
            max(0, width * CGFloat(safeCompressed * scale))
        )
        return (clampedApp, clampedWired, clampedCompressed)
    }
}

// MARK: - CPU Card

private struct CPUMetricCard: View {
    @Environment(\.metrics) private var metrics
    let cpu: CPUStats
    let history: [Double]

    var body: some View {
        VStack(alignment: .leading, spacing: metrics.spacing.sm) {
            HStack {
                Label("CPU", systemImage: "cpu")
                    .font(metrics.typography.compactKeyCap)
                    .foregroundStyle(DashboardPalette.muted)
                Spacer()
                Text("\(Int(cpu.totalUsage.rounded()))%")
                    .font(metrics.typography.panelTitle)
                    .fontWeight(.semibold)
                    .foregroundStyle(DashboardPalette.ink)
            }

            // Progress bar
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(DashboardPalette.surfaceStrong)
                        .frame(height: 6)
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(DashboardPalette.rausch)
                        .frame(
                            width: max(0, min(geo.size.width, geo.size.width * CGFloat(cpu.totalUsage / 100.0))),
                            height: 6
                        )
                }
            }
            .frame(height: 6)

            // User / System Breakdown
            HStack(spacing: metrics.spacing.md) {
                Text("User: \(Int(cpu.userPercentage.rounded()))%")
                    .font(metrics.typography.metaLabel)
                    .foregroundStyle(DashboardPalette.muted)
                Text("System: \(Int(cpu.systemPercentage.rounded()))%")
                    .font(metrics.typography.metaLabel)
                    .foregroundStyle(DashboardPalette.muted)
                Spacer()
                Text("\(cpu.logicalCores) Cores")
                    .font(metrics.typography.metaLabel)
                    .foregroundStyle(DashboardPalette.muted)
            }

            // CPU Load Sparkline
            SparklineGraphView(data: history, maxValue: 100.0, strokeColor: DashboardPalette.rausch)
                .frame(height: 28)

            // Multi-core Mini Bars
            if !cpu.coreBreakdown.isEmpty {
                HStack(alignment: .bottom, spacing: 2) {
                    ForEach(cpu.coreBreakdown) { core in
                        VStack(spacing: 0) {
                            Spacer(minLength: 0)
                            RoundedRectangle(cornerRadius: 1)
                                .fill(DashboardPalette.rausch.opacity(0.85))
                                .frame(height: max(2, 18 * CGFloat(core.usagePercentage / 100.0)))
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 18)
                    }
                }
                .padding(.top, 2)
            }
        }
        .dashboardSurfaceCard(padding: 16)
    }
}

// MARK: - RAM Card

private struct RAMMetricCard: View {
    @Environment(\.metrics) private var metrics
    let ram: RAMStats
    let history: [Double]

    var body: some View {
        VStack(alignment: .leading, spacing: metrics.spacing.sm) {
            HStack {
                Label("Memory", systemImage: "memorychip")
                    .font(metrics.typography.compactKeyCap)
                    .foregroundStyle(DashboardPalette.muted)
                Spacer()
                Text(String(format: "%.1f / %.1f GB", ram.usedGB, ram.totalGB))
                    .font(metrics.typography.rowTitle)
                    .fontWeight(.semibold)
                    .foregroundStyle(DashboardPalette.ink)
            }

            // Multi-segmented bar (App, Wired, Compressed)
            GeometryReader { geo in
                let bar = StatsDashboardView.ramBarWidths(
                    app: ram.appBytes,
                    wired: ram.wiredBytes,
                    compressed: ram.compressedBytes,
                    total: ram.totalBytes,
                    width: geo.size.width
                )

                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(DashboardPalette.surfaceStrong)
                        .frame(height: 6)

                    HStack(spacing: 0) {
                        Rectangle().fill(DashboardPalette.rausch).frame(width: bar.app)
                        Rectangle().fill(DashboardPalette.rawAmber).frame(width: bar.wired)
                        Rectangle().fill(DashboardPalette.muted).frame(width: bar.compressed)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                    .frame(height: 6)
                }
            }
            .frame(height: 6)

            // Memory Usage Sparkline
            SparklineGraphView(data: history, maxValue: 100.0, strokeColor: DashboardPalette.ink)
                .frame(height: 28)

            // Legend / breakdown
            HStack(spacing: metrics.spacing.sm) {
                Text("App: \(String(format: "%.1f", Double(ram.appBytes) / 1_073_741_824.0))G")
                    .font(metrics.typography.metaLabel)
                    .foregroundStyle(DashboardPalette.rausch)
                Text("Wired: \(String(format: "%.1f", Double(ram.wiredBytes) / 1_073_741_824.0))G")
                    .font(metrics.typography.metaLabel)
                    .foregroundStyle(DashboardPalette.rawAmber)
                Text("Comp: \(String(format: "%.1f", Double(ram.compressedBytes) / 1_073_741_824.0))G")
                    .font(metrics.typography.metaLabel)
                    .foregroundStyle(DashboardPalette.body)
                Spacer()
                Text("Free: \(String(format: "%.1f", ram.freeGB))G")
                    .font(metrics.typography.metaLabel)
                    .foregroundStyle(DashboardPalette.muted)
            }
        }
        .dashboardSurfaceCard(padding: 16)
    }
}

// MARK: - Disk Card

private struct DiskMetricCard: View {
    @Environment(\.metrics) private var metrics
    let disk: DiskStats

    var body: some View {
        let root = disk.rootVolume
        let usagePct = root?.usagePercentage ?? 0
        VStack(alignment: .leading, spacing: metrics.spacing.sm) {
            HStack {
                Label("Disk", systemImage: "internaldrive")
                    .font(metrics.typography.compactKeyCap)
                    .foregroundStyle(DashboardPalette.muted)
                Spacer()
                Text(String(format: "%.0f%%", usagePct))
                    .font(metrics.typography.rowTitle)
                    .fontWeight(.semibold)
                    .foregroundStyle(DashboardPalette.ink)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(DashboardPalette.surfaceStrong)
                        .frame(height: 5)
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(usagePct >= 85 ? DashboardPalette.rausch : DashboardPalette.ink)
                        .frame(
                            width: max(0, min(geo.size.width, geo.size.width * CGFloat(usagePct / 100.0))),
                            height: 5
                        )
                }
            }
            .frame(height: 5)

            HStack {
                Text(String(format: "Free: %.0f GB", Double(root?.freeBytes ?? 0) / 1e9))
                    .font(metrics.typography.metaLabel)
                    .foregroundStyle(DashboardPalette.muted)
                Spacer()
                Text(String(format: "Total: %.0f GB", Double(root?.totalBytes ?? 0) / 1e9))
                    .font(metrics.typography.metaLabel)
                    .foregroundStyle(DashboardPalette.muted)
            }
        }
        .dashboardSurfaceCard(padding: 16)
    }
}

// MARK: - Battery Card

private struct BatteryMetricCard: View {
    @Environment(\.metrics) private var metrics
    let battery: BatteryStats

    var body: some View {
        VStack(alignment: .leading, spacing: metrics.spacing.sm) {
            HStack {
                Label("Battery", systemImage: battery.isCharging ? "bolt.batteryblock" : "battery.100")
                    .font(metrics.typography.compactKeyCap)
                    .foregroundStyle(DashboardPalette.muted)
                Spacer()
                Text("\(battery.percentage)%")
                    .font(metrics.typography.rowTitle)
                    .fontWeight(.semibold)
                    .foregroundStyle(DashboardPalette.ink)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(DashboardPalette.surfaceStrong)
                        .frame(height: 5)
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(battery.percentage < 20 ? DashboardPalette.rausch : DashboardPalette.liveGreen)
                        .frame(
                            width: max(0, min(geo.size.width, geo.size.width * CGFloat(Double(battery.percentage) / 100.0))),
                            height: 5
                        )
                }
            }
            .frame(height: 5)

            HStack {
                Text(battery.isCharging ? "Charging" : (battery.isACConnected ? "Power Adapter" : "On Battery"))
                    .font(metrics.typography.metaLabel)
                    .foregroundStyle(DashboardPalette.muted)
                Spacer()
                Text(battery.health)
                    .font(metrics.typography.metaLabel)
                    .foregroundStyle(DashboardPalette.muted)
            }
        }
        .dashboardSurfaceCard(padding: 16)
    }
}

// MARK: - Network Card

private struct NetworkMetricCard: View {
    @Environment(\.metrics) private var metrics
    let network: NetworkStats
    let downloadHistory: [Double]
    let uploadHistory: [Double]

    var body: some View {
        VStack(alignment: .leading, spacing: metrics.spacing.sm) {
            HStack {
                Label("Network", systemImage: "network")
                    .font(metrics.typography.compactKeyCap)
                    .foregroundStyle(DashboardPalette.muted)
                Spacer()
                Text(network.interfaceName)
                    .font(metrics.typography.compactKeyCap)
                    .foregroundStyle(DashboardPalette.muted)
            }

            HStack(spacing: metrics.spacing.md) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("↓ \(formatRate(network.downloadBytesPerSecond))")
                        .font(metrics.typography.rowTitle)
                        .fontWeight(.semibold)
                        .foregroundStyle(DashboardPalette.liveGreen)
                    Text("Download")
                        .font(metrics.typography.metaLabel)
                        .foregroundStyle(DashboardPalette.muted)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("↑ \(formatRate(network.uploadBytesPerSecond))")
                        .font(metrics.typography.rowTitle)
                        .fontWeight(.semibold)
                        .foregroundStyle(DashboardPalette.rausch)
                    Text("Upload")
                        .font(metrics.typography.metaLabel)
                        .foregroundStyle(DashboardPalette.muted)
                }
            }

            // Dual Download / Upload Sparklines
            HStack(spacing: metrics.spacing.sm) {
                SparklineGraphView(data: downloadHistory, strokeColor: DashboardPalette.liveGreen)
                    .frame(height: 22)
                SparklineGraphView(data: uploadHistory, strokeColor: DashboardPalette.rausch)
                    .frame(height: 22)
            }

            HStack {
                Text(network.localIP)
                    .font(metrics.typography.metaLabel)
                    .foregroundStyle(DashboardPalette.muted)
                Spacer()
            }
        }
        .dashboardSurfaceCard(padding: 16)
    }

    private func formatRate(_ bytesPerSec: Double) -> String {
        if bytesPerSec >= 1_048_576 {
            return String(format: "%.1f MB/s", bytesPerSec / 1_048_576.0)
        } else if bytesPerSec >= 1024 {
            return String(format: "%.0f KB/s", bytesPerSec / 1024.0)
        } else {
            return "0 KB/s"
        }
    }
}

// MARK: - Top Processes Card

private struct TopProcessesCard: View {
    @Environment(\.metrics) private var metrics
    let byCPU: [SystemProcessInfo]
    let byRAM: [SystemProcessInfo]

    var body: some View {
        VStack(alignment: .leading, spacing: metrics.spacing.md) {
            Text("Top Active Processes")
                .font(metrics.typography.sectionHeader)
                .foregroundStyle(DashboardPalette.ink)

            HStack(alignment: .top, spacing: metrics.spacing.xl) {
                // By CPU
                VStack(alignment: .leading, spacing: metrics.spacing.xs) {
                    Text("By CPU")
                        .font(metrics.typography.metaLabel)
                        .foregroundStyle(DashboardPalette.muted)
                        .padding(.bottom, 2)

                    ForEach(byCPU) { proc in
                        HStack {
                            Text(proc.name)
                                .font(metrics.typography.rowTitle)
                                .foregroundStyle(DashboardPalette.body)
                                .lineLimit(1)
                            Spacer()
                            Text(String(format: "%.1f%%", proc.cpuPercentage))
                                .font(metrics.typography.compactKeyCap)
                                .foregroundStyle(DashboardPalette.rausch)
                        }
                        .padding(.vertical, 2)
                    }
                }
                .frame(maxWidth: .infinity)

                Rectangle()
                    .fill(DashboardPalette.hairline)
                    .frame(width: 1)

                // By RAM
                VStack(alignment: .leading, spacing: metrics.spacing.xs) {
                    Text("By Memory")
                        .font(metrics.typography.metaLabel)
                        .foregroundStyle(DashboardPalette.muted)
                        .padding(.bottom, 2)

                    ForEach(byRAM) { proc in
                        HStack {
                            Text(proc.name)
                                .font(metrics.typography.rowTitle)
                                .foregroundStyle(DashboardPalette.body)
                                .lineLimit(1)
                            Spacer()
                            Text(String(format: "%.0f MB", proc.memoryMB))
                                .font(metrics.typography.compactKeyCap)
                                .foregroundStyle(DashboardPalette.ink)
                        }
                        .padding(.vertical, 2)
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
        .dashboardSurfaceCard(padding: 16)
    }
}

// MARK: - Sparkline Graph Component

struct SparklineGraphView: View {
    let data: [Double]
    var maxValue: Double?
    var strokeColor: Color = DashboardPalette.rausch
    var fillColor: Color?

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height

            if data.count >= 2 {
                let maxVal = max(maxValue ?? (data.max() ?? 100.0), 1.0)
                let points = data.enumerated().map { idx, val -> CGPoint in
                    let x = w * CGFloat(idx) / CGFloat(max(1, data.count - 1))
                    let normalized = CGFloat(max(0.0, min(val / maxVal, 1.0)))
                    let y = max(1.0, h - (normalized * (h - 2.0)) - 1.0)
                    return CGPoint(x: x, y: y)
                }

                // Fill gradient area
                Path { path in
                    path.move(to: CGPoint(x: points[0].x, y: h))
                    path.addLine(to: points[0])
                    for i in 1..<points.count {
                        let p0 = points[i - 1]
                        let p1 = points[i]
                        let mid = CGPoint(x: (p0.x + p1.x) / 2, y: (p0.y + p1.y) / 2)
                        path.addQuadCurve(to: mid, control: CGPoint(x: (mid.x + p0.x) / 2, y: p0.y))
                        path.addQuadCurve(to: p1, control: CGPoint(x: (mid.x + p1.x) / 2, y: p1.y))
                    }
                    if let lastPoint = points.last {
                        path.addLine(to: CGPoint(x: lastPoint.x, y: h))
                    }
                    path.closeSubpath()
                }
                .fill(
                    LinearGradient(
                        colors: [
                            (fillColor ?? strokeColor).opacity(0.25),
                            (fillColor ?? strokeColor).opacity(0.03)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )

                // Smooth Bezier line stroke
                Path { path in
                    path.move(to: points[0])
                    for i in 1..<points.count {
                        let p0 = points[i - 1]
                        let p1 = points[i]
                        let mid = CGPoint(x: (p0.x + p1.x) / 2, y: (p0.y + p1.y) / 2)
                        path.addQuadCurve(to: mid, control: CGPoint(x: (mid.x + p0.x) / 2, y: p0.y))
                        path.addQuadCurve(to: p1, control: CGPoint(x: (mid.x + p1.x) / 2, y: p1.y))
                    }
                }
                .stroke(strokeColor, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            } else {
                // Subtle dashed baseline placeholder
                Path { path in
                    path.move(to: CGPoint(x: 0, y: h - 1))
                    path.addLine(to: CGPoint(x: w, y: h - 1))
                }
                .stroke(DashboardPalette.hairline, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
        }
    }
}
