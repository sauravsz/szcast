import AppKit
import Foundation

enum StatsModule: String, CaseIterable, Identifiable, Sendable {
    case cpu
    case ram
    case disk
    case battery
    case network

    var id: String { rawValue }
}

enum StatsPollSource: String, CaseIterable, Hashable, Sendable {
    case cpu
    case ram
    case disk
    case battery
    case network
    case topProcesses
    case nettop
    case ping
    case publicIP
}

struct StatsPollState: Sendable, Equatable {
    var epoch: UInt64 = 0
    var running = false
    var dirty = false
    var lastSuccess: Date?
}

@MainActor
@Observable
final class StatsMonitor {
    struct Telemetry: Sendable {
        var readCPU: @MainActor @Sendable () -> CPUStats
        var readRAM: @MainActor @Sendable () -> RAMStats
        var readBattery: @MainActor @Sendable () -> BatteryStats
        var readNetwork: @MainActor @Sendable (Bool, Double?, Double?, String?, String?, [Bool]) -> NetworkStats
        var sampleDisk: @Sendable () async -> SystemTelemetryReader.RawDiskSample
        var assembleDisk: @MainActor @Sendable (SystemTelemetryReader.RawDiskSample) -> DiskStats
        var readTopProcesses: @Sendable (Int) async -> (byCPU: [SystemProcessInfo], byRAM: [SystemProcessInfo])
        var sampleNetProcesses: @Sendable () async -> [Int32: NetworkTelemetryService.ProcessNetCounter]
        var executablePath: @Sendable (Int32) -> String?
        var pingHost: @Sendable (String) async -> Double?
        var fetchPublicIP: @Sendable () async -> NetworkTelemetryService.PublicIPInfo?

        @MainActor
        static var live: Telemetry {
            Telemetry(
                readCPU: { SystemTelemetryReader.shared.readCPU() },
                readRAM: { SystemTelemetryReader.shared.readRAM() },
                readBattery: { SystemTelemetryReader.shared.readBattery() },
                readNetwork: { isUp, latency, jitter, ipv4, country, history in
                    SystemTelemetryReader.shared.readNetwork(
                        isInternetUp: isUp,
                        latencyMs: latency,
                        jitterMs: jitter,
                        publicIPv4: ipv4,
                        publicCountryCode: country,
                        connectivityHistory: history
                    )
                },
                sampleDisk: { await SystemTelemetryReader.sampleDiskAsync() },
                assembleDisk: { raw in SystemTelemetryReader.shared.assembleDiskStats(from: raw) },
                readTopProcesses: { limit in await SystemTelemetryReader.readTopProcessesAsync(limit: limit) },
                sampleNetProcesses: { await NetworkTelemetryService.sampleNetworkProcessCounters() },
                executablePath: { pid in NetworkTelemetryService.executablePath(for: pid) },
                pingHost: { host in await NetworkTelemetryService.pingHost(host) },
                fetchPublicIP: { await NetworkTelemetryService.fetchPublicIP() }
            )
        }
    }

    static let shared = StatsMonitor()

    private(set) var snapshot: StatsSnapshot = .empty
    private(set) var isRunning = false
    var isDashboardActive = false {
        didSet {
            guard isDashboardActive != oldValue else { return }
            let previousHadDemand = oldValue || activePopover != nil || !menuBarModules.isEmpty
            _ = reconcileDemand(previousHadDemand: previousHadDemand)
        }
    }
    var activePopover: StatsModule? {
        didSet {
            guard activePopover != oldValue else { return }
            let previousHadDemand = isDashboardActive || oldValue != nil || !menuBarModules.isEmpty
            let didRunImmediate = reconcileDemand(previousHadDemand: previousHadDemand)
            if activePopover != nil, !didRunImmediate {
                refreshOnPopoverOpen()
            }
        }
    }
    private(set) var menuBarModules: Set<StatsModule> = []

    var onUpdate: (@MainActor (StatsSnapshot) -> Void)?

    private(set) var cpuHistory: [Double] = []
    private(set) var ramHistory: [Double] = []
    private(set) var diskReadHistory: [Double] = []
    private(set) var diskWriteHistory: [Double] = []
    private(set) var networkDownloadHistory: [Double] = []
    private(set) var networkUploadHistory: [Double] = []

