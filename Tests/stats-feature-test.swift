import Foundation
import Synchronization

@main
@MainActor
struct StatsFeatureTests {
    static var failures = 0
    static var passes = 0

    static func expect(_ condition: Bool, _ message: String) {
        if condition {
            passes += 1
        } else {
            failures += 1
            print("FAIL: \(message)")
        }
    }

    static func main() async {
        print("Testing Stats feature suite...")

        let reader = SystemTelemetryReader.shared

        // 1. CPU Telemetry (sample twice so delta ticks & IOReport frequencies populate)
        _ = reader.readCPU()
        try? await Task.sleep(for: .milliseconds(100))
        let cpu = reader.readCPU()
        expect(cpu.logicalCores >= 1, "Logical CPU core count >= 1 (got \(cpu.logicalCores))")
        expect(cpu.physicalCores >= 1, "Physical CPU core count >= 1 (got \(cpu.physicalCores))")
        expect(cpu.totalUsage >= 0 && cpu.totalUsage <= 100, "CPU usage within 0..100% (got \(cpu.totalUsage))")
        expect(cpu.uptimeSeconds > 0, "System uptime > 0 (got \(cpu.uptimeSeconds)s)")
        expect(cpu.loadAverage1m >= 0 && cpu.loadAverage5m >= 0 && cpu.loadAverage15m >= 0, "Load average non-negative")

        // 2. RAM Telemetry (Activity Monitor / exelban stats formula: app + wired + compressed)
        let ram = reader.readRAM()
        expect(ram.totalBytes > 0, "Total RAM > 0 (got \(ram.totalGB) GB)")
        expect(ram.usedBytes > 0, "Used RAM > 0 (got \(ram.usedGB) GB)")
        expect(ram.usagePercentage > 0 && ram.usagePercentage <= 100, "RAM usage % valid (got \(ram.usagePercentage)%)")
        expect(
            ram.appBytes + ram.wiredBytes + ram.compressedBytes == ram.usedBytes || ram.usedBytes == ram.totalBytes,
            "RAM used matches app + wired + compressed"
        )
        expect(
            ram.pressurePercentage >= 0 && ram.pressurePercentage <= 100,
            "Memory pressure % valid (got \(ram.pressurePercentage)%)")

        // 3. Disk Telemetry
        let disk = reader.readDisk()
        expect(!disk.volumes.isEmpty, "Found at least 1 mounted disk volume")
        if let root = disk.rootVolume {
            expect(root.totalBytes > 0, "Root volume total capacity > 0 (got \(root.totalGB) GB)")
            expect(root.freeBytes > 0, "Root volume free space > 0 (got \(root.freeGB) GB)")
            expect(root.usagePercentage >= 0 && root.usagePercentage <= 100, "Root volume usage % valid")
        } else {
            expect(false, "Root volume found")
        }

        // 4. Battery Telemetry
        let battery = reader.readBattery()
        if battery.hasBattery {
            expect(battery.percentage >= 0 && battery.percentage <= 100, "Battery percentage 0..100 (got \(battery.percentage)%)")
        } else {
            expect(battery.isACConnected, "Desktop Mac is AC connected")
        }

        // 5. Network Telemetry
        let network = reader.readNetwork()
        expect(!network.interfaceName.isEmpty, "Primary interface name not empty (got \(network.interfaceName))")
        expect(!network.interfaceDisplayName.isEmpty, "Interface display name not empty")
        expect(!network.localIP.isEmpty, "Local IP detected (got \(network.localIP))")

        // 6. Top Processes
        let processes = reader.readTopProcesses(limit: 8)
        expect(!processes.byCPU.isEmpty, "Captured top processes by CPU (got \(processes.byCPU.count))")
        expect(!processes.byRAM.isEmpty, "Captured top processes by RAM (got \(processes.byRAM.count))")
        if let topProc = processes.byCPU.first {
            expect(topProc.id > 0, "Top CPU process has valid PID: \(topProc.id) (\(topProc.name))")
        }
        let zeroProcesses = reader.readTopProcesses(limit: 0)
        expect(
            zeroProcesses.byCPU.isEmpty && zeroProcesses.byRAM.isEmpty,
            "Top processes with limit 0 returns empty without spawning /bin/ps")

        // 7. Pure Formatting & Nettop Parsing
        expect(StatsFormatting.bytes(6 * 1_073_741_824) == "6 GB", "Exact GB trims .00")
        expect(StatsFormatting.speed(1024) == "1 KB/s", "Formats KB/s cleanly")
        expect(StatsFormatting.uptime(12 * 3600 + 12 * 60) == "12 hours, 12 minutes", "Formats uptime cleanly")
        expect(StatsFormatting.flag(countryCode: "IN") != nil, "Converts ISO country code to regional flag")
        let sampleNettop = ",bytes_in,bytes_out,\ncom.apple.Safari.1234,4096,1024,\nagy.99,15000,500,\n"
        let parsedNet = NetworkTelemetryService.parseNettopOutput(sampleNettop)
        expect(
            parsedNet[1234]?.name == "com.apple.Safari" && parsedNet[1234]?.bytesIn == 4096,
            "Parses dotted nettop process names")
        expect(parsedNet[99]?.bytesOut == 500, "Parses simple nettop process entries")

        expect(SystemTelemetryReader.counterDelta(current: 5000, previous: 2000) == 3000, "Normal counter delta")
        let wrapDelta = SystemTelemetryReader.counterDelta(current: 1024, previous: UInt64(UInt32.max) - 1023)
        expect(wrapDelta == 2048, "32-bit interface counter rollover delta")
        expect(
            SystemTelemetryReader.counterDelta(current: 500, previous: UInt64(UInt32.max) + 500) == 0,
            "Counter reset returns zero")

        // 8. Full Snapshot capture & hardware sanity checks
        let snapshot = reader.captureSnapshot(processLimit: 5)
        expect(snapshot.cpu.logicalCores >= 1, "Snapshot carries valid CPU stats")
        expect(snapshot.ram.totalBytes > 0, "Snapshot carries valid RAM stats")
        expect(!snapshot.disk.volumes.isEmpty, "Snapshot carries disk volumes")
        expect(
            snapshot.disk.volumes.allSatisfy { $0.totalBytes > 0 && $0.freeBytes > 0 && $0.usedBytes <= $0.totalBytes },
            "All mounted disk volumes report valid non-zero free space"
        )
        if snapshot.battery.hasBattery {
            expect((snapshot.battery.designCapacityMAh ?? 0) > 0, "Battery design capacity populated")
            expect((snapshot.battery.maxCapacityMAh ?? 0) > 0, "Battery max capacity populated")
            expect((1...100).contains(snapshot.battery.healthPercentage ?? 0), "Battery health percentage in 1..100")
            expect((snapshot.battery.voltageMillivolts ?? 0) > 0, "Battery voltage populated")
            if let temp = snapshot.battery.temperature {
                expect(temp > 0 && temp < 120, "Battery temperature in realistic Celsius range (got \(temp))")
            }
        }
        print(
            "Live Battery: cur=\(snapshot.battery.currentCapacityMAh ?? 0) max=\(snapshot.battery.maxCapacityMAh ?? 0) "
                + "design=\(snapshot.battery.designCapacityMAh ?? 0) temp=\(snapshot.battery.temperature ?? -1) "
                + "power=\(snapshot.battery.powerWatts ?? -1)"
        )
        print(
            "Live Network (\(snapshot.network.interfaceName)): downTotal=\(snapshot.network.totalDownloadBytes) "
                + "upTotal=\(snapshot.network.totalUploadBytes)"
        )
        for v in snapshot.disk.volumes {
            print(
                "Live Disk (\(v.name)): freeGB=\(String(format: "%.2f", v.freeGB)) / totalGB=\(String(format: "%.2f", v.totalGB))"
            )
        }

        // 9. Menu bar network speed row ordering (upload on top, download on bottom)
        let networkRows = StatsMenuBarRenderer.networkSpeedRows(upload: "12 KB/s", download: "4 KB/s")
        expect(
            networkRows.top == "12 KB/s" && networkRows.bottom == "4 KB/s",
            "Menu bar network rows place upload on top and download on bottom"
        )

        // 10. AppleSMCReader zero-value decoding regression (valid 0.0 must not be dropped)
        expect(AppleSMCReader.decode(dataType: "flt ", bytes: [0, 0, 0, 0]) == 0.0, "Decodes flt 0.0 instead of nil")
        expect(AppleSMCReader.decode(dataType: "sp78", bytes: [0, 0]) == 0.0, "Decodes sp78 0.0 instead of nil")
        expect(AppleSMCReader.decode(dataType: "ui16", bytes: [0, 0]) == 0.0, "Decodes ui16 0.0 instead of nil")

        // 11. StatsMonitor demand, scheduler idempotency, coalescing, epoch & wake lifecycle
        await testStatsMonitorDemandAndLifecycle()

        if failures > 0 {
            print("FAILED: \(failures) failures in stats feature test")
            exit(1)
        } else {
            print("PASSED: All \(passes) assertions passed")
        }
    }

