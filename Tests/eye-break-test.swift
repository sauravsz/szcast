import Foundation

@main
struct EyeBreakTest {
    static func main() {
        let day = Date(timeIntervalSince1970: 0)
        var plan = EyeBreakPlan(interval: 60, duration: 20, blinkInterval: 5, postureInterval: 10)
        var schedule = EyeBreakSchedule(plan: plan, today: EyeBreakDay(day: day))
        var now = 0.0

        @discardableResult
        func step(_ seconds: Int, busy: Bool = false, idle: Double = 0,
                  focus: Bool = false) -> EyeBreakSchedule.Reminder? {
            var result: EyeBreakSchedule.Reminder?
            for _ in 0..<seconds {
                now += 1
                result = schedule.tick(now: now, idle: idle, focusBreak: focus, busy: busy)
            }
            return result
        }

        step(1)
        precondition(step(5) == .blink)
        precondition(step(5) == .posture)
        precondition(step(40) == .upcoming)
        step(10, busy: true)
        precondition(schedule.deferred && schedule.rest == nil)
        precondition(step(1) == .upcoming)
        step(10)
        precondition(schedule.rest?.deadline == now + 20)
        step(20)
        precondition(schedule.today.completed == 1 && schedule.today.activeSeconds == 71)
        precondition(schedule.remaining == 60 && schedule.rest == nil)

        schedule.startRest(now: now)
        schedule.dismiss(snooze: true)
        precondition(schedule.remaining == 300 && schedule.today.skipped == 0)
        step(2)
        schedule.togglePause()
        step(15)
        precondition(schedule.remaining == 298)
        schedule.togglePause()
        // Short reading/watching stillness (20s or 30s) must never wipe countdown or snooze.
        // First tick after unpausing re-anchors lastTick (0s elapsed), so 2 ticks subtract 1s.
        step(2, idle: 20)
        precondition(schedule.remaining == 297)
        step(2, idle: 30)
        precondition(schedule.remaining == 295)
        // Genuine 5-minute away break resets countdown.
        step(1, idle: EyeBreakSchedule.naturalBreakIdleThreshold)
        precondition(schedule.remaining == 60)
        step(15)
        step(1, focus: true)
        precondition(schedule.remaining == 60)
        step(60)
        step(1, busy: true)
        precondition(schedule.rest == nil && schedule.deferred)
        step(1, busy: true, idle: 30)
        precondition(schedule.deferred && schedule.rest == nil)
        precondition(step(1) == .upcoming)
        precondition(!schedule.deferred && schedule.remaining == 10)

        // >5s App Nap / coalescing gap must preserve countdown and reminder ages.
        var gapSchedule = EyeBreakSchedule(
            plan: EyeBreakPlan(interval: 60, duration: 20, blinkInterval: 5, postureInterval: 10),
            today: EyeBreakDay(day: day)
        )
        var t = 0.0
        _ = gapSchedule.tick(now: t, idle: 0, focusBreak: false, busy: false)
        t += 1
        _ = gapSchedule.tick(now: t, idle: 0, focusBreak: false, busy: false)
        t += 1
        _ = gapSchedule.tick(now: t, idle: 0, focusBreak: false, busy: false)
        t += 12 // >5s stall
        _ = gapSchedule.tick(now: t, idle: 0, focusBreak: false, busy: false)
        precondition(gapSchedule.remaining == 58)
        t += 1
        _ = gapSchedule.tick(now: t, idle: 0, focusBreak: false, busy: false)
        t += 1
        _ = gapSchedule.tick(now: t, idle: 0, focusBreak: false, busy: false)
        t += 1
        precondition(gapSchedule.tick(now: t, idle: 0, focusBreak: false, busy: false) == .blink)

        // Posture reminder while busy must fire once busy clears, without suppressing blink.
        var remSchedule = EyeBreakSchedule(
            plan: EyeBreakPlan(interval: 60, duration: 20, blinkInterval: 5, postureInterval: 10),
            today: EyeBreakDay(day: day)
        )
        var rt = 0.0
        for _ in 0..<11 {
            rt += 1
            _ = remSchedule.tick(now: rt, idle: 0, focusBreak: false, busy: true)
        }
        rt += 1
        precondition(remSchedule.tick(now: rt, idle: 0, focusBreak: false, busy: false) == .posture)
        rt += 1
        precondition(remSchedule.tick(now: rt, idle: 0, focusBreak: false, busy: false) == .blink)

        // resumeFromSuspension preserves remaining while clearing lastTick.
        var suspSchedule = EyeBreakSchedule(plan: EyeBreakPlan(interval: 60, duration: 20), today: EyeBreakDay(day: day))
        _ = suspSchedule.tick(now: 0, idle: 0, focusBreak: false, busy: false)
        _ = suspSchedule.tick(now: 1, idle: 0, focusBreak: false, busy: false)
        suspSchedule.resumeFromSuspension()
        _ = suspSchedule.tick(now: 30, idle: 0, focusBreak: false, busy: false)
        precondition(suspSchedule.remaining == 59)

        // Strict automatic break must not be dismissed by focusBreak or busy.
        plan.strict = true
        schedule.configure(plan)
        schedule.startRest(now: now, manual: false)
        precondition(!schedule.needsActivityCheck)
        _ = schedule.tick(now: now + 1, idle: 0, focusBreak: true, busy: true)
        precondition(schedule.rest != nil)
        schedule.dismiss()
        schedule.dismiss(snooze: true)
        precondition(schedule.rest != nil)
        schedule.dismiss(emergency: true)
        let skippedAfterEmergency = schedule.today.skipped
        precondition(schedule.rest == nil && skippedAfterEmergency == 1)

        // >5s gap past deadline completes the active break instead of dropping it.
        let completedBefore = schedule.today.completed
        schedule.startRest(now: now)
        now += 3_600
        step(1)
        precondition(schedule.rest == nil && schedule.today.completed == completedBefore + 1)

        // >5s gap mid-break before deadline keeps break active.
        schedule.startRest(now: now)
        now += 10
        step(1)
        precondition(schedule.rest != nil)
        schedule.dismiss(emergency: true)

        schedule.rollDay(day.addingTimeInterval(86_400))
        precondition(schedule.today.completed == 0 && schedule.today.activeSeconds == 0)
        precondition(schedule.today.skipped == 0)
        print("PASS  Eye break schedule")
    }
}
