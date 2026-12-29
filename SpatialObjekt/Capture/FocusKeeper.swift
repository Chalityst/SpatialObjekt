import Foundation

struct FocusKeeper {
    private static let shortestHold: TimeInterval = 3
    private static let settling: TimeInterval = 0.6

    private var focusedAt: TimeInterval?
    private var focusedDepth: Float?
    private var focusedDetail: Float?
    private var wrongSince: TimeInterval?
    private var isAsked = false

    mutating func ask() {
        isAsked = true
    }

    mutating func askAgain(at time: TimeInterval) {
        if let focusedAt, time - focusedAt > Self.shortestHold { isAsked = true }
    }

    func isTakingLong(at time: TimeInterval) -> Bool {
        focusedAt.map { time - $0 > 1.5 } ?? false
    }

    mutating func shouldFocus(depth: Float, detail: Float, isAdjusting: Bool, at time: TimeInterval) -> Bool {
        guard let focusedAt else { return start(at: time) }
        if isAsked { return start(at: time) }
        guard !isAdjusting, time - focusedAt > Self.settling else { return false }
        guard let focusedDepth, let focusedDetail else {
            self.focusedDepth = depth
            self.focusedDetail = detail
            return false
        }
        let isOtherDistance = abs(1 / max(depth, 0.1) - 1 / max(focusedDepth, 0.1)) > 0.5
        let isSoft = detail < focusedDetail * 0.3
        guard isOtherDistance || isSoft else {
            wrongSince = nil
            return false
        }
        let since = wrongSince ?? time
        wrongSince = since
        guard time - since > 0.7, time - focusedAt > Self.shortestHold else { return false }
        return start(at: time)
    }

    private mutating func start(at time: TimeInterval) -> Bool {
        self = FocusKeeper()
        focusedAt = time
        return true
    }
}
