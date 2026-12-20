import Foundation
import Testing
@testable import LatchFoldCore

private let minute: TimeInterval = 60
private let t0 = Fixture.now

private func at(_ seconds: TimeInterval) -> Date {
    t0.addingTimeInterval(seconds)
}

/// Spielt Ereignisse mit Zeitpunkt nacheinander durch und liefert den letzten Übergang.
private func play(
    _ machine: AutoLockMachine, _ steps: [(AutoLockEvent, TimeInterval)], from state: AutoLockState = AutoLockState()
) -> AutoLockTransition {
    var transition = AutoLockTransition(state: state, actions: [])
    for (event, offset) in steps {
        transition = machine.handle(event, in: transition.state, at: at(offset))
    }
    return transition
}

private let allEvents: [AutoLockEvent] = [
    .unlocked, .finderVisibilityChanged(isVisible: true), .finderVisibilityChanged(isVisible: false),
    .openFilesChecked(hasOpenFiles: true), .openFilesChecked(hasOpenFiles: false), .timerTick,
    .systemWillSleep, .screenLocked, .sessionEnding, .manualLock, .lockSucceeded, .lockFailed,
]

private let forcedLocks: [(AutoLockEvent, LockReason)] = [
    (.systemWillSleep, .systemSleep), (.screenLocked, .screenLock),
    (.sessionEnding, .sessionEnd), (.manualLock, .manual),
]

@Suite struct AutoLockMachineTests {
    /// Fünf Minuten Frist, Wiederholung nach 30 Sekunden.
    let machine = AutoLockMachine(idleTimeout: .seconds(300))
    let disabled = AutoLockMachine(idleTimeout: nil)

    // MARK: Aufbau

    @Test func configuration() {
        #expect(AutoLockMachine.defaultRetryInterval == .seconds(30))
        #expect(machine.idleTimeout == .seconds(300))
        #expect(machine.retryInterval == .seconds(30))
        #expect(disabled.idleTimeout == nil)
        #expect(AutoLockMachine(idleTimeout: nil, retryInterval: .seconds(5)).retryInterval == .seconds(5))
    }

    @Test func initialStateIsLockedAndIdle() {
        let state = AutoLockState()
        #expect(!state.isUnlocked)
        #expect(!state.isVisibleInFinder)
        #expect(!state.hasOpenFiles)
        #expect(state.idleSince == nil)
        #expect(state.pendingLock == nil)
        #expect(!state.isInUse)
    }

    @Test func inUseMeansVisibleOrOpenFiles() {
        var state = AutoLockState()
        state.isVisibleInFinder = true
        #expect(state.isInUse)
        state.isVisibleInFinder = false
        state.hasOpenFiles = true
        #expect(state.isInUse)
    }

    @Test func onlyIdleTimeoutIsCancellable() {
        #expect(LockReason.allCases.filter(\.isCancellable) == [.idleTimeout])
        #expect(LockReason.allCases.count == 5)
    }

    // MARK: Gesperrt und Entsperren

    @Test(arguments: allEvents.filter { $0 != .unlocked })
    func lockedFolderIgnoresEverythingButUnlock(event: AutoLockEvent) {
        let result = machine.handle(event, in: AutoLockState(), at: t0)
        #expect(result.state == AutoLockState())
        #expect(result.actions.isEmpty)
    }

    @Test func unlockStartsVisibleWithoutTimer() {
        let result = play(machine, [(.unlocked, 0)])
        #expect(result.state.isUnlocked)
        #expect(result.state.isVisibleInFinder)
        #expect(!result.state.hasOpenFiles)
        #expect(result.state.idleSince == nil)
        #expect(result.state.pendingLock == nil)
        #expect(result.actions.isEmpty)
    }

    @Test func unlockingAgainStartsFromScratch() {
        let result = play(machine, [
            (.unlocked, 0), (.finderVisibilityChanged(isVisible: false), 10), (.manualLock, 20), (.unlocked, 30),
        ])
        #expect(result.state == play(machine, [(.unlocked, 0)]).state)
        #expect(result.actions.isEmpty)
    }

    @Test func lockSucceededReturnsToLockedState() {
        let result = play(machine, [(.unlocked, 0), (.manualLock, 10), (.lockSucceeded, 11)])
        #expect(result.state == AutoLockState())
        #expect(result.actions.isEmpty)
    }

    // MARK: Sofortige Sperren

    @Test(arguments: forcedLocks)
    func forcedEventsLockImmediately(event: AutoLockEvent, reason: LockReason) {
        let result = play(machine, [(.unlocked, 0), (event, 5)])
        #expect(result.actions == [.lockNow(reason: reason)])
        #expect(result.state.pendingLock == reason)
        #expect(result.state.isUnlocked)
    }

