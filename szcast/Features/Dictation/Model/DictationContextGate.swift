import Foundation

/// A recording owner publishes each eligibility transition before any further lookup or use.
struct DictationContextGate: Sendable, Equatable {
    typealias Request = DictationContextRanking.Request

    let request: Request
    var enabled: Bool
    var instant: Bool
    var raw: Bool
    var secure: Bool
    var sensitive: Bool
    var screenAllowed: Bool
    var usedOCR: Bool
    var ocrAllowed: Bool
    var deadline: ContinuousClock.Instant?

    func accepts(_ pending: Request, now: ContinuousClock.Instant) -> Bool {
        guard request == pending, enabled, !instant, !raw, !secure, !sensitive, screenAllowed,
              !usedOCR || ocrAllowed else { return false }
        return deadline.map { now < $0 } ?? true
    }
}
