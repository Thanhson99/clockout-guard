import Foundation

public enum NativeError: String, Error, Sendable {
    case invalidOrigin, invalidLength, oversizedMessage, invalidJSON, invalidSchema
    case unsupportedProvider, unsupportedVersion, storageFailure
}

public struct NativeReply: Codable {
    public let ok: Bool
    public let error: String?
    public let refreshRequestedAt: Double?
    public let type: String?
    public let requestId: UUID?
    public let schemaVersion: Int?
    public let testID: UUID?
    public let refreshRequestID: UUID?

    public init(error: NativeError? = nil, refreshRequestedAt: Date? = nil, pongID: UUID? = nil,
                testID: UUID? = nil, refreshRequestID: UUID? = nil) {
        ok = error == nil
        self.error = error?.rawValue
        self.refreshRequestedAt = refreshRequestedAt?.timeIntervalSince1970
        type = pongID == nil ? nil : "PONG"
        requestId = pongID
        schemaVersion = pongID == nil ? nil : 1
        self.testID = testID
        self.refreshRequestID = refreshRequestID
    }
}

public enum NativeFrame {
    public static let maxSize = 65_536

    /// A nil header is normal EOF. Partial reads are completed before decoding a frame.
    public static func read(from input: FileHandle) throws -> Data? {
        let header = try readBytes(4, from: input)
        if header.isEmpty { return nil }
        guard header.count == 4 else { throw NativeError.invalidLength }
        let size = header.enumerated().reduce(0) { $0 | Int($1.element) << ($1.offset * 8) }
        guard size > 0 else { throw NativeError.invalidLength }
        guard size <= maxSize else { throw NativeError.oversizedMessage }
        let body = try readBytes(size, from: input)
        guard body.count == size else { throw NativeError.invalidLength }
        return body
    }

    private static func readBytes(_ count: Int, from input: FileHandle) throws -> Data {
        var data = Data()
        while data.count < count {
            guard let part = try input.read(upToCount: count - data.count), !part.isEmpty else { break }
            data.append(part)
        }
        return data
    }

    public static func write(_ reply: NativeReply, to output: FileHandle) throws {
        let body = try JSONEncoder().encode(reply)
        var size = UInt32(body.count).littleEndian
        var frame = Data(bytes: &size, count: 4)
        frame.append(body)
        try output.write(contentsOf: frame)
    }
}

public struct NativeMessage: Sendable {
    private struct Payload: Decodable {
        struct Row: Decodable {
            struct Pair: Decodable {
                let inMinute: Int?
                let outMinute: Int?
            }
            let day: String
            let punches: [Pair]
        }
        let version: Int
        let provider: String
        let kind: String
        let observedAt: Double?
        let requestId: UUID?
        let rows: [Row]?
        let issue: SyncIssue?
    }

    public let providerID: ProviderID
    public let observedAt: Date?
    public let requestId: UUID?
    public let records: [AttendanceRecord]
    public let issue: SyncIssue?

    /// Converts narrowly validated Base calendar data into the provider contract.
    public init(data: Data, now: Date, provider: any AttendanceProvider = BaseVNProvider()) throws {
        guard let object = try? JSONSerialization.jsonObject(with: data) else { throw NativeError.invalidJSON }
        guard let fields = object as? [String: Any],
              Set(fields.keys).isSubset(of: ["version", "provider", "kind", "observedAt", "rows", "issue", "requestId"]),
              let payload = try? JSONDecoder().decode(Payload.self, from: data) else { throw NativeError.invalidSchema }
        guard payload.version == 1 else { throw NativeError.unsupportedVersion }
        guard payload.provider == provider.id.rawValue else { throw NativeError.unsupportedProvider }
        providerID = provider.id
        requestId = payload.requestId
        if payload.kind == "heartbeat" {
            guard Set(fields.keys) == ["version", "provider", "kind"] else { throw NativeError.invalidSchema }
            observedAt = nil
            records = []
            issue = nil
            return
        }
        guard payload.kind == "snapshot", let time = payload.observedAt, time.isFinite,
              (-300...60).contains(time - now.timeIntervalSince1970) else { throw NativeError.invalidSchema }
        let observed = Date(timeIntervalSince1970: time)
        observedAt = observed
        issue = payload.issue
        let requiredKeys = Set(fields.keys).subtracting(["requestId"])
        if payload.issue != nil {
            guard requiredKeys == ["version", "provider", "kind", "observedAt", "issue"] else {
                throw NativeError.invalidSchema
            }
            records = []
            return
        }
        guard requiredKeys == ["version", "provider", "kind", "observedAt", "rows"],
              let rows = payload.rows, rows.count <= 62,
              let rawRows = fields["rows"] as? [[String: Any]], rawRows.allSatisfy(Self.validRowKeys) else {
            throw NativeError.invalidSchema
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = provider.timeZone
        var seen = Set<WorkDay>()
        records = try rows.map { row in
            guard let day = WorkDay(rawValue: row.day), seen.insert(day).inserted,
                  let start = day.start(in: calendar), row.punches.count <= 12 else { throw NativeError.invalidSchema }
            let punches = try row.punches.map { pair in
                guard let checkIn = pair.inMinute, (0..<1440).contains(checkIn),
                      pair.outMinute.map({ (checkIn..<checkIn + 1440).contains($0) }) ?? true else {
                    throw NativeError.invalidSchema
                }
                let input = start.addingTimeInterval(Double(checkIn) * 60)
                let output = pair.outMinute.map { start.addingTimeInterval(Double($0) * 60) }
                guard input <= observed.addingTimeInterval(60),
                      output.map({ $0 <= observed.addingTimeInterval(60) }) ?? true else { throw NativeError.invalidSchema }
                return Punch(checkIn: input, checkOut: output)
            }
            return AttendanceRecord(provider: provider.id, day: day, punches: punches,
                                    verifiedAt: observed, source: provider.source, observedTimeZone: provider.timeZone.identifier)
        }
    }

    private static func validRowKeys(_ row: [String: Any]) -> Bool {
        guard Set(row.keys) == ["day", "punches"], let punches = row["punches"] as? [[String: Any]] else { return false }
        return punches.allSatisfy {
            Set($0.keys).isSubset(of: ["inMinute", "outMinute"]) && $0["inMinute"] != nil
                && !($0["outMinute"] is NSNull)
        }
    }

    public func merge(into snapshot: inout SyncSnapshot, at now: Date) {
        snapshot.lastContact = max(snapshot.lastContact ?? now, now)
        guard let observedAt else { return }
        if let issue {
            if observedAt >= snapshot.lastErrorAt ?? .distantPast {
                snapshot.lastError = issue
                snapshot.lastErrorAt = observedAt
            }
            if observedAt >= max(snapshot.lastSuccess ?? .distantPast, snapshot.issueAt ?? .distantPast) {
                snapshot.issue = issue
                snapshot.issueAt = observedAt
            }
            return
        }
        if observedAt >= snapshot.issueAt ?? .distantPast {
            snapshot.issue = nil
            snapshot.issueAt = nil
        }
        if observedAt >= snapshot.lastSuccess ?? .distantPast {
            snapshot.lastSuccess = observedAt
            snapshot.lastAttendanceRequestID = requestId
        }
        for record in records where record.verifiedAt >= snapshot.records[record.day]?.verifiedAt ?? .distantPast {
            if record.punches.isEmpty, let previous = snapshot.records[record.day], !previous.punches.isEmpty {
                continue
            }
            snapshot.records[record.day] = record
        }
    }
}
