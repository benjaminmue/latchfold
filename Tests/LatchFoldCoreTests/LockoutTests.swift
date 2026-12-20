import Foundation
import Testing
@testable import LatchFoldCore

private let hour: TimeInterval = 3600

/// Spielt eine Folge von Ereignissen zum selben Zeitpunkt durch.
private func run(
    _ policy: LockoutPolicy, _ events: [LockoutEvent], from state: LockoutState = LockoutState(),
    at now: Date = Fixture.now
) -> LockoutTransition {
    var transition = policy.transition(from: state, on: .timeCheck, at: now)
    for event in events {
        transition = policy.transition(from: transition.state, on: event, at: now)
    }
    return transition
}

private func failures(_ count: Int) -> [LockoutEvent] {
    Array(repeating: .failedAttempt, count: count)
}

@Suite struct LockoutPolicyTests {
    @Test func standardPreset() {
        #expect(LockoutPolicy.standard.stages == [LockoutStage(attempts: 5, lockout: .seconds(3600))])
        #expect(LockoutPolicy.standard.destroyAfterTotalFailures == nil)
        #expect(LockoutPolicy.standard.preset == .standard)
    }

    @Test func escalatingPreset() {
        #expect(LockoutPolicy.escalating.stages == [
            LockoutStage(attempts: 5, lockout: .seconds(3600)),
            LockoutStage(attempts: 5, lockout: .seconds(7200)),
            LockoutStage(attempts: 3, lockout: .seconds(86400)),
        ])
        #expect(LockoutPolicy.escalating.destroyAfterTotalFailures == nil)
        #expect(LockoutPolicy.escalating.preset == .escalating)
        // Der Ausgangspunkt für eigene Regeln ist keine der beiden Vorgaben.
        #expect(LockoutPolicy.customDefault.preset == .custom)
        #expect(LockoutPolicy.customDefault.stages.map(\.lockout) == [.seconds(900), .seconds(3600), .seconds(86400)])
        #expect(LockoutPolicy.customDefault.stages.allSatisfy { $0.attempts == 3 })
    }

    @Test func customPolicyKeepsItsValues() throws {
        let stages = [LockoutStage(attempts: 3, lockout: .seconds(60)), LockoutStage(attempts: 1, lockout: .seconds(1))]
        let policy = try LockoutPolicy(stages: stages, destroyAfterTotalFailures: 10)
        #expect(policy.stages == stages)
        #expect(policy.destroyAfterTotalFailures == 10)
        #expect(policy.preset == .custom)
        #expect(LockoutPolicy.Preset.allCases == [.standard, .escalating, .custom])
    }

    @Test func destroyIsOffByDefault() throws {
        let policy = try LockoutPolicy(stages: [LockoutStage(attempts: 1, lockout: .seconds(1))])
        #expect(policy.destroyAfterTotalFailures == nil)
    }

    @Test func rejectsEmptyStages() {
        #expect(throws: LockoutPolicyError.noStages) { try LockoutPolicy(stages: []) }
    }

    @Test(arguments: [0, -1])
    func rejectsStageWithoutAttempts(attempts: Int) {
        #expect(throws: LockoutPolicyError.invalidAttempts(stage: 1)) {
            try LockoutPolicy(stages: [
                LockoutStage(attempts: 1, lockout: .seconds(1)),
                LockoutStage(attempts: attempts, lockout: .seconds(1)),
            ])
        }
    }

    @Test(arguments: [Duration.zero, .seconds(-5), .milliseconds(999)])
    func rejectsLockoutBelowOneSecond(lockout: Duration) {
        #expect(throws: LockoutPolicyError.invalidLockout(stage: 0)) {
            try LockoutPolicy(stages: [LockoutStage(attempts: 1, lockout: lockout)])
        }
    }

    @Test func destroyThresholdBoundary() throws {
        let stages = [LockoutStage(attempts: 1, lockout: .seconds(1))]
        #expect(throws: LockoutPolicyError.invalidDestroyThreshold) {
            try LockoutPolicy(stages: stages, destroyAfterTotalFailures: 0)
        }
        #expect(throws: LockoutPolicyError.invalidDestroyThreshold) {
            try LockoutPolicy(stages: stages, destroyAfterTotalFailures: -3)
        }
        #expect(try LockoutPolicy(stages: stages, destroyAfterTotalFailures: 1).destroyAfterTotalFailures == 1)
    }

    @Test func withDestroyThresholdKeepsStagesAndPreset() throws {
        let armed = try LockoutPolicy.escalating.withDestroyThreshold(20)
        #expect(armed.stages == LockoutPolicy.escalating.stages)
        #expect(armed.destroyAfterTotalFailures == 20)
        #expect(armed.preset == .escalating)
        #expect(try armed.withDestroyThreshold(nil) == LockoutPolicy.escalating)
        #expect(armed.withoutDestroyThreshold == LockoutPolicy.escalating)
        #expect(LockoutPolicy.standard.withoutDestroyThreshold == LockoutPolicy.standard)
        #expect(throws: LockoutPolicyError.invalidDestroyThreshold) {
            try LockoutPolicy.standard.withDestroyThreshold(0)
        }
    }

    @Test func codableRoundTrip() throws {
        let policy = try LockoutPolicy.escalating.withDestroyThreshold(30)
        let encoded = try JSONEncoder().encode(policy)
        #expect(try JSONDecoder().decode(LockoutPolicy.self, from: encoded) == policy)
        #expect(try JSONDecoder().decode(LockoutPolicy.self, from: JSONEncoder().encode(LockoutPolicy.standard))
            == LockoutPolicy.standard)
    }

    @Test func stagesAreStoredAsWholeSeconds() throws {
        let stage = LockoutStage(attempts: 5, lockout: .seconds(7200))
        let text = String(decoding: try JSONEncoder().encode(stage), as: UTF8.self)
        #expect(text.contains("\"lockoutSeconds\":7200"))
        #expect(text.contains("\"attempts\":5"))
        #expect(try JSONDecoder().decode(LockoutStage.self, from: Data(text.utf8)) == stage)
    }

    @Test(arguments: [
        "{\"stages\":[]}",
        "{\"stages\":[{\"attempts\":0,\"lockoutSeconds\":60}]}",
        "{\"stages\":[{\"attempts\":5,\"lockoutSeconds\":0}]}",
        "{\"stages\":[{\"attempts\":5,\"lockoutSeconds\":60}],\"destroyAfterTotalFailures\":0}",
        "{\"stages\":[{\"attempts\":5}]}",
        "{}",
    ])
    func decodingRejectsInvalidPolicies(json: String) {
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(LockoutPolicy.self, from: Data(json.utf8))
        }
    }

    @Test func stageLookupClampsTheIndex() {
        let policy = LockoutPolicy.escalating
        #expect(policy.stage(at: -1) == policy.stages[0])
        #expect(policy.stage(at: 0) == policy.stages[0])
        #expect(policy.stage(at: 2) == policy.stages[2])
        #expect(policy.stage(at: 3) == policy.stages[2])
        #expect(policy.stage(at: .max) == policy.stages[2])
    }
}

