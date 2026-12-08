import Foundation
import os

public enum BasePageStage: String, Codable, Sendable { case absent, loading, active, contentUnavailable, refreshFailed }
public enum ParserStage: String, Codable, Sendable { case waiting, parsed, unsupportedDOM, invalidData, sessionExpired, pageUnavailable }
public enum BridgeSyncStage: String, Codable, Sendable { case idle, saved, failed }
public enum BridgeErrorCode: String, Codable, Sendable {
    case hostNotFound, hostForbidden, hostStartFailed, hostExited, nativeMessagingFailed
    case timeout, missingResponse, protocolMismatch, hostRejected, storageFailure, contentUnavailable, refreshFailed
    case siteAccessDenied, tabDiscoveryFailed
}

public enum RefreshOutcome: String, Codable, Sendable { case saved, failed, timeout }

public struct RefreshReceipt: Codable, Sendable {
    public let id: UUID
    public let outcome: RefreshOutcome
}

/// The persisted bridge receipt contains only enumerated states and runtime measurements.
public struct BridgeDiagnostic: Codable, Sendable {
    public let base: BasePageStage
    public let parser: ParserStage
    public let sync: BridgeSyncStage
    public let error: BridgeErrorCode?
    public let latencyMs: Int
    public let extensionVersion: String
    public let testID: UUID?
    public let requestId: UUID?
    public let observedAt: Double?
    public let refresh: RefreshReceipt?

    func observationDate(receivedAt: Date) -> Date {
        observedAt.map(Date.init(timeIntervalSince1970:)) ?? receivedAt
    }

    var isValid: Bool {
        (0...15_000).contains(latencyMs)
            && extensionVersion.range(of: #"^[0-9]{1,5}(\.[0-9]{1,5}){1,3}$"#, options: .regularExpression) != nil
    }
}

public struct BridgeReceipt: Codable, Sendable {
    public let diagnostic: BridgeDiagnostic
    public let receivedAt: Date
}

public struct BridgeTest: Codable, Sendable {
    public let id: UUID
    public let requestedAt: Date
}

/// The host validates bridge commands independently from any attendance payload.
enum BridgeCommand {
    case ping(UUID)
    case diagnostics(BridgeDiagnostic)

    static func decode(_ data: Data) throws -> Self? {
        let fields = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard let fields, let kind = fields["kind"] as? String,
              kind == "ping" || kind == "diagnostics" else { return nil }
        struct Command: Decodable {
            let version: Int
            let requestId: UUID?
            let diagnostic: BridgeDiagnostic?
        }
        guard let command = try? JSONDecoder().decode(Command.self, from: data) else { throw NativeError.invalidSchema }
        guard command.version == 1 else { throw NativeError.unsupportedVersion }
        if kind == "ping" {
            guard Set(fields.keys) == ["kind", "version", "requestId"], let id = command.requestId else {
                throw NativeError.invalidSchema
            }
            return .ping(id)
        }
        guard Set(fields.keys) == ["kind", "version", "diagnostic"], let diagnostic = command.diagnostic,
              diagnostic.isValid, let body = fields["diagnostic"] as? [String: Any],
              Set(body.keys).isSubset(of: ["base", "parser", "sync", "error", "latencyMs", "extensionVersion", "testID",
                                          "requestId", "observedAt", "refresh"]),
              (body["refresh"] as? [String: Any]).map({ Set($0.keys) == ["id", "outcome"] }) ?? true
        else { throw NativeError.invalidSchema }
        return .diagnostics(diagnostic)
    }
}

/// Processes the current bridge protocol and the original attendance and heartbeat messages.
public enum NativeBridge {
    private static let log = Logger(subsystem: "vn.clockoutguard", category: "Connection")
    public static func reply(to data: Data, repository: JSONAttendanceRepository, now: Date) -> NativeReply {
        do {
            let command: BridgeCommand?
            do { command = try BridgeCommand.decode(data) }
            catch let error as NativeError { throw error }
            catch { throw NativeError.invalidJSON }
            switch command {
            case .ping(let id):
                do {
                    let snapshot = try repository.update { $0.lastContact = max($0.lastContact ?? now, now) }
                    let test = snapshot.bridgeTest
                    let testID = test.flatMap {
                        (0..<60).contains(now.timeIntervalSince($0.requestedAt)) ? $0.id : nil
                    }
                    let refreshDone = snapshot.refreshReceipt != nil
                        && snapshot.refreshReceipt?.id == snapshot.refreshRequestID
                    log.debug("requestId=\(id.uuidString, privacy: .public) stage=native-ping outcome=acknowledged")
                    return NativeReply(refreshRequestedAt: refreshDone ? nil : snapshot.refreshRequestedAt,
                                       pongID: id, testID: testID,
                                       refreshRequestID: refreshDone ? nil : snapshot.refreshRequestID)
                } catch {
                    return NativeReply(error: .storageFailure, pongID: id)
                }
            case .diagnostics(let report):
                let observed = report.observationDate(receivedAt: now)
                guard (-300...60).contains(observed.timeIntervalSince(now)) else { throw NativeError.invalidSchema }
                _ = try repository.update { state in
                    let receipt = BridgeReceipt(diagnostic: report, receivedAt: now)
                    let previous = state.bridgeReceipt.map { $0.diagnostic.observationDate(receivedAt: $0.receivedAt) }
                    if observed >= previous ?? .distantPast {
                        state.bridgeReceipt = receipt
                    }
                    if let refresh = report.refresh, refresh.id == state.refreshRequestID, state.refreshReceipt == nil,
                       refresh.outcome != .saved || (state.lastSuccess ?? .distantPast) >= (state.refreshRequestedAt ?? .distantFuture) {
                        state.refreshReceipt = refresh
                    }
                    if let testID = report.testID, state.bridgeTest?.id == testID {
                        state.bridgeTestReceipt = receipt
                        state.bridgeTest = nil
                    }
                }
                if let id = report.requestId {
                    log.debug("requestId=\(id.uuidString, privacy: .public) stage=diagnostic-store outcome=acknowledged")
                }
                return NativeReply()
            case nil:
                let message = try NativeMessage(data: data, now: now)
                let snapshot = try repository.update { message.merge(into: &$0, at: now) }
                if let id = message.requestId {
                    log.debug("requestId=\(id.uuidString, privacy: .public) stage=attendance-store outcome=acknowledged")
                }
                return NativeReply(refreshRequestedAt: snapshot.refreshRequestedAt)
            }
        } catch {
            return NativeReply(error: error as? NativeError ?? .storageFailure)
        }
    }
}

public enum ConnectionHealth: String, Sendable {
    case chromeClosed, hostUnavailable, awaitingWorker, legacyHeartbeat, storageUnavailable
    case baseAbsent, baseLoading, contentUnavailable, parserFailed, syncFailed, stale, verified, awaitingAttendance
}

extension SyncSnapshot {
    public static let refreshTimeout: TimeInterval = 90

