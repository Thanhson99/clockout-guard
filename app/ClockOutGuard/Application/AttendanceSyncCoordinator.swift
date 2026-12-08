import Foundation
import GuardCore
import os

@MainActor
protocol NativeAttendanceProvider: AnyObject {
    func read(requestID: UUID, stage: @escaping (AttendanceSyncStage) -> Void) async throws -> NativeMessage
    func stop()
}

@MainActor
final class AttendanceSyncCoordinator {
    private var machine = SyncStateMachine()
    private var operation: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var provider: (any NativeAttendanceProvider)?
    private let timeout: Duration
    private let log = Logger(subsystem: "vn.clockoutguard", category: "NativeBase")
    var didChange: ((AttendanceSyncStage) -> Void)?
    var state: AttendanceSyncStage { machine.state }
    var requestID: UUID? { machine.requestID }
    private var phaseStarted = ContinuousClock.now

    init(timeout: Duration = .seconds(30)) { self.timeout = timeout }

    func start(_ provider: any NativeAttendanceProvider, requestID id: UUID = UUID(),
               save: @escaping (NativeMessage) async throws -> Void) {
        guard machine.begin(id) else { return }
        self.provider = provider
        phaseStarted = .now
        publish(id)
        deadline = Task { [weak self, timeout] in
            do { try await Task.sleep(for: timeout) } catch { return }
            self?.finish(.timeout, id: id)
        }
        operation = Task { [weak self] in
            guard let self else { return }
            do {
                let began = Date()
                let message = try await readWithRetry(provider, id: id)
                guard message.requestId == id, message.providerID == .baseVN, message.issue == nil,
                      let observed = message.observedAt,
                      observed >= began.addingTimeInterval(-1), observed <= Date().addingTimeInterval(1)
                else { throw AttendanceSyncStage.failed }
                try Task.checkCancellation()
                guard machine.transition(.saving, for: id) else { return }
                publish(id)
                try await save(message)
                finish(.success, id: id)
            } catch {
                let stage = error as? AttendanceSyncStage ?? (error is CancellationError ? .cancelled : .failed)
                finish(stage, id: id)
            }
        }
    }

    func cancel() {
        if let id = machine.requestID { finish(.cancelled, id: id) }
    }

    private func readWithRetry(_ provider: any NativeAttendanceProvider, id: UUID) async throws -> NativeMessage {
        for backoff in [2, 4] {
            do { return try await read(provider, id: id) }
            catch AttendanceSyncStage.networkUnavailable {
                try await Task.sleep(for: .seconds(backoff))
                try Task.checkCancellation()
            }
        }
        return try await read(provider, id: id)
    }

    private func read(_ provider: any NativeAttendanceProvider, id: UUID) async throws -> NativeMessage {
        try await provider.read(requestID: id) { [weak self] stage in
            guard let self, machine.transition(stage, for: id) else { return }
            publish(id)
        }
    }

    private func finish(_ stage: AttendanceSyncStage, id: UUID) {
        guard machine.transition(stage, for: id) else { return }
        deadline?.cancel()
        operation?.cancel()
        deadline = nil
        operation = nil
        provider?.stop()
        provider = nil
        publish(id)
    }

    private func publish(_ id: UUID) {
        let elapsed = phaseStarted.duration(to: .now).components
        let phaseMs = elapsed.seconds * 1_000 + elapsed.attoseconds / 1_000_000_000_000_000
        phaseStarted = .now
        log.info("requestId=\(id.uuidString, privacy: .public) stage=\(self.state.rawValue, privacy: .public) previousStageMs=\(phaseMs, privacy: .public)")
        didChange?(state)
    }
}
