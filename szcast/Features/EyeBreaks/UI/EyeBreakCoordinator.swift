import AppKit
import Observation

@MainActor
@Observable
final class EyeBreakCoordinator {
    private let settings: AppSettings
    private let focus: FocusTimerCoordinator
    private let meetingInProgress: () -> Bool
    private let notify: (String) -> Void
    private let defaults: UserDefaults
    private let dayKey = "eyeBreaks.today"
    private let overlay = EyeBreakOverlayController()
    private(set) var schedule: EyeBreakSchedule
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var observers: [NotificationToken] = []
    @ObservationIgnored private var lastSaved: EyeBreakDay?
    @ObservationIgnored private var suspended = Set<Suspension>()
    @ObservationIgnored private var running = false

    private enum Suspension: Hashable { case session, screen, system }

    init(settings: AppSettings, focus: FocusTimerCoordinator, defaults: UserDefaults = .standard,
         meetingInProgress: @escaping () -> Bool, notify: @escaping (String) -> Void) {
        self.settings = settings
        self.focus = focus
        self.meetingInProgress = meetingInProgress
        self.notify = notify
        self.defaults = defaults
        let day = Calendar.current.startOfDay(for: Date())
        let saved = defaults.data(forKey: dayKey).flatMap { try? JSONDecoder().decode(EyeBreakDay.self, from: $0) }
        schedule = EyeBreakSchedule(plan: EyeBreakPlan(), today: saved ?? EyeBreakDay(day: day))
        schedule.rollDay(day)
        lastSaved = saved ?? schedule.today
    }

    func start() {
        guard !running else { return }
        running = true
        monitor(.session, NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification)
        monitor(.screen, NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification)
        monitor(.system, NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification)
        let center = NotificationCenter.default
        let token = center.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateDay() }
        }
        observers.append(NotificationToken(token, center: center))
        observePreferences()
    }

    func stop() {
        running = false
        observers.removeAll()
        suspend()
    }

    func takeBreak() {
        guard running, suspended.isEmpty, schedule.rest == nil else { return }
        updateDay()
        schedule.startRest(now: ProcessInfo.processInfo.systemUptime)
        present()
        reconcileTimer()
    }

    func togglePause() {
        guard settings.eyeBreaksEnabled else { return }
        schedule.togglePause()
        reconcileTimer()
    }

    private func observePreferences() {
        guard running else { return }
        let (enabled, plan) = withObservationTracking {
            (settings.eyeBreaksEnabled, EyeBreakPlan(
                interval: settings.eyeBreakInterval * 60, duration: settings.eyeBreakDuration,
                blinkInterval: settings.eyeBreakBlinkMinutes * 60,
                postureInterval: settings.eyeBreakPostureMinutes * 60, strict: settings.eyeBreakStrict))
        } onChange: { [weak self] in
            Task { @MainActor in self?.observePreferences() }
        }
        schedule.configure(plan)
        if !enabled {
            if schedule.paused { schedule.togglePause() }
            schedule.reset()
        }
        if schedule.rest == nil { overlay.hide() }
        updateDay()
        reconcileTimer()
    }

    private func monitor(_ reason: Suspension, _ off: Notification.Name, _ on: Notification.Name) {
        let center = NSWorkspace.shared.notificationCenter
        for event in [off, on] {
            let token = center.addObserver(forName: event, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if event == off {
                        self.suspended.insert(reason)
                        self.suspend()
                    } else {
                        self.suspended.remove(reason)
                        self.updateDay()
                        self.reconcileTimer()
                    }
                }
            }
            observers.append(NotificationToken(token, center: center))
        }
    }

    private func suspend() {
        ticker?.cancel()
        ticker = nil
        schedule.reset()
        overlay.hide()
        saveDay()
    }

    private func reconcileTimer() {
        guard running, suspended.isEmpty,
              schedule.rest != nil || (settings.eyeBreaksEnabled && !schedule.paused) else {
            ticker?.cancel()
            ticker = nil
            saveDay()
            return
        }
        guard ticker == nil else { return }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(1), tolerance: .milliseconds(80))
                } catch { return }
                guard let self else { return }
                await self.tick()
            }
        }
    }

    private func tick() async {
        var busy = false
        if settings.eyeBreakSmartPause && schedule.needsActivityCheck {
            busy = meetingInProgress() ? true : await EyeBreakActivity.shouldDefer()
        }
        guard !Task.isCancelled else { return }
        busy = settings.eyeBreakSmartPause && busy
        updateDay()
        let previous = schedule.rest
        let inputs: [CGEventType] = [.keyDown, .mouseMoved, .leftMouseDown, .rightMouseDown,
                                     .scrollWheel, .leftMouseDragged, .flagsChanged]
        let idle = inputs.map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }
            .min() ?? 0
        let reminder = schedule.tick(
            now: ProcessInfo.processInfo.systemUptime, idle: idle,
            focusBreak: focus.status == .running && focus.mode != .work, busy: busy)
        if previous != nil && schedule.rest == nil {
            overlay.hide()
            saveDay()
            reconcileTimer()
        } else if previous == nil && schedule.rest != nil {
            present()
        }
        switch reminder {
        case .blink: notify(String(localized: "Blink slowly a few times."))
        case .posture: notify(String(localized: "Relax your shoulders and sit up straight."))
        case .upcoming: notify(String(localized: "Eye break in a few seconds"))
        case nil: break
        }
        if schedule.today.activeSeconds - (lastSaved?.activeSeconds ?? 0) >= 60 { saveDay() }
    }

    private func present() {
        guard let rest = schedule.rest else { return }
        let snoozeAllowed = settings.eyeBreaksEnabled && !schedule.paused
        overlay.show(rest: rest, snoozeAllowed: snoozeAllowed) { [weak self] action in
            guard let self else { return }
            self.updateDay()
            self.schedule.dismiss(snooze: action == .snooze, emergency: action == .emergency)
            guard self.schedule.rest == nil else { return }
            self.overlay.hide()
            self.saveDay()
            self.reconcileTimer()
        }
    }

    private func updateDay() {
        schedule.rollDay(Calendar.current.startOfDay(for: Date()))
        if lastSaved?.day != schedule.today.day { saveDay() }
    }

    private func saveDay() {
        guard lastSaved != schedule.today, let data = try? JSONEncoder().encode(schedule.today) else { return }
        defaults.set(data, forKey: dayKey)
        lastSaved = schedule.today
    }
}
