import Foundation
import GuardCore
import Testing

struct SyncStateMachineTests {
    @Test func duplicateAndEarlierRepliesCannotAdvanceCurrentRequest() {
        var machine = SyncStateMachine()
        let old = UUID()
        let current = UUID()
        let accepted = machine.begin(old)
        let duplicate = machine.begin(current)
        #expect(accepted && !duplicate)
        #expect(machine.requestID == old)

        machine.transition(.timeout, for: old)
        machine.transition(.parsing, for: old)
        #expect(machine.state == .timeout)

        let retried = machine.begin(current)
        #expect(retried)
        machine.transition(.failed, for: old)
        machine.transition(.success, for: current)
        #expect(machine.state == .loading)

        machine.transition(.parsing, for: current)
        machine.transition(.saving, for: current)
        machine.transition(.success, for: current)
        machine.transition(.cancelled, for: current)
        #expect(machine.state == .success)
    }

    @Test(arguments: [AttendanceSyncStage.authenticationRequired, .networkUnavailable, .timeout,
                      .unsupportedDOM, .cancelled, .failed, .invalidCredentials, .redirectBlocked,
                      .javaScriptFailure, .webProcessTerminated, .unsupportedSSO, .authenticationTimeout])
    func failureIsTerminalAndAllowsExplicitRetry(_ outcome: AttendanceSyncStage) {
        var machine = SyncStateMachine()
        let id = UUID()
        let accepted = machine.begin(id, authenticating: true)
        #expect(accepted && machine.state == .authenticating)
        machine.transition(outcome, for: id)
        #expect(machine.state == outcome)
        #expect(!machine.state.inProgress)
        let retried = machine.begin(UUID())
        #expect(retried)
    }

    @Test func readinessAndAccessDenialArePartOfTheSameBoundedRequest() {
        var machine = SyncStateMachine()
        let id = UUID()
        let started = machine.begin(id)
        let waiting = machine.transition(.waitingForCalendar, for: id)
        let denied = machine.transition(.accessDenied, for: id)
        #expect(started && waiting && denied)
        #expect(machine.state == .accessDenied)
        #expect(!machine.state.inProgress)
    }
}