    /// Diese Sperren hängen nicht an der Einstellung für die Frist.
    @Test(arguments: forcedLocks)
    func forcedEventsLockEvenWithIdleTimeoutDisabled(event: AutoLockEvent, reason: LockReason) {
        let result = play(disabled, [(.unlocked, 0), (event, 5)])
        #expect(result.actions == [.lockNow(reason: reason)])
    }

    @Test(arguments: forcedLocks)
    func forcedEventsLockWhileFolderIsInUse(event: AutoLockEvent, reason: LockReason) {
        let result = play(machine, [(.unlocked, 0), (.openFilesChecked(hasOpenFiles: true), 1), (event, 5)])
        #expect(result.actions == [.lockNow(reason: reason)])
    }

    @Test func laterForcedReasonReplacesPendingOne() {
        let result = play(machine, [(.unlocked, 0), (.screenLocked, 5), (.systemWillSleep, 6)])
        #expect(result.state.pendingLock == .systemSleep)
        #expect(result.actions == [.lockNow(reason: .systemSleep)])
    }

    // MARK: Frist für Nichtbenutzung

    @Test func leavingFinderStartsTheTimer() {
        let result = play(machine, [(.unlocked, 0), (.finderVisibilityChanged(isVisible: false), 10)])
        #expect(result.state.idleSince == at(10))
        #expect(result.actions == [.scheduleCheck(at: at(10 + 5 * minute))])
    }

    @Test func tickBeforeDeadlineReschedules() {
        let result = play(machine, [
            (.unlocked, 0), (.finderVisibilityChanged(isVisible: false), 10), (.timerTick, 10 + 5 * minute - 1),
        ])
        #expect(result.actions == [.scheduleCheck(at: at(10 + 5 * minute))])
        #expect(result.state.pendingLock == nil)
    }

    /// Genau nach X Minuten wird gesperrt, eine Sekunde vorher noch nicht.
    @Test func tickExactlyAtDeadlineLocks() {
        let result = play(machine, [
            (.unlocked, 0), (.finderVisibilityChanged(isVisible: false), 10), (.timerTick, 10 + 5 * minute),
        ])
        #expect(result.actions == [.lockNow(reason: .idleTimeout)])
        #expect(result.state.pendingLock == .idleTimeout)
    }

    @Test func tickAfterDeadlineLocks() {
        let result = play(machine, [
            (.unlocked, 0), (.finderVisibilityChanged(isVisible: false), 10), (.timerTick, 3600),
        ])
        #expect(result.actions == [.lockNow(reason: .idleTimeout)])
    }

    @Test func tickWhileVisibleDoesNothing() {
        let result = play(machine, [(.unlocked, 0), (.timerTick, 3600)])
        #expect(result.actions.isEmpty)
        #expect(result.state.pendingLock == nil)
    }

    @Test func closedFilesWhileAlreadyIdleKeepTheOriginalDeadline() {
        let result = play(machine, [
            (.unlocked, 0), (.finderVisibilityChanged(isVisible: false), 10),
            (.openFilesChecked(hasOpenFiles: false), 200),
        ])
        #expect(result.state.idleSince == at(10))
        #expect(result.actions == [.scheduleCheck(at: at(10 + 5 * minute))])
    }

    /// Liegt der Ablauf schon in der Vergangenheit, wird die Prüfung sofort bestellt.
    @Test func overdueDeadlineIsScheduledForNow() {
        let result = play(machine, [
            (.unlocked, 0), (.finderVisibilityChanged(isVisible: false), 10),
            (.openFilesChecked(hasOpenFiles: false), 900),
        ])
        #expect(result.actions == [.scheduleCheck(at: at(900))])
    }

    // MARK: Zurücksetzen

    @Test func becomingVisibleAgainResetsTheTimer() {
        let visible = play(machine, [
            (.unlocked, 0), (.finderVisibilityChanged(isVisible: false), 10),
            (.finderVisibilityChanged(isVisible: true), 250),
        ])
        #expect(visible.state.idleSince == nil)
        #expect(visible.actions.isEmpty)

        let tick = machine.handle(.timerTick, in: visible.state, at: at(10 + 5 * minute))
        #expect(tick.actions.isEmpty)

        let hidden = machine.handle(.finderVisibilityChanged(isVisible: false), in: visible.state, at: at(400))
        #expect(hidden.state.idleSince == at(400))
        #expect(hidden.actions == [.scheduleCheck(at: at(400 + 5 * minute))])
    }

