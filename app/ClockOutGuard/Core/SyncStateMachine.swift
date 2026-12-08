import Foundation

public enum AttendanceSyncStage: String, Error, Equatable, Sendable {
    case idle, authenticating, loading, waitingForCalendar, parsing, saving
    case invalidCredentials, redirectBlocked, javaScriptFailure, webProcessTerminated, unsupportedSSO, authenticationTimeout
    case success, authenticationRequired, accessDenied, networkUnavailable, timeout, unsupportedDOM, cancelled, failed

    public var inProgress: Bool {
        switch self {
        case .authenticating, .loading, .waitingForCalendar, .parsing, .saving: true
        default: false
        }
    }
}

/// Only the current request can change state. Terminal responses are final.
public struct SyncStateMachine: Sendable {
    public private(set) var state = AttendanceSyncStage.idle
    public private(set) var requestID: UUID?

    public init() {}

    public mutating func begin(_ id: UUID, authenticating: Bool = false) -> Bool {
        guard !state.inProgress else { return false }
        requestID = id
        state = authenticating ? .authenticating : .loading
        return true
    }

    @discardableResult
    public mutating func transition(_ stage: AttendanceSyncStage, for id: UUID) -> Bool {
        guard requestID == id, state.inProgress, stage != state, stage != .idle, stage != .authenticating else { return false }
        if stage == .success && state != .saving { return false }
        if stage == .saving && state != .parsing { return false }
        if stage == .parsing && state == .saving { return false }
        if (stage == .loading || stage == .waitingForCalendar) && state == .saving { return false }
        state = stage
        return true
    }
}