    @ObservationIgnored private let telemetry: Telemetry
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let usesTimer: Bool
    @ObservationIgnored nonisolated(unsafe) private var timer: Timer?
    @ObservationIgnored private var lastInterval: Double = 1.0
    @ObservationIgnored private var processTask: Task<Void, Never>?
    @ObservationIgnored private var diskTask: Task<Void, Never>?
    @ObservationIgnored private var netProcessTask: Task<Void, Never>?
    @ObservationIgnored private var pingTask: Task<Void, Never>?
    @ObservationIgnored private var publicIPTask: Task<Void, Never>?
    @ObservationIgnored private var wakeObservers: [any NSObjectProtocol] = []
    @ObservationIgnored private var pauseReasons: Set<PauseReason> = []

    private enum PauseReason: Hashable {
        case systemSleep
        case screenSleep
        case sessionInactive
    }

    @ObservationIgnored private var pollStates: [StatsPollSource: StatsPollState] = [:]
    @ObservationIgnored private(set) var pollCounts: [StatsPollSource: Int] = [:]
    @ObservationIgnored private(set) var snapshotPublishCount = 0
    @ObservationIgnored private(set) var timerCreationCount = 0

    @ObservationIgnored private var cachedDisk: DiskStats = .empty
    @ObservationIgnored private var cachedProcesses: (byCPU: [SystemProcessInfo], byRAM: [SystemProcessInfo]) = ([], [])
    @ObservationIgnored private var cachedNetProcesses: [NetworkProcessInfo] = []
    @ObservationIgnored private var prevNetProcessCounters: (
        counters: [Int32: NetworkTelemetryService.ProcessNetCounter], time: Date
    )?

    @ObservationIgnored private var isInternetUp = false
    @ObservationIgnored private var latencyMs: Double?
    @ObservationIgnored private var jitterMs: Double?
    @ObservationIgnored private var lastLatencySampleMs: Double?
    @ObservationIgnored private var connectivityHistory: [Bool] = []
    @ObservationIgnored private var lastPingAt: Date = .distantPast

    @ObservationIgnored private var publicIPv4: String?
    @ObservationIgnored private var publicCountryCode: String?
    @ObservationIgnored private var lastPublicIPFetchAt: Date = .distantPast
    @ObservationIgnored private var lastSeenLocalIP: String?
    @ObservationIgnored private var lastSeenInterface: String?