    public func refreshIsPending(at now: Date) -> Bool {
        guard let requested = refreshRequestedAt,
              (0..<Self.refreshTimeout).contains(now.timeIntervalSince(requested)) else { return false }
        if let id = refreshRequestID { return refreshReceipt?.id != id }
        // Compatibility with a refresh already queued by an older app.
        return max(lastSuccess ?? .distantPast, issueAt ?? .distantPast) < requested
    }

    public func refreshResult(at now: Date) -> RefreshOutcome? {
        guard let id = refreshRequestID, let requested = refreshRequestedAt else { return nil }
        if refreshReceipt?.id == id { return refreshReceipt?.outcome }
        return now.timeIntervalSince(requested) >= Self.refreshTimeout ? .timeout : nil
    }

    public func currentReceipt(at now: Date) -> BridgeReceipt? {
        guard isConnected(at: now), let receipt = bridgeReceipt else { return nil }
        let observed = receipt.diagnostic.observationDate(receivedAt: receipt.receivedAt)
        guard (-60..<100).contains(now.timeIntervalSince(observed)) else { return nil }
        let report = receipt.diagnostic
        if observed < lastSuccess ?? .distantPast,
           report.base != .active || report.parser != .parsed || report.sync != .saved { return nil }
        return receipt
    }

    public func connectionHealth(at now: Date, result: AttendanceEvaluation, chromeRunning: Bool,
                                 hostConfigured: Bool?, storageFailed: Bool) -> ConnectionHealth {
        if storageFailed { return .storageUnavailable }
        if !isConnected(at: now) {
            if !chromeRunning { return .chromeClosed }
            return hostConfigured == false ? .hostUnavailable : .awaitingWorker
        }
        let receipt = currentReceipt(at: now)
        if let report = receipt?.diagnostic {
            if report.base == .absent { return .baseAbsent }
            if report.base == .loading { return .baseLoading }
            if report.base == .contentUnavailable { return .contentUnavailable }
            if report.base == .refreshFailed || report.sync == .failed { return .syncFailed }
            if report.parser != .waiting && report.parser != .parsed { return .parserFailed }
        } else if issue != nil {
            return .parserFailed
        }
        if result.stale { return .stale }
        if result.status != .unknown { return .verified }
        return receipt == nil ? .legacyHeartbeat : .awaitingAttendance
    }
}

/// Checks the current install footprint without launching an arbitrary executable from a manifest.
public enum NativeHostInstallation {
    public static func isConfigured() -> Bool {
        struct Manifest: Decodable {
            let name: String
            let path: String
            let type: String
            let allowed_origins: [String]
        }
        let manager = FileManager.default
        guard let support = try? manager.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                             appropriateFor: nil, create: false) else { return false }
        let registration = support.appendingPathComponent(
            "Google/Chrome/NativeMessagingHosts/vn.clockout_guard.host.json")
        let directory = support.appendingPathComponent("ClockOut Guard")
        let expected = directory.appendingPathComponent("clockout-native-host")
        guard let data = try? Data(contentsOf: registration),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: data),
              let origin = try? String(contentsOf: directory.appendingPathComponent("allowed-origin"), encoding: .utf8),
              manifest.name == "vn.clockout_guard.host", manifest.type == "stdio", manifest.path == expected.path,
              manifest.allowed_origins == [origin.trimmingCharacters(in: .whitespacesAndNewlines)],
              manifest.allowed_origins.first?.range(of: #"^chrome-extension://[a-p]{32}/$"#,
                                                    options: .regularExpression) != nil else { return false }
        return manager.isExecutableFile(atPath: expected.path)
    }
}