@Suite struct LockoutEngineTests {
    @Test func freshStateAllowsAllAttempts() {
        let result = run(.standard, [])
        #expect(result.decision == .allowed(remainingAttempts: 5))
        #expect(result.state == LockoutState())
        #expect(LockoutState() == LockoutState(stageIndex: 0, failuresInStage: 0, totalFailures: 0, lockedUntil: nil))
    }

    @Test(arguments: [(1, 4), (2, 3), (3, 2), (4, 1)])
    func failuresCountDown(count: Int, remaining: Int) {
        let result = run(.standard, failures(count))
        #expect(result.decision == .allowed(remainingAttempts: remaining))
        #expect(result.state == LockoutState(failuresInStage: count, totalFailures: count))
    }

    /// Genau der fünfte Fehlversuch sperrt, nicht der sechste.
    @Test func lastAttemptOfStageLocksForOneHour() {
        let until = Fixture.now.addingTimeInterval(hour)
        let result = run(.standard, failures(5))
        #expect(result.decision == .locked(until: until))
        #expect(result.state == LockoutState(stageIndex: 0, failuresInStage: 0, totalFailures: 5, lockedUntil: until))
    }

    @Test(arguments: [LockoutEvent.failedAttempt, .successfulAttempt, .timeCheck])
    func nothingCountsWhileLocked(event: LockoutEvent) {
        let locked = run(.standard, failures(5))
        let later = Fixture.now.addingTimeInterval(hour - 1)
        let result = LockoutPolicy.standard.transition(from: locked.state, on: event, at: later)
        #expect(result.decision == locked.decision)
        #expect(result.state == locked.state)
    }