    private final class ProbeGate: @unchecked Sendable {
        private let lock = Mutex<[CheckedContinuation<Void, Never>]>([])
        private let count = Mutex(0)

        var invocationCount: Int { count.withLock { $0 } }

        func waitIfArmed(armed: @escaping @Sendable () -> Bool) async {
            count.withLock { $0 += 1 }
            guard armed() else { return }
            await withCheckedContinuation { continuation in
                lock.withLock { $0.append(continuation) }
            }
        }

        var waitingCount: Int { lock.withLock { $0.count } }

        func releaseNext() {
            let next: CheckedContinuation<Void, Never>? = lock.withLock { list in
                guard !list.isEmpty else { return nil }
                return list.removeFirst()
            }
            next?.resume()
        }

        func releaseAll() {
            let all = lock.withLock { list -> [CheckedContinuation<Void, Never>] in
                let copy = list
                list.removeAll()
                return copy
            }
            for item in all { item.resume() }
        }
    }

    static func testStatsMonitorDemandAndLifecycle() async {
        var fakeTime = Date(timeIntervalSince1970: 1_750_000_000)
        let holdDisk = Mutex(false)
        let holdNettop = Mutex(false)
        let diskGate = ProbeGate()
        let nettopGate = ProbeGate()

        let telemetry = StatsMonitor.Telemetry(
            readCPU: {
                CPUStats(
                    totalUsage: 22, userPercentage: 14, systemPercentage: 8, idlePercentage: 78,
                    physicalCores: 4, logicalCores: 8, efficiencyUsage: 10, performanceUsage: 34,
                    uptimeSeconds: 100, loadAverage1m: 1, loadAverage5m: 1, loadAverage15m: 1,
                    allCoresFrequencyMHz: nil, efficiencyFrequencyMHz: nil, performanceFrequencyMHz: nil,
                    coreBreakdown: []
                )
            },
            readRAM: {
                RAMStats(
                    usedBytes: 4_000_000_000, freeBytes: 4_000_000_000, appBytes: 2_000_000_000,
                    activeBytes: 1_000_000_000, inactiveBytes: 1_000_000_000, wiredBytes: 1_500_000_000,
                    compressedBytes: 500_000_000, totalBytes: 8_000_000_000, swapUsedBytes: 0,
                    swapTotalBytes: 0, pressurePercentage: 25, pressureLevel: .normal
                )
            },
            readBattery: { .empty },
            readNetwork: { isUp, latency, jitter, ipv4, country, history in
                NetworkStats(
                    interfaceName: "en0", interfaceDisplayName: "Wi-Fi", isInterfaceUp: true,
                    localIP: "192.168.1.2", macAddress: "00:00:00:00:00:00", wifiSSID: nil,
                    needsLocationPermissionForSSID: false, isInternetUp: isUp,
                    latencyMs: latency, jitterMs: jitter, publicIPv4: ipv4,
                    publicCountryCode: country, downloadBytesPerSecond: 1024, uploadBytesPerSecond: 512,
                    totalDownloadBytes: 10_000, totalUploadBytes: 5_000, connectivityHistory: history
                )
            },
            sampleDisk: {
                await diskGate.waitIfArmed { holdDisk.withLock { $0 } }
                return SystemTelemetryReader.RawDiskSample(
                    volumes: [DiskVolume(
                        name: "Macintosh HD", mountPath: "/", fileSystemType: "APFS", isRemovable: false,
                        totalBytes: 500_000_000_000, freeBytes: 250_000_000_000, usedBytes: 250_000_000_000
                    )],
                    totalRead: 1000,
                    totalWrite: 500,
                    sampledAt: Date(timeIntervalSince1970: 1_750_000_000)
                )
            },
            assembleDisk: { raw in
                DiskStats(volumes: raw.volumes, readBytesPerSecond: 100, writeBytesPerSecond: 50,
                          totalReadBytes: raw.totalRead, totalWriteBytes: raw.totalWrite)
            },
            readTopProcesses: { _ in
                ([SystemProcessInfo(id: 10, name: "synth", cpuPercentage: 12, memoryBytes: 100_000)], [])
            },
            sampleNetProcesses: {
                await nettopGate.waitIfArmed { holdNettop.withLock { $0 } }
                return [42: NetworkTelemetryService.ProcessNetCounter(
                    pid: 42, name: "curl-synth", bytesIn: 2048, bytesOut: 1024
                )]
            },
            executablePath: { _ in nil },
            pingHost: { _ in 12.5 },
            fetchPublicIP: { NetworkTelemetryService.PublicIPInfo(ip: "203.0.113.1", countryCode: "US") }
        )

        // Part A: Hidden 300s without demand -> 0 polls, 0 publishes, 0 active scheduler
        let monitor = StatsMonitor(
            telemetry: telemetry,
            now: { fakeTime },
            usesTimer: false,
            observeSystemWake: false
        )
        monitor.start(interval: 1.0)
        for _ in 0..<300 {
            fakeTime = fakeTime.addingTimeInterval(1)
            monitor.simulateTick()
        }
        expect(!monitor.hasActiveScheduler, "no scheduler active when hidden with zero demand")
        expect(monitor.pollCounts.values.reduce(0, +) == 0, "hidden 300s without demand runs 0 polls")
        expect(monitor.snapshotPublishCount == 0, "hidden 300s without demand publishes 0 snapshots")

        let hiddenTimerMonitor = StatsMonitor(
            telemetry: telemetry,
            now: { fakeTime },
            usesTimer: true,
            observeSystemWake: false
        )
        hiddenTimerMonitor.start(interval: 0.25)
        expect(
            !hiddenTimerMonitor.hasActiveScheduler
                && hiddenTimerMonitor.timerCreationCount == 0
                && hiddenTimerMonitor.pollCounts.isEmpty,
            "usesTimer=true with zero demand creates zero schedulers and zero polls"
        )
        hiddenTimerMonitor.stop()

        // Part B: Menu bar CPU + Network only -> zero detail-only polls (topProcesses, nettop, ping, publicIP, disk)
        monitor.setMenuBarModules([.cpu, .network])
        expect(monitor.pollCounts[.cpu] == 1 && monitor.pollCounts[.network] == 1, "first menu sample arrives immediately")
        for _ in 0..<60 {
            fakeTime = fakeTime.addingTimeInterval(1)
            monitor.simulateTick()
        }
        expect((monitor.pollCounts[.cpu] ?? 0) == 61, "CPU menu bar stays fresh across 60 ticks")
        expect((monitor.pollCounts[.network] ?? 0) == 61, "Network menu bar stays fresh across 60 ticks")
        expect((monitor.pollCounts[.disk] ?? 0) == 0, "disk not polled when only CPU+Network menu bar enabled")
        expect((monitor.pollCounts[.topProcesses] ?? 0) == 0, "topProcesses not polled for menu bar only")
        expect((monitor.pollCounts[.nettop] ?? 0) == 0, "nettop not polled for menu bar only")
        expect((monitor.pollCounts[.ping] ?? 0) == 0, "ping not polled for menu bar only")
        expect((monitor.pollCounts[.publicIP] ?? 0) == 0, "publicIP not polled for menu bar only")

        // Part C: Repeated start() idempotency with real timer enabled
        let timerMonitor = StatsMonitor(
            telemetry: telemetry,
            now: { fakeTime },
            usesTimer: true,
            observeSystemWake: false
        )
        timerMonitor.setMenuBarModules([.cpu])
        timerMonitor.start(interval: 60.0)
        timerMonitor.start(interval: 60.0)
        timerMonitor.start(interval: 60.0)
        expect(timerMonitor.timerCreationCount == 1 && timerMonitor.hasActiveScheduler, "repeated start keeps 1 scheduler")
        timerMonitor.stop()
        expect(!timerMonitor.hasActiveScheduler, "stop tears down timer")

        // Part D: 20 busy ticks -> <= 1 follow-up (dirty coalescing)
        holdDisk.withLock { $0 = true }
        monitor.setMenuBarModules([.disk])
        for _ in 0..<50 where diskGate.waitingCount == 0 {
            try? await Task.sleep(for: .milliseconds(2))
        }
        expect((monitor.pollCounts[.disk] ?? 0) == 1, "initial disk poll started once")
        for _ in 0..<20 {
            fakeTime = fakeTime.addingTimeInterval(1)
            monitor.simulateTick()
        }
        expect((monitor.pollCounts[.disk] ?? 0) == 1, "20 busy ticks do not spawn overlapping disk tasks")
        expect(monitor.pollState(for: .disk).dirty, "busy ticks coalesce into single dirty flag")
        holdDisk.withLock { $0 = false }
        diskGate.releaseAll()
        for _ in 0..<100 where (monitor.pollCounts[.disk] ?? 0) < 2 || monitor.pollState(for: .disk).running {
            try? await Task.sleep(for: .milliseconds(2))
        }
        expect((monitor.pollCounts[.disk] ?? 0) == 2, "20 busy ticks trigger at most 1 follow-up")
        expect(!monitor.pollState(for: .disk).dirty && !monitor.pollState(for: .disk).running, "follow-up settles cleanly")

        // Part E: Hide / stop / reopen while pending -> 0 stale publishes & immediate fresh value
        holdNettop.withLock { $0 = true }
        monitor.activePopover = .network
        for _ in 0..<50 where nettopGate.waitingCount == 0 {
            try? await Task.sleep(for: .milliseconds(2))
        }
        let pubBeforeHide = monitor.snapshotPublishCount
        let oldEpoch = monitor.pollState(for: .nettop).epoch
        monitor.activePopover = nil // consumer disappears while nettop is in-flight
        expect(monitor.pollState(for: .nettop).epoch == oldEpoch &+ 1, "losing consumer bumps nettop epoch")
        holdNettop.withLock { $0 = false }
        nettopGate.releaseAll()
        try? await Task.sleep(for: .milliseconds(20))
        expect(monitor.snapshotPublishCount == pubBeforeHide, "stale nettop completion after hide triggers 0 publishes")
        expect(monitor.snapshot.topProcessesByNetwork.isEmpty, "stale nettop completion does not populate snapshot")

        // Reopen while old held request resolves after new request starts
        holdNettop.withLock { $0 = true }
        monitor.activePopover = .network
        for _ in 0..<50 where nettopGate.waitingCount == 0 {
            try? await Task.sleep(for: .milliseconds(2))
        }
        monitor.activePopover = nil
        monitor.activePopover = .network
        for _ in 0..<50 where nettopGate.waitingCount < 2 {
            try? await Task.sleep(for: .milliseconds(2))
        }
        let newEpoch = monitor.pollState(for: .nettop).epoch
        let reopenPubCount = monitor.snapshotPublishCount
        holdNettop.withLock { $0 = false }
        nettopGate.releaseNext() // stale session 1 resolves first
        try? await Task.sleep(for: .milliseconds(15))
        expect(monitor.snapshotPublishCount == reopenPubCount, "stale nettop completion publishes 0 snapshots")
        expect(monitor.pollState(for: .nettop).epoch == newEpoch, "stale nettop completion cannot clear newer epoch")
        expect(monitor.pollState(for: .nettop).running, "stale nettop completion cannot clear newer running handle")
        nettopGate.releaseNext() // fresh session 2 resolves
        for _ in 0..<50 where monitor.pollState(for: .nettop).running {
            try? await Task.sleep(for: .milliseconds(2))
        }
        expect(monitor.snapshot.topProcessesByNetwork.count == 1, "fresh reopened session populates network processes")

        // stop()-while-pending -> start() -> fresh session resolves cleanly
        monitor.activePopover = nil
        holdNettop.withLock { $0 = true }
        monitor.activePopover = .network
        for _ in 0..<50 where nettopGate.waitingCount == 0 {
            try? await Task.sleep(for: .milliseconds(2))
        }
        let stopEpoch = monitor.pollState(for: .nettop).epoch
        monitor.stop()
        monitor.start(interval: 1.0)
        for _ in 0..<50 where nettopGate.waitingCount < 2 {
            try? await Task.sleep(for: .milliseconds(2))
        }
        let restartedEpoch = monitor.pollState(for: .nettop).epoch
        expect(restartedEpoch != stopEpoch, "stop-while-pending + start rotates epoch")
        let restartedPub = monitor.snapshotPublishCount
        holdNettop.withLock { $0 = false }
        nettopGate.releaseNext()
        try? await Task.sleep(for: .milliseconds(15))
        expect(monitor.snapshotPublishCount == restartedPub, "pre-stop stale nettop completion ignored after restart")
        nettopGate.releaseNext()
        for _ in 0..<50 where monitor.pollState(for: .nettop).running {
            try? await Task.sleep(for: .milliseconds(2))
        }
        expect(
            !monitor.pollState(for: .nettop).running && monitor.snapshotPublishCount > restartedPub,
            "restarted nettop settles cleanly")

        // Part F: Wake triggers at most 1 fresh sample
        monitor.activePopover = nil
        monitor.setMenuBarModules([.cpu])
        let cpuBeforeWake = monitor.pollCounts[.cpu] ?? 0
        monitor.handleWake()
        expect((monitor.pollCounts[.cpu] ?? 0) == cpuBeforeWake + 1, "wake triggers at most 1 fresh sample")

        monitor.stop()
        expect(!monitor.isRunning && !monitor.hasActiveScheduler, "monitor stops cleanly")
    }
}
