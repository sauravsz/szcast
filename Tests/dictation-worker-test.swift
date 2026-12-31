import CryptoKit
import Foundation
import Synchronization

@main
struct DictationWorkerTest {
    @MainActor private final class Readiness { var count = 0; var workers = 0 }

    @MainActor
    static func main() async throws {
        if CommandLine.arguments.contains("--competing-download") {
            do {
                try await DictationModelDownloader.download(
                    .redux,
                    destination: URL(fileURLWithPath: CommandLine.arguments.last!),
                    baseURL: URL(string: "https://dictation.test/")!, protocolClasses: [DownloadFixture.self])
                fatalError("Another process acquired the same download root")
            } catch DictationWire.Failure.busy { return }
        }
        if CommandLine.arguments.contains("--arg-domain-probe") {
            try verifyArgumentDomainProbe()
            return
        }
        if CommandLine.arguments.contains("--fixture") { try fixture(); return }
        let executable = URL(fileURLWithPath: CommandLine.arguments[0])
        let worker = try DictationWorker(executable: executable, arguments: ["--fixture"])
        let readiness = Readiness()
        for model in DictationModel.allCases {
            let samples = [Float](repeating: 0.125, count: 16_000)
            let request = DictationWire.Request(
                id: UUID(), model: model,
                directory: URL(fileURLWithPath: "/tmp/models"), sampleCount: samples.count,
                language: nil)
            let text = try await worker.transcribeTimed(samples, request: request) { readiness.count += 1 }.text
            guard text == model.rawValue else { fatalError("Model response did not match its request") }
        }
        guard readiness.count == DictationModel.allCases.count else { fatalError("Missing readiness event") }
        await worker.stop()
        await worker.stop()

        for behavior in ["crash", "wait"] {
            let worker = try DictationWorker(executable: executable, arguments: ["--fixture", behavior])
            let samples = [Float](repeating: 0, count: 1_000_000)
            let request = DictationWire.Request(
                id: UUID(), model: .ultra,
                directory: URL(fileURLWithPath: "/tmp/models"), sampleCount: samples.count,
                language: nil)
            let ready = AsyncStream<Void>.makeStream()
            let task = Task {
                try await worker.transcribeTimed(samples, request: request) { ready.continuation.yield(()) }.text
            }
            if behavior == "wait" {
                var iterator = ready.stream.makeAsyncIterator()
                _ = await iterator.next()
                task.cancel()
            }
            do {
                _ = try await task.value
                fatalError("Unexpected successful transcription")
            } catch {}
            await worker.stop()
        }
        let root = FileManager.default.temporaryDirectory.appending(path: "dictation-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        for model in DictationModel.allCases {
            let directory = root.appending(path: model.folderName)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for name in model.requiredFiles {
                let target = directory.appending(path: name)
                try FileManager.default.createDirectory(
                    at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data([0]).write(to: target)
            }
        }
        let store = DictationModelStore(idleRelease: .never, root: root) {
            readiness.workers += 1
            return try DictationWorker(executable: executable, arguments: ["--fixture"])
        }
        guard store.installedModels.count == DictationModel.allCases.count,
            try await store.installedSize(.redux) == Int64(DictationModel.redux.requiredFiles.count)
        else {
            fatalError("Installed model metadata is incorrect")
        }
        let cancelled = Task { try await store.transcribeTimed([0], model: .redux).text }
        cancelled.cancel()
        do {
            _ = try await cancelled.value
            fatalError("Cancelled transcription started")
        } catch is CancellationError {}
        guard readiness.workers == 0, store.loadedModel == nil, !store.transcribing else {
            fatalError("Cancelled transcription launched a helper")
        }
        for model in [DictationModel.redux, .redux, .ultra] {
            let timed = try await store.transcribeTimed([0], model: model)
            guard timed.text == model.rawValue, store.loadedModel == model, !store.transcribing else {
                fatalError("Model store failed to finish a request")
            }
            guard let timings = timed.timings, timings.vadMs == 12.5, timings.asrMs == 34.0,
                  timings.diarizationMs == 5.0, timings.totalMs == 51.5 else {
                fatalError("DictationModelStore.transcribeTimed dropped DictationStageTimings (D-P2-01)")
            }
        }
        let multiSamples = [Float](repeating: 0, count: DictationWire.maximumSamples + 16_000)
        let multiTimed = try await store.transcribeTimed(multiSamples, model: .ultra)
        guard let multiTimings = multiTimed.timings,
              multiTimings.vadMs == 25.0, multiTimings.asrMs == 68.0,
              multiTimings.diarizationMs == 10.0, multiTimings.totalMs == 103.0 else {
            fatalError("DictationModelStore.transcribeTimed failed to sum multi-chunk timings (D-P2-01)")
        }
        guard readiness.workers == 2 else { fatalError("Worker reuse or model-switch cleanup failed") }
        store.prewarm(.redux)
        store.prewarm(.ultra)
        for _ in 0..<40 where store.isPrewarming {
            try await Task.sleep(for: .milliseconds(50))
        }
        guard !store.isPrewarming, store.loadedModel == .ultra, store.isWorkerRunning else {
            fatalError("Rapid prewarm model switch left stale warming state")
        }
        try await store.delete(.ultra)
        guard store.loadedModel == nil, store.removing == nil, !store.isInstalled(.ultra),
            !FileManager.default.fileExists(
                atPath: root.appending(path: DictationModel.ultra.folderName).path)
        else {
            fatalError("Model removal retained files or a loaded helper")
        }
        await store.stop()
        try await testReleaseLifecycleAndGuards(
            executable: executable, root: root, testRoot: root.appending(path: "release-lifecycle"))
        try testStoredDefaultsMatrix()
        try verifyArgumentDomainSubprocess(executable: executable)
        try await testDeterministicIdleReleaseSchedule(
            executable: executable, testRoot: root.appending(path: "deterministic-release"))
        try await testDownload(root: root.appending(path: "downloads"))
        print("Dictation worker reuse, switching, removal, cancellation and broken pipes passed")
    }

    @MainActor
    private static func testReleaseLifecycleAndGuards(
        executable: URL, root _: URL, testRoot: URL
    ) async throws {
        for model in DictationModel.allCases {
            let directory = testRoot.appending(path: model.folderName)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for name in model.requiredFiles {
                let target = directory.appending(path: name)
                try FileManager.default.createDirectory(
                    at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data([0]).write(to: target)
            }
        }
        // 1. Expired timer for worker A after worker B starts keeps worker B alive.
        var spawned = 0
        let epochStore = DictationModelStore(
            idleRelease: .oneMinute,
            root: testRoot,
            releaseDelayOverride: .milliseconds(1_200)
        ) {
            spawned += 1
            return try DictationWorker(executable: executable, arguments: ["--fixture"])
        }
        let timerAStart = ContinuousClock.now
        _ = try await epochStore.transcribeTimed([0], model: .redux)
        let epochAfterA = epochStore.releaseEpochForTesting
        let workerAID = epochStore.activeWorkerIdentityForTesting
        guard workerAID != nil, epochStore.hasPendingReleaseTimerForTesting else {
            fatalError("Expected armed release timer after transcribeTimed")
        }
        // Wait partway through timer A, then switch models to spawn worker B before timer A expires.
        try await Task.sleep(for: .milliseconds(500))
        _ = try await epochStore.transcribeTimed([0], model: .ultra)
        let timerBStart = ContinuousClock.now
        let epochAfterB = epochStore.releaseEpochForTesting
        let workerBID = epochStore.activeWorkerIdentityForTesting
        guard epochAfterB > epochAfterA, workerBID != nil, workerBID != workerAID else {
            fatalError("Model switch did not advance release epoch and spawn worker B")
        }
        // Wait past timer A's original deadline while B still has wide CI scheduler headroom.
        let waitUntilPastA = timerAStart + .milliseconds(1_300)
        if waitUntilPastA > ContinuousClock.now {
            try await Task.sleep(for: waitUntilPastA - ContinuousClock.now)
        }
        let workerBDeadline = timerBStart + .milliseconds(1_200)
        guard ContinuousClock.now < workerBDeadline else {
            fatalError("CI scheduler stalled past worker B's real deadline during smoke check")
        }
        guard epochStore.activeWorkerIdentityForTesting == workerBID, epochStore.isWorkerRunning else {
            fatalError("Stale timer A released worker B")
        }
        // 2. Switching idleRelease to .never invalidates timer B and causes zero idle releases.
        let epochBeforeNever = epochStore.releaseEpochForTesting
        epochStore.setIdleRelease(.never)
        guard epochStore.releaseEpochForTesting > epochBeforeNever,
            !epochStore.hasPendingReleaseTimerForTesting
        else {
            fatalError("setIdleRelease(.never) did not invalidate pending timer")
        }
        try await Task.sleep(for: .milliseconds(250))
        guard epochStore.isWorkerRunning, epochStore.activeWorkerIdentityForTesting == workerBID else {
            fatalError(".never preference released worker while idle")
        }
        // 3. Repeated wake does not multiply helpers or release under .never.
        epochStore.handleDidWake()
        epochStore.handleDidWake()
        guard spawned == 2, epochStore.isWorkerRunning, !epochStore.hasPendingReleaseTimerForTesting else {
            fatalError("Repeated wake under .never multiplied helpers or armed timer")
        }
        // 4. Arming 1-minute release and waiting lets idle timer release cleanly.
        epochStore.setIdleRelease(.oneMinute)
        guard epochStore.hasPendingReleaseTimerForTesting else {
            fatalError("Re-enabling idle release did not arm timer")
        }
        let releaseDeadline = ContinuousClock.now + .seconds(4)
        while epochStore.isWorkerRunning && ContinuousClock.now < releaseDeadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        guard !epochStore.isWorkerRunning, epochStore.activeWorkerIdentityForTesting == nil else {
            fatalError("Idle release timer did not release idle worker")
        }
        // 5. Repeated prewarm start/cancel/restart and sleep/memory pressure leave at most 1 helper.
        var cycleWorkers = 0
        let cycleStore = DictationModelStore(
            idleRelease: .oneMinute,
            root: testRoot,
            releaseDelayOverride: .milliseconds(120)
        ) {
            cycleWorkers += 1
            return try DictationWorker(executable: executable, arguments: ["--fixture"])
        }
        cycleStore.prewarm(.redux)
        cycleStore.prewarm(.ultra)
        cycleStore.prewarm(.redux)
        for _ in 0..<40 where cycleStore.isPrewarming {
            try await Task.sleep(for: .milliseconds(50))
        }
        guard cycleStore.loadedModel == .redux, cycleStore.isWorkerRunning else {
            fatalError("Rapid prewarm start/cancel/restart left broken worker state")
        }
        let prewarmedWorker = cycleStore.activeWorkerIdentityForTesting
        cycleStore.handleDidWake()
        guard cycleStore.activeWorkerIdentityForTesting == prewarmedWorker else {
            fatalError("Wake respawned a duplicate worker")
        }
        await cycleStore.handleMemoryPressure()
        guard !cycleStore.isWorkerRunning, cycleStore.activeWorkerIdentityForTesting == nil else {
            fatalError("Memory pressure did not release idle worker")
        }
        // 6. prepareForTermination clears worker and pending release timer.
        _ = try await cycleStore.transcribeTimed([0], model: .ultra)
        guard cycleStore.isWorkerRunning, cycleStore.hasPendingReleaseTimerForTesting else {
            fatalError("Expected active worker and timer before termination")
        }
        cycleStore.prepareForTermination()
        guard !cycleStore.isWorkerRunning,
            !cycleStore.hasPendingReleaseTimerForTesting,
            cycleStore.activeWorkerIdentityForTesting == nil
        else {
            fatalError("prepareForTermination left active worker or release timer")
        }
        await epochStore.stop()
        _ = testRoot
    }

    private static func verifyArgumentDomainProbe() throws {
        let d = UserDefaults.standard
        let checks: [(String, Int?)] = [
            ("dictationIdleReleaseMinutes", 1),
            ("dictationS1IdleReleaseMinutes", 30),
            ("notetakerMaxDurationMinutes", 60),
            ("calendarLauncherLimit", 0),
            // Bare "-1" starts with '-', so Foundation's NSArgumentDomain treats it as a flag and drops it.
            ("hideCurrentEvent", nil),
            ("invalidInt", nil),
            ("boolArg", nil),
            ("floatArg", nil)
        ]
        for (key, expected) in checks {
            let actual = StoredDefaults.int(forKey: key, in: d)
            guard actual == expected else {
                fatalError("NSArgumentDomain \(key): expected \(String(describing: expected)), got \(String(describing: actual))")
            }
        }
        guard StoredDefaults.int(forKey: "dictationIdleReleaseMinutes", in: d)
            .flatMap(DictationIdleRelease.init(rawValue:)) == .oneMinute
        else {
            fatalError("NSArgumentDomain dictationIdleReleaseMinutes did not decode .oneMinute")
        }
        guard StoredDefaults.int(forKey: "dictationS1IdleReleaseMinutes", in: d)
            .flatMap(DictationIdleRelease.init(rawValue:)) == .thirtyMinutes
        else {
            fatalError("NSArgumentDomain dictationS1IdleReleaseMinutes did not decode .thirtyMinutes")
        }
    }

    private static func verifyArgumentDomainSubprocess(executable: URL) throws {
        let proc = Process()
        proc.executableURL = executable
        proc.arguments = [
            "--arg-domain-probe",
            "-dictationIdleReleaseMinutes", "1",
            "-dictationS1IdleReleaseMinutes", "30",
            "-notetakerMaxDurationMinutes", "60",
            "-calendarLauncherLimit", "0",
            "-hideCurrentEvent", "-1",
            "-invalidInt", "abc",
            "-boolArg", "YES",
            "-floatArg", "1.0"
        ]
        try proc.run()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else {
            fatalError("NSArgumentDomain subprocess probe failed with status \(proc.terminationStatus)")
        }
    }

    private static func testStoredDefaultsMatrix() throws {
        let suite = "com.sauravsz.szcast.test.\(UUID().uuidString)"
        guard let d = UserDefaults(suiteName: suite) else { fatalError("Failed to create test suite") }
        defer { d.removePersistentDomain(forName: suite) }

        for (k, v) in [("i0", 0), ("i1", 1), ("i30", 30), ("im1", -1), ("i120", 120)] {
            d.set(v, forKey: k)
            guard StoredDefaults.int(forKey: k, in: d) == v else { fatalError("Int mismatch for \(k)") }
        }
        d.set(NSNumber(value: Int32(5)), forKey: "i32")
        d.set(NSNumber(value: Int64(60)), forKey: "i64")
        guard StoredDefaults.int(forKey: "i32", in: d) == 5,
            StoredDefaults.int(forKey: "i64", in: d) == 60
        else { fatalError("NSNumber integer subtype failed") }

        let rejected: [(String, Any)] = [
            ("bTrue", true),
            ("bFalse", false),
            ("cfTrue", kCFBooleanTrue as Any),
            ("cfFalse", kCFBooleanFalse as Any),
            ("numTrue", NSNumber(value: true)),
            ("numFalse", NSNumber(value: false)),
            ("dblOne", Double(1.0)),
            ("dblFrac", Double(1.5)),
            ("fltThirty", Float(30.0)),
            ("fltZero", Float(0.0)),
            ("sEmpty", ""),
            ("sSpaces", "   "),
            ("sFloat", "1.0"),
            ("sFrac", "1.5"),
            ("sBool", "true"),
            ("sWord", "five"),
            ("sUnit", "1 min"),
            ("sOverflow", "99999999999999999999999999"),
            ("arr", [1]),
            ("dict", ["v": 1]),
            ("data", Data([1])),
            ("date", Date())
        ]
        for (k, v) in rejected {
            d.set(v, forKey: k)
            guard StoredDefaults.int(forKey: k, in: d) == nil else {
                fatalError("Expected nil for \(k)")
            }
        }
        let strings: [(String, String, Int)] = [
            ("s1", "1", 1), ("s30", "30", 30), ("sm1", "-1", -1),
            ("sPad", " 10\n", 10), ("sPlus", "+5", 5), ("s0", "0", 0)
        ]
        for (k, raw, expected) in strings {
            d.set(raw, forKey: k)
            guard StoredDefaults.int(forKey: k, in: d) == expected else {
                fatalError("String parse failed for \(k)")
            }
        }
        guard StoredDefaults.int(forKey: "absent", in: d) == nil else {
            fatalError("Missing key should return nil")
        }
    }

    @MainActor
    private final class FakeSleeper {
        struct Waiter {
            let interval: Duration
            let tolerance: Duration
            let continuation: CheckedContinuation<Void, Never>
            var cancelled = false
        }

        private(set) var waiters: [Waiter] = []
        private var resumed: Set<Int> = []

        func sleep(interval: Duration, tolerance: Duration) async {
            let idx = waiters.count
            await withTaskCancellationHandler {
                await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                    if Task.isCancelled {
                        self.resumed.insert(idx)
                        self.waiters.append(
                            Waiter(interval: interval, tolerance: tolerance, continuation: cont, cancelled: true))
                        cont.resume()
                        return
                    }
                    self.waiters.append(Waiter(interval: interval, tolerance: tolerance, continuation: cont))
                }
            } onCancel: {
                Task { @MainActor [weak self] in
                    self?.cancel(idx)
                }
            }
        }

        private func cancel(_ idx: Int) {
            guard waiters.indices.contains(idx) else { return }
            waiters[idx].cancelled = true
            resume(idx)
        }

        func resume(_ idx: Int) {
            guard waiters.indices.contains(idx), !resumed.contains(idx) else { return }
            resumed.insert(idx)
            waiters[idx].continuation.resume()
        }

        func waitUntilCount(_ expected: Int) async {
            for _ in 0..<200 where waiters.count < expected {
                await Task.yield()
            }
            guard waiters.count >= expected else {
                fatalError("Timed out waiting for \(expected) FakeSleeper waiters (got \(waiters.count))")
            }
        }
    }

    @MainActor
    private static func testDeterministicIdleReleaseSchedule(
        executable: URL, testRoot: URL
    ) async throws {
        for model in DictationModel.allCases {
            let directory = testRoot.appending(path: model.folderName)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for name in model.requiredFiles {
                let target = directory.appending(path: name)
                try FileManager.default.createDirectory(
                    at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data([0]).write(to: target)
            }
        }
        var fakeNow = ContinuousClock.now
        let sleeper = FakeSleeper()
        let e2eSuite = "com.sauravsz.szcast.e2e.\(UUID().uuidString)"
        guard let e2eDefaults = UserDefaults(suiteName: e2eSuite) else {
            fatalError("Failed to create e2e test suite")
        }
        defer { e2eDefaults.removePersistentDomain(forName: e2eSuite) }
        e2eDefaults.set("1", forKey: "k")
        guard let parsed = StoredDefaults.int(forKey: "k", in: e2eDefaults)
            .flatMap(DictationIdleRelease.init(rawValue:)),
            parsed == .oneMinute
        else { fatalError("Expected .oneMinute from string '1'") }

        let store = DictationModelStore(
            idleRelease: parsed,
            root: testRoot,
            releaseDelayOverride: nil,
            makeWorker: {
                try DictationWorker(executable: executable, arguments: ["--fixture"])
            },
            releaseNow: { fakeNow },
            releaseSleep: { interval, tolerance in
                await sleeper.sleep(interval: interval, tolerance: tolerance)
            },
            monitorsMemoryPressure: false
        )
        // 1. Real 60s interval + 1s tolerance and exact ReleaseSchedule state.
        _ = try await store.transcribeTimed([0], model: .redux)
        await sleeper.waitUntilCount(1)
        let workerAID = store.activeWorkerIdentityForTesting
        let schedA = store.activeReleaseScheduleForTesting
        guard sleeper.waiters[0].interval == .seconds(60),
            sleeper.waiters[0].tolerance == .seconds(1),
            let schedA, schedA.workerID == workerAID,
            schedA.preference == .oneMinute,
            schedA.deadline == fakeNow + .seconds(60)
        else { fatalError("Real 60s schedule mismatch") }

        // 2. Switch model -> waiter 0 cancelled, worker B gets fresh 60s waiter 1; stale resume keeps B alive.
        _ = try await store.transcribeTimed([0], model: .ultra)
        await sleeper.waitUntilCount(2)
        let workerBID = store.activeWorkerIdentityForTesting
        guard workerBID != workerAID,
            store.activeReleaseScheduleForTesting?.epoch ?? 0 > schedA.epoch,
            sleeper.waiters[1].interval == .seconds(60)
        else { fatalError("Model switch did not replace schedule") }
        sleeper.resume(0)
        await Task.yield()
        guard store.isWorkerRunning, store.activeWorkerIdentityForTesting == workerBID else {
            fatalError("Stale waiter 0 released worker B")
        }

        // 3. setIdleRelease(.thirtyMinutes) replaces deadline with 1800s.
        store.setIdleRelease(.thirtyMinutes)
        await sleeper.waitUntilCount(3)
        guard sleeper.waiters[2].interval == .seconds(1800),
            sleeper.waiters[2].tolerance == .seconds(1),
            store.activeReleaseScheduleForTesting?.preference == .thirtyMinutes,
            store.activeReleaseScheduleForTesting?.deadline == fakeNow + .seconds(1800)
        else { fatalError("30m preference did not reschedule to 1800s") }

        // 4. Resuming waiter 2 releases worker B cleanly.
        sleeper.resume(2)
        for _ in 0..<200 where store.isWorkerRunning {
            await Task.yield()
        }
        guard !store.isWorkerRunning,
            store.activeWorkerIdentityForTesting == nil,
            store.activeReleaseScheduleForTesting == nil,
            !store.hasPendingReleaseTimerForTesting
        else { fatalError("Resuming waiter 2 did not release worker B") }

        // 5. Overdue handleDidWake() releases immediately when fakeNow advances past deadline.
        store.setIdleRelease(.oneMinute)
        _ = try await store.transcribeTimed([0], model: .redux)
        await sleeper.waitUntilCount(4)
        fakeNow += .seconds(61)
        store.handleDidWake()
        for _ in 0..<200 where store.isWorkerRunning {
            await Task.yield()
        }
        guard !store.isWorkerRunning, store.activeWorkerIdentityForTesting == nil else {
            fatalError("Overdue handleDidWake() did not release worker")
        }

        // 6. handleWillSleep() releases idle worker using guarded epoch.
        _ = try await store.transcribeTimed([0], model: .redux)
        await sleeper.waitUntilCount(5)
        store.handleWillSleep()
        for _ in 0..<200 where store.isWorkerRunning {
            await Task.yield()
        }
        guard !store.isWorkerRunning, store.activeWorkerIdentityForTesting == nil else {
            fatalError("handleWillSleep() did not release worker")
        }

        // 7. prewarm() on already-loaded model re-arms a fresh waiter.
        _ = try await store.transcribeTimed([0], model: .redux)
        await sleeper.waitUntilCount(6)
        let epochBeforePrewarm = store.releaseEpochForTesting
        store.prewarm(.redux)
        await sleeper.waitUntilCount(7)
        guard store.releaseEpochForTesting > epochBeforePrewarm,
            sleeper.waiters[6].interval == .seconds(60)
        else { fatalError("prewarm() on loaded model did not re-arm timer") }

        // 8. setIdleRelease(.never) cancels pending timer; handleDidWake() stays idle; handleMemoryPressure() releases.
        store.setIdleRelease(.never)
        store.handleDidWake()
        await Task.yield()
        guard store.isWorkerRunning, !store.hasPendingReleaseTimerForTesting else {
            fatalError(".never + handleDidWake() altered worker or armed timer")
        }
        await store.handleMemoryPressure()
        guard !store.isWorkerRunning, store.activeWorkerIdentityForTesting == nil else {
            fatalError("Direct handleMemoryPressure() did not release idle worker")
        }
        await store.stop()
    }

    private static func testDownload(root: URL) async throws {
        let models: [DictationModel] = [.redux, .qwenSmall]
        let base = URL(string: "https://dictation.test/")!
        let manager = FileManager.default
        let stale = root.appending(path: ".\(UUID())")
        try manager.createDirectory(at: stale, withIntermediateDirectories: true)
        try Data([0]).write(to: stale.appending(path: "weights.bin"))
        let preserved = [
            ".keep", ".\(UUID())", "installed-model", ".\(UUID())", ".download-lock", "other-channel"
        ]
        for name in preserved.prefix(2) { try Data([1]).write(to: root.appending(path: name)) }
        try manager.createDirectory(
            at: root.appending(path: "installed-model"), withIntermediateDirectories: false)
        try manager.createSymbolicLink(
            at: root.appending(path: preserved[3]),
            withDestinationURL: root.appending(path: "installed-model"))
        let events = Mutex<[(received: Int64, total: Int64)]>([])
        let destination = root.appending(path: DictationModel.redux.folderName)
        let started = AsyncStream<Void>.makeStream()
        DownloadFixture.state.withLock {
            $0.hold = true
        }
        let cancelled = Task.detached {
            try await DictationModelDownloader.download(
                .redux, destination: destination,
                baseURL: base, protocolClasses: [DownloadFixture.self]
            ) { received, total in
                guard received > 0 else { return }
                guard received == 1024,
                    total == Int64(DictationModel.redux.requiredFiles.count * DownloadFixture.content.count)
                else { fatalError("Live progress must report bytes before the first file finishes") }
                started.continuation.yield(())
            }
        }
        var iterator = started.stream.makeAsyncIterator()
        _ = await iterator.next()
        let active = try manager.contentsOfDirectory(atPath: root.path).sorted()
        do {
            try await DictationModelDownloader.download(
                .qwenSmall,
                destination: root.appending(path: DictationModel.qwenSmall.folderName),
                baseURL: base, protocolClasses: [DownloadFixture.self])
            fatalError("Concurrent download acquired the same root")
        } catch DictationWire.Failure.busy {}
        let competitor = Process()
        competitor.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        competitor.arguments = ["--competing-download", destination.path]
        let exit = try competitor.runObservingExit()
        await Task.detached { exit.wait() }.value
        guard competitor.terminationStatus == 0 else {
            fatalError("Cross-process download protection failed")
        }
        guard try manager.contentsOfDirectory(atPath: root.path).sorted() == active else {
            fatalError("Concurrent download changed active staging")
        }
        DownloadFixture.state.withLock { $0 = .init() }
        let other = root.appending(path: "other-channel/\(DictationModel.redux.folderName)")
        try await DictationModelDownloader.download(
            .redux, destination: other,
            baseURL: base, protocolClasses: [DownloadFixture.self])
        guard manager.fileExists(atPath: other.path) else {
            fatalError("An independent download root was blocked")
        }
        cancelled.cancel()
        do {
            try await cancelled.value
            fatalError("Cancelled download installed a model")
        } catch is CancellationError {
        } catch let error as URLError where error.code == .cancelled {}
        guard try manager.contentsOfDirectory(atPath: root.path).sorted() == preserved.sorted() else {
            fatalError("Cancellation or stale staging cleanup changed the wrong files")
        }
        DownloadFixture.state.withLock { $0 = .init() }
        for model in models {
            events.withLock { $0.removeAll() }
            try await DictationModelDownloader.download(
                model, destination: root.appending(path: model.folderName),
                baseURL: base, protocolClasses: [DownloadFixture.self]
            ) { received, total in
                events.withLock { $0.append((received, total)) }
            }
            let progress = events.withLock { $0 }
            let expected = Int64(model.requiredFiles.count * DownloadFixture.content.count)
            guard progress.first?.received == 0, progress.last?.received == expected,
                progress.allSatisfy({ $0.total == expected && $0.received <= expected }),
                zip(progress, progress.dropFirst()).allSatisfy({ $0.received <= $1.received }),
                progress.contains(where: { $0.received > 0 && $0.received < expected })
            else {
                fatalError("Combined download progress is incorrect")
            }
        }
        DownloadFixture.state.withLock { $0.corrupt = true }
        do {
            try await DictationModelDownloader.download(
                .redux, destination: root.appending(path: "corrupt"),
                baseURL: base, protocolClasses: [DownloadFixture.self])
            fatalError("Invalid checksum installed a model")
        } catch let error as URLError where error.code == .badServerResponse {}
        let expectedNames = (preserved + models.map(\.folderName)).sorted()
        guard try manager.contentsOfDirectory(atPath: root.path).sorted() == expectedNames else {
            fatalError("Atomic installation retained staging files")
        }
    }

    private static func fixture() throws {
        while let request = try DictationWire.read(DictationWire.Request.self, from: .standardInput) {
            try DictationWire.write(
                DictationWire.Response(id: request.id, status: .ready), to: .standardOutput)
            if CommandLine.arguments.contains("crash") { exit(1) }
            if request.prewarmOnly {
                try DictationWire.write(
                    DictationWire.Response(id: request.id, status: .result), to: .standardOutput)
                continue
            }
            _ = try DictationWire.readExactly(request.sampleCount * 4, from: .standardInput)
            if CommandLine.arguments.contains("wait") {
                _ = try DictationWire.readExactly(1, from: .standardInput)
                return
            }
            try DictationWire.write(
                DictationWire.Response(
                    id: request.id, status: .result,
                    text: request.model.rawValue,
                    timings: DictationStageTimings(vadMs: 12.5, asrMs: 34.0, diarizationMs: 5.0, totalMs: 51.5)),
                to: .standardOutput)
        }
    }
}

// URL loading owns each instance; shared fixture state is protected by its mutex.
private final class DownloadFixture: URLProtocol, @unchecked Sendable {
    struct State {
        var hold = false
        var corrupt = false
    }

    static let state = Mutex(State())
    static let content = Data(repeating: 65, count: 4096)

    override static func canInit(with request: URLRequest) -> Bool { request.url?.host == "dictation.test" }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if url.path.contains("/tree/") {
            let checksum = SHA256.hash(data: Self.content).map { String(format: "%02x", $0) }.joined()
            let files = [DictationModel.redux, .qwenSmall].reduce(into: Set<String>()) {
                $0.formUnion($1.requiredFiles)
            }.sorted().map { name in
                [
                    "path": name.hasSuffix(".mlmodelc") ? name + "/weights.bin" : name,
                    "type": "file", "size": Self.content.count, "lfs": ["oid": checksum]
                ] as [String: Any]
            }
            guard let data = try? JSONSerialization.data(withJSONObject: files) else {
                fatalError("Invalid download fixture manifest")
            }
            client?.urlProtocol(self, didLoad: data)
        } else {
            let state = Self.state.withLock { $0 }
            let data = state.corrupt ? Data(repeating: 66, count: Self.content.count) : Self.content
            client?.urlProtocol(self, didLoad: state.hold ? data.prefix(1024) : data)
            if state.hold { return }
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