    init(
        telemetry: Telemetry? = nil,
        now: @escaping @MainActor () -> Date = Date.init,
        usesTimer: Bool = true,
        observeSystemWake: Bool = true
    ) {
        self.telemetry = telemetry ?? .live
        self.now = now
        self.usesTimer = usesTimer
        if observeSystemWake {
            let ws = NSWorkspace.shared.notificationCenter
            let events: [(Notification.Name, PauseReason, Bool)] = [
                (NSWorkspace.willSleepNotification, .systemSleep, true),
                (NSWorkspace.didWakeNotification, .systemSleep, false),
                (NSWorkspace.screensDidSleepNotification, .screenSleep, true),
                (NSWorkspace.screensDidWakeNotification, .screenSleep, false),
                (NSWorkspace.sessionDidResignActiveNotification, .sessionInactive, true),
                (NSWorkspace.sessionDidBecomeActiveNotification, .sessionInactive, false)
            ]
            wakeObservers = events.map { name, reason, shouldPause in
                ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        if shouldPause {
                            self.pauseReasons.insert(reason)
                            self.invalidateTimer()
                        } else {
                            self.pauseReasons.remove(reason)
                            if self.pauseReasons.isEmpty {
                                if reason == .systemSleep {
                                    self.handleWake()
                                } else if self.isRunning, self.hasAnyDemand {
                                    if self.usesTimer, self.timer == nil {
                                        self.armTimer(interval: self.lastInterval)
                                    }
                                    self.update()
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    isolated deinit {
        timer?.invalidate()
        let ws = NSWorkspace.shared.notificationCenter
        for observer in wakeObservers {
            ws.removeObserver(observer)
        }
    }

    var hasAnyDemand: Bool {
        isDashboardActive || activePopover != nil || !menuBarModules.isEmpty
    }

    var hasActiveScheduler: Bool {
        timer != nil
    }

    func hasDemand(for source: StatsPollSource) -> Bool {
        switch source {
        case .cpu:
            return isDashboardActive || activePopover == .cpu || menuBarModules.contains(.cpu)
        case .ram:
            return isDashboardActive || activePopover == .ram || menuBarModules.contains(.ram)
        case .battery:
            return isDashboardActive || activePopover == .battery || menuBarModules.contains(.battery)
        case .network:
            return isDashboardActive || activePopover == .network || menuBarModules.contains(.network)
        case .disk:
            return isDashboardActive || activePopover == .disk || menuBarModules.contains(.disk)
        case .topProcesses:
            return isDashboardActive || activePopover == .cpu || activePopover == .ram || activePopover == .battery
        case .nettop:
            return activePopover == .network
        case .ping, .publicIP:
            return activePopover == .network || isDashboardActive
        }
    }

    func pollState(for source: StatsPollSource) -> StatsPollState {
        pollStates[source] ?? StatsPollState()
    }

    @discardableResult
    func setMenuBarModules(_ modules: Set<StatsModule>) -> Bool {
        guard modules != menuBarModules else { return false }
        let previousModules = menuBarModules
        let previousHadDemand = hasAnyDemand
        menuBarModules = modules
        let didRunImmediate = reconcileDemand(previousHadDemand: previousHadDemand)
        if !didRunImmediate, isRunning, !modules.subtracting(previousModules).isEmpty {
            update()
            return true
        }
        return didRunImmediate
    }

    func start(interval: Double = 1.0) {
        let clampedInterval = max(0.25, interval)
        guard !isRunning else {
            if clampedInterval != lastInterval {
                lastInterval = clampedInterval
                if usesTimer, hasAnyDemand, pauseReasons.isEmpty {
                    armTimer(interval: clampedInterval)
                }
            }
            return
        }

        lastInterval = clampedInterval
        isRunning = true

        if hasAnyDemand, pauseReasons.isEmpty {
            update()
            if usesTimer {
                armTimer(interval: clampedInterval)
            }
        }
    }

    func stop() {
        invalidateTimer()
        for source in StatsPollSource.allCases {
            invalidatePollState(for: source)
        }
        isRunning = false
    }

    func refresh() {
        guard hasAnyDemand else { return }
        update()
    }

    func simulateTick() {
        guard isRunning, hasAnyDemand else { return }
        update()
    }

    func handleWake() {
        guard isRunning, hasAnyDemand else { return }
        for source in StatsPollSource.allCases {
            pollStates[source]?.dirty = false
        }
        update()
        if usesTimer {
            armTimer(interval: lastInterval)
        }
    }

    func refreshNetworkAddress() {
        guard hasDemand(for: .publicIP) else { return }
        lastPublicIPFetchAt = .distantPast
        fetchPublicIPIfNeeded(force: true, currentTime: now())
    }

    func refreshNetworkInterface() {
        guard hasDemand(for: .network) else { return }
        if hasDemand(for: .ping) {
            triggerPing(currentTime: now())
        }
        update()
    }

    private func refreshOnPopoverOpen() {
        guard isRunning, hasAnyDemand else { return }
        update()
    }

    @discardableResult
    private func reconcileDemand(previousHadDemand: Bool) -> Bool {
        for source in StatsPollSource.allCases where !hasDemand(for: source) {
            invalidatePollState(for: source)
        }

        guard isRunning, hasAnyDemand else {
            invalidateTimer()
            return false
        }

        if usesTimer, timer == nil {
            armTimer(interval: lastInterval)
        }

        if !previousHadDemand {
            update()
            return true
        }
        return false
    }

    private func armTimer(interval: Double) {
        invalidateTimer()
        timerCreationCount += 1
        let newTimer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isRunning else { return }
                self.update()
            }
        }
        newTimer.tolerance = min(0.5, interval * 0.2)
        timer = newTimer
        RunLoop.main.add(newTimer, forMode: .common)
    }

    private func invalidateTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func invalidatePollState(for source: StatsPollSource) {
        var state = pollStates[source] ?? StatsPollState()
        state.epoch &+= 1
        state.running = false
        state.dirty = false
        pollStates[source] = state

        switch source {
        case .disk:
            diskTask?.cancel()
            diskTask = nil
        case .topProcesses:
            processTask?.cancel()
            processTask = nil
        case .nettop:
            netProcessTask?.cancel()
            netProcessTask = nil
        case .ping:
            pingTask?.cancel()
            pingTask = nil
        case .publicIP:
            publicIPTask?.cancel()
            publicIPTask = nil
        case .cpu, .ram, .battery, .network:
            break
        }
    }

    private func update() {
        guard hasAnyDemand else { return }
        let currentTime = now()
        let maxPoints = 60

        var cpu = snapshot.cpu
        if hasDemand(for: .cpu) {
            pollCounts[.cpu, default: 0] += 1
            cpu = telemetry.readCPU()
            appendHistory(&cpuHistory, value: cpu.totalUsage, limit: maxPoints)
        }

        var ram = snapshot.ram
        if hasDemand(for: .ram) {
            pollCounts[.ram, default: 0] += 1
            ram = telemetry.readRAM()
            appendHistory(&ramHistory, value: ram.usagePercentage, limit: maxPoints)
        }

        let disk = cachedDisk
        if hasDemand(for: .disk) {
            scheduleDiskIfNeeded()
        }

        var battery = snapshot.battery
        if hasDemand(for: .battery) {
            pollCounts[.battery, default: 0] += 1
            battery = telemetry.readBattery()
        }

        var network = snapshot.network
        if hasDemand(for: .network) {
            pollCounts[.network, default: 0] += 1
            network = telemetry.readNetwork(
                isInternetUp,
                latencyMs,
                jitterMs,
                publicIPv4,
                publicCountryCode,
                connectivityHistory
            )
            appendHistory(&networkDownloadHistory, value: network.downloadBytesPerSecond, limit: maxPoints)
            appendHistory(&networkUploadHistory, value: network.uploadBytesPerSecond, limit: maxPoints)

            if hasDemand(for: .publicIP) {
                if lastSeenLocalIP != network.localIP || lastSeenInterface != network.interfaceName {
                    lastSeenLocalIP = network.localIP
                    lastSeenInterface = network.interfaceName
                    fetchPublicIPIfNeeded(force: true, currentTime: currentTime)
                } else {
                    fetchPublicIPIfNeeded(force: false, currentTime: currentTime)
                }
            } else {
                lastSeenLocalIP = network.localIP
                lastSeenInterface = network.interfaceName
            }
        }

        if hasDemand(for: .ping) {
            let pingCadence: TimeInterval = activePopover == .network ? 2.0 : 10.0
            if currentTime.timeIntervalSince(lastPingAt) >= pingCadence {
                triggerPing(currentTime: currentTime)
            }
        }

        if hasDemand(for: .topProcesses) {
            scheduleTopProcessesIfNeeded()
        }
        if hasDemand(for: .nettop) {
            scheduleNettopIfNeeded()
        }

        if hasDemand(for: .disk) {
            appendHistory(&diskReadHistory, value: disk.readBytesPerSecond, limit: maxPoints)
            appendHistory(&diskWriteHistory, value: disk.writeBytesPerSecond, limit: maxPoints)
        }

        let snap = StatsSnapshot(
            timestamp: currentTime,
            cpu: cpu,
            ram: ram,
            disk: disk,
            battery: battery,
            network: network,
            topProcessesByCPU: hasDemand(for: .topProcesses) ? cachedProcesses.byCPU : [],
            topProcessesByRAM: hasDemand(for: .topProcesses) ? cachedProcesses.byRAM : [],
            topProcessesByNetwork: hasDemand(for: .nettop) ? cachedNetProcesses : []
        )
        snapshot = snap
        snapshotPublishCount += 1
        onUpdate?(snap)
    }

    private func appendHistory(_ array: inout [Double], value: Double, limit: Int) {
        array.append(value)
        if array.count > limit {
            array.removeFirst(array.count - limit)
        }
    }

    private func beginAsyncPoll(for source: StatsPollSource) -> UInt64? {
        guard hasDemand(for: source) else { return nil }
        var state = pollStates[source] ?? StatsPollState()
        if state.running {
            state.dirty = true
            pollStates[source] = state
            return nil
        }
        state.running = true
        state.dirty = false
        pollStates[source] = state
        pollCounts[source, default: 0] += 1
        return state.epoch
    }

    private func completeAsyncPoll(for source: StatsPollSource, capturedEpoch: UInt64) -> Bool? {
        guard let state = pollStates[source], state.epoch == capturedEpoch else { return nil }
        guard hasDemand(for: source) else { return nil }
        var updated = state
        updated.running = false
        let followUp = updated.dirty
        updated.dirty = false
        updated.lastSuccess = now()
        pollStates[source] = updated
        return followUp
    }

    private func scheduleDiskIfNeeded() {
        guard let capturedEpoch = beginAsyncPoll(for: .disk) else { return }
        let sampleDisk = telemetry.sampleDisk
        diskTask = Task { [weak self] in
            let raw = await sampleDisk()
            guard !Task.isCancelled, let self else { return }
            guard let followUp = self.completeAsyncPoll(for: .disk, capturedEpoch: capturedEpoch) else {
                return
            }
            self.diskTask = nil
            self.cachedDisk = self.telemetry.assembleDisk(raw)
            self.projectAsyncUpdate(notifyMenuBar: self.menuBarModules.contains(.disk))
            if followUp {
                self.scheduleDiskIfNeeded()
            }
        }
    }

    private func scheduleTopProcessesIfNeeded() {
        guard let capturedEpoch = beginAsyncPoll(for: .topProcesses) else { return }
        let readTopProcesses = telemetry.readTopProcesses
        processTask = Task { [weak self] in
            let result = await readTopProcesses(8)
            guard !Task.isCancelled, let self else { return }
            guard let followUp = self.completeAsyncPoll(for: .topProcesses, capturedEpoch: capturedEpoch) else {
                return
            }
            self.processTask = nil
            self.cachedProcesses = result
            self.projectAsyncUpdate(notifyMenuBar: false)
            if followUp {
                self.scheduleTopProcessesIfNeeded()
            }
        }
    }

    private func scheduleNettopIfNeeded() {
        guard let capturedEpoch = beginAsyncPoll(for: .nettop) else { return }
        let sampleNetProcesses = telemetry.sampleNetProcesses
        let executablePath = telemetry.executablePath
        netProcessTask = Task { [weak self] in
            let current = await sampleNetProcesses()
            guard !Task.isCancelled, let self else { return }
            guard let followUp = self.completeAsyncPoll(for: .nettop, capturedEpoch: capturedEpoch) else {
                return
            }
            let sampleTime = self.now()
            if let prev = self.prevNetProcessCounters {
                let dt = max(0.2, sampleTime.timeIntervalSince(prev.time))
                var items: [NetworkProcessInfo] = []
                items.reserveCapacity(current.count)
                for (pid, cur) in current {
                    let prevEntry = prev.counters[pid]
                    let dIn = prevEntry.map {
                        cur.bytesIn >= $0.bytesIn ? Double(cur.bytesIn - $0.bytesIn) / dt : 0
                    } ?? 0
                    let dOut = prevEntry.map {
                        cur.bytesOut >= $0.bytesOut ? Double(cur.bytesOut - $0.bytesOut) / dt : 0
                    } ?? 0
                    items.append(NetworkProcessInfo(
                        id: pid,
                        name: cur.name,
                        executablePath: executablePath(pid),
                        downloadBytesPerSecond: dIn,
                        uploadBytesPerSecond: dOut
                    ))
                }
                items.sort {
                    ($0.downloadBytesPerSecond + $0.uploadBytesPerSecond)
                        > ($1.downloadBytesPerSecond + $1.uploadBytesPerSecond)
                }
                self.cachedNetProcesses = Array(items.prefix(8))
            } else {
                var initial: [NetworkProcessInfo] = current.values.prefix(8).map { cur in
                    NetworkProcessInfo(
                        id: cur.pid,
                        name: cur.name,
                        executablePath: executablePath(cur.pid),
                        downloadBytesPerSecond: 0,
                        uploadBytesPerSecond: 0
                    )
                }
                initial.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                self.cachedNetProcesses = initial
            }
            self.prevNetProcessCounters = (current, sampleTime)
            self.netProcessTask = nil
            self.projectAsyncUpdate(notifyMenuBar: false)
            if followUp {
                self.scheduleNettopIfNeeded()
            }
        }
    }

    private func triggerPing(currentTime: Date) {
        guard let capturedEpoch = beginAsyncPoll(for: .ping) else { return }
        lastPingAt = currentTime
        let pingHost = telemetry.pingHost
        pingTask = Task { [weak self] in
            let rtt = await pingHost("1.1.1.1")
            guard !Task.isCancelled, let self else { return }
            guard let followUp = self.completeAsyncPoll(for: .ping, capturedEpoch: capturedEpoch) else {
                return
            }
            let up = rtt != nil
            self.isInternetUp = up
            if let rtt {
                self.latencyMs = rtt
                if let prev = self.lastLatencySampleMs {
                    let diff = abs(rtt - prev)
                    self.jitterMs = self.jitterMs.map { $0 + (diff - $0) / 4.0 } ?? diff
                }
                self.lastLatencySampleMs = rtt
            }
            self.connectivityHistory.append(up)
            if self.connectivityHistory.count > 75 {
                self.connectivityHistory.removeFirst(self.connectivityHistory.count - 75)
            }
            self.pingTask = nil
            if followUp {
                self.triggerPing(currentTime: self.now())
            }
        }
    }

    private func fetchPublicIPIfNeeded(force: Bool, currentTime: Date) {
        let elapsed = currentTime.timeIntervalSince(lastPublicIPFetchAt)
        guard force || (publicIPv4 == nil && elapsed >= 15) || elapsed >= 300 else { return }
        guard let capturedEpoch = beginAsyncPoll(for: .publicIP) else { return }
        lastPublicIPFetchAt = currentTime
        let fetchPublicIP = telemetry.fetchPublicIP
        publicIPTask = Task { [weak self] in
            let info = await fetchPublicIP()
            guard !Task.isCancelled, let self else { return }
            guard let followUp = self.completeAsyncPoll(for: .publicIP, capturedEpoch: capturedEpoch) else {
                return
            }
            if let info {
                self.publicIPv4 = info.ip
                self.publicCountryCode = info.countryCode
            }
            self.publicIPTask = nil
            if followUp {
                self.fetchPublicIPIfNeeded(force: true, currentTime: self.now())
            }
        }
    }

    private func projectAsyncUpdate(notifyMenuBar: Bool) {
        guard hasAnyDemand else { return }
        let cur = snapshot
        let net = NetworkStats(
            interfaceName: cur.network.interfaceName,
            interfaceDisplayName: cur.network.interfaceDisplayName,
            isInterfaceUp: cur.network.isInterfaceUp,
            localIP: cur.network.localIP,
            macAddress: cur.network.macAddress,
            wifiSSID: cur.network.wifiSSID,
            needsLocationPermissionForSSID: cur.network.needsLocationPermissionForSSID,
            isInternetUp: isInternetUp,
            latencyMs: latencyMs,
            jitterMs: jitterMs,
            publicIPv4: publicIPv4,
            publicCountryCode: publicCountryCode,
            downloadBytesPerSecond: cur.network.downloadBytesPerSecond,
            uploadBytesPerSecond: cur.network.uploadBytesPerSecond,
            totalDownloadBytes: cur.network.totalDownloadBytes,
            totalUploadBytes: cur.network.totalUploadBytes,
            connectivityHistory: connectivityHistory
        )
        let updated = StatsSnapshot(
            timestamp: cur.timestamp,
            cpu: cur.cpu,
            ram: cur.ram,
            disk: hasDemand(for: .disk) ? cachedDisk : cur.disk,
            battery: cur.battery,
            network: net,
            topProcessesByCPU: hasDemand(for: .topProcesses) ? cachedProcesses.byCPU : [],
            topProcessesByRAM: hasDemand(for: .topProcesses) ? cachedProcesses.byRAM : [],
            topProcessesByNetwork: hasDemand(for: .nettop) ? cachedNetProcesses : []
        )
        snapshot = updated
        snapshotPublishCount += 1
        if notifyMenuBar {
            onUpdate?(updated)
        }
    }
}
