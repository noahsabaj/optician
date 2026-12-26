import Foundation
import os

enum DisplayTrialOutcome: Equatable, Sendable { case kept, wentBack, failed }

/// A display change shown for a few seconds and taken back unless the user keeps it, as System Settings does.
struct DisplayTrial: Sendable {
    static let seconds = 15

    var seconds = TimeInterval(DisplayTrial.seconds)
    /// How much longer than the question the way back waits, for when nothing can answer it.
    var grace: TimeInterval = 5
    let apply: @Sendable () async -> Bool
    let keep: @Sendable () async -> Bool
    let goBack: @Sendable () -> Void

    /// `ask` returns true for Keep. The way back does not depend on it: a frozen app must not hold a black
    /// picture on the only screen, so a timer on another queue goes back when no answer comes.
    func run(ask: @escaping @MainActor @Sendable () async -> Bool) async -> DisplayTrialOutcome {
        guard await apply() else {
            goBack()
            return .failed
        }
        // Keep and go back can race at the deadline; only the first one acts.
        let decided = OSAllocatedUnfairLock(initialState: false)
        let decide: @Sendable () -> Bool = {
            decided.withLock { done in
                defer { done = true }
                return !done
            }
        }
        let goBack = goBack
        DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + seconds + grace) {
            if decide() { goBack() }
        }
        let keeps = await ask()
        guard decide() else { return .wentBack }
        if keeps, await keep() { return .kept }
        goBack()
        return keeps ? .failed : .wentBack
    }
}