    @Test func openFilesResetTheTimerAndKeepPolling() {
        let busy = play(machine, [
            (.unlocked, 0), (.finderVisibilityChanged(isVisible: false), 10),
            (.openFilesChecked(hasOpenFiles: true), 10 + 5 * minute),
        ])
        #expect(busy.state.idleSince == nil)
        #expect(busy.state.hasOpenFiles)
        #expect(busy.actions == [.scheduleCheck(at: at(10 + 5 * minute + 30))])

        let tick = machine.handle(.timerTick, in: busy.state, at: at(10 + 5 * minute))
        #expect(tick.actions.isEmpty)
        #expect(tick.state.pendingLock == nil)

        let free = machine.handle(.openFilesChecked(hasOpenFiles: false), in: busy.state, at: at(1000))
        #expect(free.state.idleSince == at(1000))
        #expect(free.actions == [.scheduleCheck(at: at(1000 + 5 * minute))])
    }

    @Test func openFilesWhileVisibleNeedNoPolling() {
        let result = play(machine, [(.unlocked, 0), (.openFilesChecked(hasOpenFiles: true), 10)])
        #expect(result.state.hasOpenFiles)
        #expect(result.actions.isEmpty)
    }

    @Test func hidingWithKnownOpenFilesPollsInsteadOfStartingTheTimer() {
        let result = play(machine, [
            (.unlocked, 0), (.openFilesChecked(hasOpenFiles: true), 10),
            (.finderVisibilityChanged(isVisible: false), 20),
        ])
        #expect(result.state.idleSince == nil)
        #expect(result.actions == [.scheduleCheck(at: at(50))])
    }

    @Test func pollingUsesTheConfiguredRetryInterval() {
        let quick = AutoLockMachine(idleTimeout: .seconds(300), retryInterval: .seconds(5))
        let result = play(quick, [
            (.unlocked, 0), (.finderVisibilityChanged(isVisible: false), 10),
            (.openFilesChecked(hasOpenFiles: true), 20),
        ])
        #expect(result.actions == [.scheduleCheck(at: at(25))])
    }

    // MARK: Frist abgeschaltet

    @Test func disabledTimeoutNeverSchedulesOrLocks() {
        let hidden = play(disabled, [(.unlocked, 0), (.finderVisibilityChanged(isVisible: false), 10)])
        #expect(hidden.state.idleSince == at(10))
        #expect(hidden.actions.isEmpty)

        let tick = disabled.handle(.timerTick, in: hidden.state, at: at(100_000))
        #expect(tick.actions.isEmpty)
        #expect(tick.state.pendingLock == nil)
    }

    /// Wird die Frist nachträglich eingeschaltet, zählt die bereits vergangene Zeit.
    @Test func enablingTheTimeoutLaterUsesTheRecordedIdleStart() {
        let hidden = play(disabled, [(.unlocked, 0), (.finderVisibilityChanged(isVisible: false), 10)])
        let early = machine.handle(.timerTick, in: hidden.state, at: at(100))
        #expect(early.actions == [.scheduleCheck(at: at(10 + 5 * minute))])
        let late = machine.handle(.timerTick, in: hidden.state, at: at(10 + 5 * minute))
        #expect(late.actions == [.lockNow(reason: .idleTimeout)])
    }

    @Test(arguments: [(60, 60.0), (300, 300.0), (43200, 43200.0)])
    func deadlineFollowsTheConfiguredTimeout(seconds: Int, expected: TimeInterval) {
        let custom = AutoLockMachine(idleTimeout: .seconds(seconds))
        let hidden = play(custom, [(.unlocked, 0), (.finderVisibilityChanged(isVisible: false), 0)])
        #expect(hidden.actions == [.scheduleCheck(at: at(expected))])
        #expect(custom.handle(.timerTick, in: hidden.state, at: at(expected - 1)).state.pendingLock == nil)
        #expect(custom.handle(.timerTick, in: hidden.state, at: at(expected)).state.pendingLock == .idleTimeout)
    }

    // MARK: Gescheitertes Sperren

    @Test func failedLockIsRetriedLaterInsteadOfForced() {
        let failed = play(machine, [(.unlocked, 0), (.manualLock, 10), (.lockFailed, 11)])
        #expect(failed.actions == [.scheduleCheck(at: at(41))])
        #expect(failed.state.pendingLock == .manual)
        #expect(failed.state.isUnlocked)

        let retry = machine.handle(.timerTick, in: failed.state, at: at(41))
        #expect(retry.actions == [.lockNow(reason: .manual)])
        #expect(retry.state.pendingLock == .manual)
    }

    @Test func failedLockUsesTheConfiguredRetryInterval() {
        let quick = AutoLockMachine(idleTimeout: nil, retryInterval: .seconds(5))
        let failed = play(quick, [(.unlocked, 0), (.systemWillSleep, 10), (.lockFailed, 11)])
        #expect(failed.actions == [.scheduleCheck(at: at(16))])
    }

    @Test func lockFailedWithoutPendingLockDoesNothing() {
        let result = play(machine, [(.unlocked, 0), (.lockFailed, 5)])
        #expect(result.actions.isEmpty)
        #expect(result.state == play(machine, [(.unlocked, 0)]).state)
    }