    /// Die Sperre endet genau zum Zeitpunkt `lockedUntil`.
    @Test func lockEndsExactlyAtDeadline() {
        let locked = run(.standard, failures(5))
        let result = LockoutPolicy.standard.transition(
            from: locked.state, on: .timeCheck, at: Fixture.now.addingTimeInterval(hour)
        )
        #expect(result.decision == .allowed(remainingAttempts: 5))
        #expect(result.state == LockoutState(totalFailures: 5))
    }

    @Test func standardPolicyRepeatsItsOnlyStage() {
        var state = LockoutState()
        for round in 1 ... 3 {
            let now = Fixture.now.addingTimeInterval(Double(round) * 2 * hour)
            let result = run(.standard, failures(5), from: state, at: now)
            #expect(result.decision == .locked(until: now.addingTimeInterval(hour)))
            #expect(result.state.stageIndex == 0)
            #expect(result.state.totalFailures == round * 5)
            state = result.state
        }
    }

    @Test func escalatingPolicyWalksThroughStagesAndRepeatsTheLast() {
        let policy = LockoutPolicy.escalating
        let day: TimeInterval = 86400
        // Versuche bis zur Sperre, Sperrdauer, Stufe danach.
        let expected: [(Int, TimeInterval, Int)] = [(5, hour, 1), (5, 2 * hour, 2), (3, day, 2), (3, day, 2)]
        var state = LockoutState()
        var now = Fixture.now
        var total = 0

        for (attempts, lockout, nextStage) in expected {
            let beforeLast = run(policy, failures(attempts - 1), from: state, at: now)
            #expect(beforeLast.decision == .allowed(remainingAttempts: 1))

            let result = policy.transition(from: beforeLast.state, on: .failedAttempt, at: now)
            total += attempts
            #expect(result.decision == .locked(until: now.addingTimeInterval(lockout)))
            #expect(result.state.stageIndex == nextStage)
            #expect(result.state.failuresInStage == 0)
            #expect(result.state.totalFailures == total)

            state = result.state
            now = now.addingTimeInterval(lockout)
        }
    }

    @Test func remainingAttemptsFollowTheCurrentStage() {
        let afterFirstLock = run(.escalating, failures(5))
        let afterSecondLock = run(
            .escalating, failures(5), from: afterFirstLock.state, at: Fixture.now.addingTimeInterval(hour)
        )
        let open = LockoutPolicy.escalating.transition(
            from: afterSecondLock.state, on: .timeCheck, at: Fixture.now.addingTimeInterval(4 * hour)
        )
        #expect(open.decision == .allowed(remainingAttempts: 3))
    }

    /// Ein Erfolg setzt Stufenzähler, Stufe und Gesamtzähler zurück.
    @Test func successResetsEverything() {
        let midStage = run(.standard, failures(3) + [.successfulAttempt])
        #expect(midStage.state == LockoutState())
        #expect(midStage.decision == .allowed(remainingAttempts: 5))

        let locked = run(.escalating, failures(5))
        let afterLock = run(
            .escalating, [.failedAttempt, .successfulAttempt], from: locked.state,
            at: Fixture.now.addingTimeInterval(hour)
        )
        #expect(afterLock.state == LockoutState())
        #expect(afterLock.decision == .allowed(remainingAttempts: 5))
    }

    /// Ohne Erfolg bleibt die Eskalation stehen, egal wie viel Zeit vergeht.
    @Test func timeAloneDoesNotResetCounters() {
        let partial = run(.escalating, failures(5))
        let muchLater = Fixture.now.addingTimeInterval(365 * 24 * hour)
        let result = LockoutPolicy.escalating.transition(from: partial.state, on: .timeCheck, at: muchLater)
        #expect(result.state == LockoutState(stageIndex: 1, failuresInStage: 0, totalFailures: 5))
        #expect(result.decision == .allowed(remainingAttempts: 5))
    }

