import Foundation

struct EyeBreakPlan: Equatable, Sendable {
    var interval = 1_200
    var duration = 20
    var blinkInterval = 0
    var postureInterval = 0
    var strict = false
}

struct EyeBreakDay: Codable, Equatable, Sendable {
    var day: Date
    var activeSeconds = 0
    var completed = 0
    var skipped = 0
}

struct EyeBreakSchedule: Sendable {
    /// Only reset the break countdown after a genuine 5-minute break away from input.
    static let naturalBreakIdleThreshold: TimeInterval = 300

    enum Reminder: Sendable { case blink, posture, upcoming }

    struct Rest: Sendable {
        let deadline: TimeInterval
        let duration: Int
        let strict: Bool
        let manual: Bool
    }

    private(set) var today: EyeBreakDay
    private(set) var rest: Rest?
    private(set) var paused = false
    private(set) var deferred = false
    private(set) var remaining: Int
    private(set) var plan: EyeBreakPlan
    private var lastTick: TimeInterval?
    private var blinkAge = 0
    private var postureAge = 0
    private var warned = false

    init(plan: EyeBreakPlan, today: EyeBreakDay) {
        self.plan = plan
        self.today = today
        remaining = plan.interval
    }

    mutating func configure(_ next: EyeBreakPlan) {
        if rest == nil && plan.interval != next.interval { restart(after: next.interval) }
        if plan.blinkInterval != next.blinkInterval { blinkAge = 0 }
        if plan.postureInterval != next.postureInterval { postureAge = 0 }
        plan = next
    }

    mutating func startRest(now: TimeInterval, manual: Bool = true) {
        guard rest == nil else { return }
        rest = Rest(deadline: now + Double(plan.duration), duration: plan.duration,
                    strict: plan.strict, manual: manual)
        deferred = false
        lastTick = now
    }

    mutating func dismiss(snooze: Bool = false, emergency: Bool = false) {
        guard let rest, !rest.strict || emergency else { return }
        if !snooze { today.skipped += 1 }
        restart(after: snooze ? 300 : plan.interval)
    }

    mutating func togglePause() {
        guard rest == nil else { return }
        paused.toggle()
        lastTick = nil
        deferred = false
    }

    mutating func reset() {
        restart(after: plan.interval)
        lastTick = nil
    }

    mutating func resumeFromSuspension() {
        lastTick = nil
    }

    private mutating func restart(after seconds: Int) {
        rest = nil
        remaining = seconds
        blinkAge = 0
        postureAge = 0
        warned = false
        deferred = false
    }

    mutating func rollDay(_ day: Date) {
        if today.day != day { today = EyeBreakDay(day: day) }
    }

    var needsActivityCheck: Bool {
        if let rest { return !rest.manual && !rest.strict }
        guard !paused else { return false }
        return remaining <= 15
            || (plan.blinkInterval > 0 && blinkAge + 5 >= plan.blinkInterval)
            || (plan.postureInterval > 0 && postureAge + 5 >= plan.postureInterval)
    }

    mutating func tick(now: TimeInterval, idle: TimeInterval, focusBreak: Bool,
                       busy: Bool) -> Reminder? {
        let gap = now - (lastTick ?? now)
        if gap < 0 {
            lastTick = now
            return nil
        }
        if gap > 5 {
            if let rest, now >= rest.deadline {
                today.completed += 1
                restart(after: plan.interval)
            }
            lastTick = now
            return nil
        }
        let elapsed = Int(gap)
        lastTick = (lastTick ?? now) + Double(elapsed)
        if let rest {
            if now >= rest.deadline {
                today.completed += 1
                restart(after: plan.interval)
            } else if !rest.manual && !rest.strict && (focusBreak || busy) {
                self.rest = nil
                remaining = 0
                deferred = true
            }
            return nil
        }
        guard !paused else { return nil }
        if focusBreak || idle >= Self.naturalBreakIdleThreshold {
            restart(after: plan.interval)
            return nil
        }
        guard elapsed > 0 else { return nil }
        today.activeSeconds += elapsed
        remaining = max(0, remaining - elapsed)
        blinkAge += elapsed
        postureAge += elapsed
        if remaining == 0 {
            if busy {
                deferred = true
            } else if deferred {
                deferred = false
                remaining = 10
                warned = true
                return .upcoming
            } else {
                startRest(now: now, manual: false)
            }
        } else if remaining <= 10 {
            if !warned && !busy {
                warned = true
                return .upcoming
            }
        } else if plan.postureInterval > 0 && postureAge >= plan.postureInterval {
            if !busy {
                postureAge = 0
                return .posture
            }
        } else if plan.blinkInterval > 0 && blinkAge >= plan.blinkInterval {
            if !busy {
                blinkAge = 0
                return .blink
            }
        }
        return nil
    }
}