    @Test func failedIdleLockIsRetriedWhileStillUnused() {
        let result = play(machine, [
            (.unlocked, 0), (.finderVisibilityChanged(isVisible: false), 0), (.timerTick, 300),
            (.lockFailed, 301), (.openFilesChecked(hasOpenFiles: false), 331), (.timerTick, 331),
        ])
        #expect(result.actions == [.lockNow(reason: .idleTimeout)])
    }

    /// Stellt sich nach dem gescheiterten Sperren heraus, dass Dateien offen sind, gilt der
    /// Ordner als benutzt: die Sperre verfällt und die Frist beginnt später neu.
    @Test func failedIdleLockIsDroppedWhenFilesAreOpen() {
        let busy = play(machine, [
            (.unlocked, 0), (.finderVisibilityChanged(isVisible: false), 0), (.timerTick, 300),
            (.lockFailed, 301), (.openFilesChecked(hasOpenFiles: true), 331),
        ])
        #expect(busy.state.pendingLock == nil)
        #expect(busy.state.idleSince == nil)
        #expect(busy.actions == [.scheduleCheck(at: at(361))])

        let tick = machine.handle(.timerTick, in: busy.state, at: at(331))
        #expect(tick.actions.isEmpty)

        let free = machine.handle(.openFilesChecked(hasOpenFiles: false), in: busy.state, at: at(361))
        #expect(free.actions == [.scheduleCheck(at: at(361 + 5 * minute))])
    }

    @Test func pendingIdleLockIsDroppedWhenFolderBecomesVisible() {
        let result = play(machine, [
            (.unlocked, 0), (.finderVisibilityChanged(isVisible: false), 0), (.timerTick, 300),
            (.lockFailed, 301), (.finderVisibilityChanged(isVisible: true), 310), (.timerTick, 331),
        ])
        #expect(result.state.pendingLock == nil)
        #expect(result.actions.isEmpty)
    }

    /// Ruhezustand und Co. bleiben bestehen, auch wenn der Ordner wieder benutzt wird.
    @Test(arguments: [
        AutoLockEvent.finderVisibilityChanged(isVisible: true),
        .finderVisibilityChanged(isVisible: false),
        .openFilesChecked(hasOpenFiles: true),
        .openFilesChecked(hasOpenFiles: false),
    ])
    func pendingForcedLockSurvivesUsageChanges(event: AutoLockEvent) {
        let changed = play(machine, [(.unlocked, 0), (.systemWillSleep, 10), (.lockFailed, 11), (event, 20)])
        #expect(changed.state.pendingLock == .systemSleep)
        #expect(changed.actions.isEmpty)

        let retry = machine.handle(.timerTick, in: changed.state, at: at(41))
        #expect(retry.actions == [.lockNow(reason: .systemSleep)])
    }

    @Test func forcedLockReplacesPendingIdleLock() {
        let result = play(machine, [
            (.unlocked, 0), (.finderVisibilityChanged(isVisible: false), 0), (.timerTick, 300),
            (.lockFailed, 301), (.screenLocked, 305),
        ])
        #expect(result.state.pendingLock == .screenLock)
        #expect(result.actions == [.lockNow(reason: .screenLock)])
    }

    // MARK: Ganzer Ablauf

    @Test func fullSessionFromUnlockToIdleLock() {
        var state = AutoLockState()
        func step(_ event: AutoLockEvent, _ offset: TimeInterval) -> [AutoLockAction] {
            let transition = machine.handle(event, in: state, at: at(offset))
            state = transition.state
            return transition.actions
        }

        #expect(step(.unlocked, 0).isEmpty)
        #expect(step(.openFilesChecked(hasOpenFiles: true), 30).isEmpty)
        #expect(step(.finderVisibilityChanged(isVisible: false), 60) == [.scheduleCheck(at: at(90))])
        #expect(step(.openFilesChecked(hasOpenFiles: true), 90) == [.scheduleCheck(at: at(120))])
        #expect(step(.timerTick, 90).isEmpty)
        #expect(step(.openFilesChecked(hasOpenFiles: false), 120) == [.scheduleCheck(at: at(420))])
        #expect(step(.timerTick, 120) == [.scheduleCheck(at: at(420))])
        #expect(step(.finderVisibilityChanged(isVisible: true), 200).isEmpty)
        #expect(step(.finderVisibilityChanged(isVisible: false), 260) == [.scheduleCheck(at: at(560))])
        #expect(step(.openFilesChecked(hasOpenFiles: false), 560) == [.scheduleCheck(at: at(560))])
        #expect(step(.timerTick, 560) == [.lockNow(reason: .idleTimeout)])
        #expect(step(.lockSucceeded, 561).isEmpty)
        #expect(state == AutoLockState())
    }
}
