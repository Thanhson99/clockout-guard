import Foundation
@testable import GuardCore
import Testing

struct BridgeDiagnosticsTests {
    @Test func transitionsDistinguishUnavailableHostFromDisconnectedChrome() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var snapshot = SyncSnapshot()
        let schedule = Schedule()
        func health(chrome: Bool, installed: Bool, at date: Date = now) -> ConnectionHealth {
            snapshot.connectionHealth(at: date, result: snapshot.evaluate(at: date, schedule: schedule),
                                      chromeRunning: chrome, hostConfigured: installed, storageFailed: false)
        }
        #expect(health(chrome: false, installed: true) == .chromeClosed)
        #expect(health(chrome: true, installed: false) == .hostUnavailable)
        #expect(health(chrome: true, installed: true) == .awaitingWorker)
        snapshot.lastContact = now
        #expect(health(chrome: true, installed: true) == .legacyHeartbeat)

        let diagnostic = BridgeDiagnostic(base: .absent, parser: .waiting, sync: .idle, error: nil,
                                          latencyMs: 4, extensionVersion: "0.1.0", testID: nil,
                                          requestId: nil, observedAt: nil, refresh: nil)
        snapshot.bridgeReceipt = BridgeReceipt(diagnostic: diagnostic, receivedAt: now)
        #expect(health(chrome: true, installed: true) == .baseAbsent)
        #expect(health(chrome: false, installed: true, at: now.addingTimeInterval(100)) == .chromeClosed)
        #expect(snapshot.currentReceipt(at: now.addingTimeInterval(100)) == nil)
    }

    @Test func staleAttendanceDoesNotLookVerifiedWithAnActiveBridge() throws {
        let schedule = Schedule()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let day = WorkDay(now, in: schedule.calendar)
        let age = Double(schedule.freshnessMinutes * 60 + 1)
        let record = AttendanceRecord(day: day, punches: [], verifiedAt: now.addingTimeInterval(-age))
        var snapshot = SyncSnapshot()
        snapshot.records[day] = record
        snapshot.lastContact = now
        let result = snapshot.evaluate(at: now, schedule: schedule)
        #expect(result.stale)
        #expect(snapshot.connectionHealth(at: now, result: result, chromeRunning: true,
                                          hostConfigured: true, storageFailed: false) == .stale)
    }

    @Test func refreshIgnoresAmbientSnapshotsAndExpiresAtItsDeadline() throws {
        var snapshot = SyncSnapshot()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        snapshot.refreshRequestedAt = now
        let id = UUID()
        snapshot.refreshRequestID = id
        snapshot.lastSuccess = now.addingTimeInterval(10)
        snapshot.issueAt = now.addingTimeInterval(20)
        snapshot.refreshReceipt = RefreshReceipt(id: UUID(), outcome: .failed)

        #expect(snapshot.refreshIsPending(at: now.addingTimeInterval(89)))
        #expect(snapshot.refreshResult(at: now.addingTimeInterval(89)) == nil)
        #expect(!snapshot.refreshIsPending(at: now.addingTimeInterval(90)))
        #expect(snapshot.refreshResult(at: now.addingTimeInterval(90)) == .timeout)
        snapshot.refreshReceipt = RefreshReceipt(id: id, outcome: .failed)
        #expect(!snapshot.refreshIsPending(at: now.addingTimeInterval(25)))
        #expect(snapshot.refreshResult(at: now.addingTimeInterval(25)) == .failed)
    }

    @Test func lateAbsenceAndOldRefreshReceiptCannotOverwriteNewState() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let repo = JSONAttendanceRepository(directory: directory)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let old = UUID()
        let current = UUID()
        try repo.requestRefresh(id: old, at: now.addingTimeInterval(-10))
        try repo.requestRefresh(id: current, at: now.addingTimeInterval(-5))
        let storedID = UUID()
        let snapshot = try JSONSerialization.data(withJSONObject: [
            "kind": "snapshot", "version": 1, "provider": "base.vn", "requestId": storedID.uuidString,
            "observedAt": now.timeIntervalSince1970, "rows": [
                ["day": WorkDay(now, in: Schedule().calendar).rawValue, "punches": [["inMinute": 0]]]
            ]
        ])
        #expect(NativeBridge.reply(to: snapshot, repository: repo, now: now).ok)
        func report(base: String, observedAt: Date, refresh: (UUID, String)? = nil) throws -> NativeReply {
            var diagnostic: [String: Any] = ["base": base, "parser": base == "active" ? "parsed" : "waiting",
                "sync": base == "active" ? "saved" : "idle", "extensionVersion": "0.1.0", "latencyMs": 3,
                "requestId": UUID().uuidString, "observedAt": observedAt.timeIntervalSince1970]
            if let (id, outcome) = refresh { diagnostic["refresh"] = ["id": id.uuidString, "outcome": outcome] }
            let data = try JSONSerialization.data(withJSONObject: ["kind": "diagnostics", "version": 1, "diagnostic": diagnostic])
            return NativeBridge.reply(to: data, repository: repo, now: now.addingTimeInterval(1))
        }
        #expect(try report(base: "absent", observedAt: now.addingTimeInterval(-3), refresh: (old, "failed")).ok)
        let withOlderAbsence = try repo.load()
        #expect(withOlderAbsence.connectionHealth(at: now, result: withOlderAbsence.evaluate(at: now, schedule: Schedule()),
            chromeRunning: true, hostConfigured: true, storageFailed: false) != .baseAbsent)
        #expect(try report(base: "active", observedAt: now, refresh: (current, "saved")).ok)
        #expect(try report(base: "absent", observedAt: now.addingTimeInterval(-2), refresh: (old, "failed")).ok)
        let state = try repo.load()
        #expect(state.bridgeReceipt?.diagnostic.base == .active)
        #expect(state.refreshRequestID == current)
        #expect(state.refreshReceipt?.id == current)
        #expect(state.refreshResult(at: now) == .saved)
        #expect(state.lastAttendanceRequestID == storedID)
        #expect(state.records.count == 1)
    }
}
