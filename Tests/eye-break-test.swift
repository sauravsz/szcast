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
        step(2, idle: 20)
        precondition(schedule.remaining == 60)
        step(15)
        step(1, focus: true)
        precondition(schedule.remaining == 60)
        step(60)
        step(1, busy: true)
        precondition(schedule.rest == nil && schedule.deferred)
        step(1, idle: 30)
        precondition(!schedule.deferred && schedule.remaining == 60)

        plan.strict = true
        schedule.configure(plan)
        schedule.startRest(now: now)
        schedule.dismiss()
        schedule.dismiss(snooze: true)
        precondition(schedule.rest != nil)
        schedule.dismiss(emergency: true)
        precondition(schedule.rest == nil && schedule.today.skipped == 1)
        schedule.startRest(now: now)
        now += 3_600
        step(1)
        precondition(schedule.rest == nil && schedule.today.completed == 1)
        schedule.rollDay(day.addingTimeInterval(86_400))
        precondition(schedule.today.completed == 0 && schedule.today.activeSeconds == 0)
        precondition(schedule.today.skipped == 0)
        print("PASS  Eye break schedule")
    }
}