    @Test func destroyTriggersExactlyAtThreshold() throws {
        let policy = try LockoutPolicy.standard.withDestroyThreshold(3)
        #expect(run(policy, failures(2)).decision == .allowed(remainingAttempts: 3))
        let result = run(policy, failures(3))
        #expect(result.decision == .destroy)
        #expect(result.state.totalFailures == 3)
    }

    @Test func destroyWinsOverLockoutOnTheSameAttempt() throws {
        let policy = try LockoutPolicy.standard.withDestroyThreshold(5)
        let result = run(policy, failures(5))
        #expect(result.decision == .destroy)
        #expect(result.state.lockedUntil == nil)
    }

    @Test func destroyThresholdSpansLockouts() throws {
        let policy = try LockoutPolicy.standard.withDestroyThreshold(7)
        let locked = run(policy, failures(5))
        #expect(locked.decision == .locked(until: Fixture.now.addingTimeInterval(hour)))
        let later = Fixture.now.addingTimeInterval(hour)
        #expect(run(policy, failures(1), from: locked.state, at: later).decision == .allowed(remainingAttempts: 4))
        #expect(run(policy, failures(2), from: locked.state, at: later).decision == .destroy)
    }

    @Test(arguments: [LockoutEvent.failedAttempt, .successfulAttempt, .timeCheck])
    func destroyIsFinal(event: LockoutEvent) throws {
        let policy = try LockoutPolicy.standard.withDestroyThreshold(3)
        let destroyed = run(policy, failures(3))
        let muchLater = Fixture.now.addingTimeInterval(1000 * hour)
        let result = policy.transition(from: destroyed.state, on: event, at: muchLater)
        #expect(result.decision == .destroy)
        #expect(result.state == destroyed.state)
    }

    @Test func successBeforeThresholdResetsTheTotal() throws {
        let policy = try LockoutPolicy.standard.withDestroyThreshold(3)
        let result = run(policy, failures(2) + [.successfulAttempt] + failures(2))
        #expect(result.decision == .allowed(remainingAttempts: 3))
        #expect(result.state.totalFailures == 2)
    }

    @Test func withoutThresholdNothingIsEverDestroyed() {
        var state = LockoutState()
        var now = Fixture.now
        for _ in 0 ..< 40 {
            let result = run(.standard, failures(5), from: state, at: now)
            #expect(result.decision != .destroy)
            state = result.state
            now = now.addingTimeInterval(hour)
        }
        #expect(state.totalFailures == 200)
    }

    /// Stand aus einer längeren Regel, nachdem der Benutzer auf eine kürzere gewechselt hat.
    @Test func stateFromLongerPolicyIsClamped() throws {
        let short = try LockoutPolicy(stages: [LockoutStage(attempts: 2, lockout: .seconds(60))])
        let stale = LockoutState(stageIndex: 7, failuresInStage: 4, totalFailures: 14)

        let check = short.transition(from: stale, on: .timeCheck, at: Fixture.now)
        #expect(check.decision == .allowed(remainingAttempts: 1))

        let failed = short.transition(from: stale, on: .failedAttempt, at: Fixture.now)
        #expect(failed.decision == .locked(until: Fixture.now.addingTimeInterval(60)))
        #expect(failed.state.stageIndex == 0)

        let negative = short.transition(from: LockoutState(stageIndex: -4), on: .failedAttempt, at: Fixture.now)
        #expect(negative.decision == .allowed(remainingAttempts: 1))
    }

    @Test func stateCodableRoundTrip() throws {
        let state = run(.escalating, failures(5)).state
        let decoded = try JSONDecoder().decode(LockoutState.self, from: JSONEncoder().encode(state))
        #expect(decoded == state)
        #expect(try JSONDecoder().decode(LockoutState.self, from: JSONEncoder().encode(LockoutState()))
            == LockoutState())
    }
}
