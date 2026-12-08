import Darwin
import Foundation

/// The versioned local state shared by the browser bridge and the app.
public struct SyncSnapshot: Codable, Sendable {
    public var schema = 1
    public var records: [WorkDay: AttendanceRecord] = [:]
    public var lastContact: Date?
    public var lastSuccess: Date?
    public var issue: SyncIssue?
    public var issueAt: Date?
    public var lastError: SyncIssue?
    public var lastErrorAt: Date?
    public var refreshRequestedAt: Date?
    public var refreshRequestID: UUID?
    public var refreshReceipt: RefreshReceipt?
    public var lastAttendanceRequestID: UUID?
    public var bridgeTest: BridgeTest?
    public var bridgeTestReceipt: BridgeReceipt?
    public var bridgeReceipt: BridgeReceipt?
    public init() {}

    public func isConnected(at now: Date) -> Bool {
        lastContact.map { (-60..<100).contains(now.timeIntervalSince($0)) } ?? false
    }

    public func evaluate(at now: Date, schedule: Schedule, storageFailed: Bool = false) -> AttendanceEvaluation {
        AttendanceEngine.evaluate(now: now, schedule: schedule, records: records,
                                  issue: !storageFailed && isConnected(at: now) ? issue : .pageUnavailable)
    }
}

/// Loads browser evidence and stores refresh or reset requests.
public protocol AttendanceRepository: Sendable {
    func load() throws -> SyncSnapshot
    func requestRefresh(id: UUID, at date: Date) throws
    func requestBridgeTest(id: UUID, at date: Date) throws
    func reset() throws
}

public enum StorageError: Error { case invalidDirectory, lockFailed, unsupportedVersion, writeFailed }

/// Cross-process transactions use a permanent lock and publish a private atomic replacement.
public struct JSONAttendanceRepository: AttendanceRepository {
    public let directory: URL
    private var file: URL { directory.appendingPathComponent("attendance-v1.json") }

    public static func local() throws -> Self {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: false)
        return Self(directory: support.appendingPathComponent("ClockOut Guard", isDirectory: true))
    }

    public init(directory: URL) { self.directory = directory }

    public func load() throws -> SyncSnapshot {
        try prepare()
        return try read()
    }

    public func requestRefresh(id: UUID, at date: Date) throws {
        _ = try update {
            $0.refreshRequestedAt = date
            $0.refreshRequestID = id
            $0.refreshReceipt = nil
        }
    }

    public func requestBridgeTest(id: UUID, at date: Date) throws {
        _ = try update { $0.bridgeTest = BridgeTest(id: id, requestedAt: date) }
    }

    public func reset() throws {
        try withLock { try write(SyncSnapshot()) }
    }

    public func update(_ change: (inout SyncSnapshot) throws -> Void) throws -> SyncSnapshot {
        try withLock {
            var snapshot = try read()
            try change(&snapshot)
            try write(snapshot)
            return snapshot
        }
    }

    /// Archive only dated evidence. The old bridge file remains available for rollback.
    public func archiveLegacyAttendance(into archive: Self) throws -> SyncSnapshot {
        let saved = try archive.withLock {
            if FileManager.default.fileExists(atPath: archive.file.path) { return try archive.read() }
            let old = try read()
            var evidence = SyncSnapshot()
            evidence.records = old.records
            evidence.lastSuccess = old.lastSuccess
            try archive.write(evidence)
            return evidence
        }
        if FileManager.default.fileExists(atPath: file.path) {
            try withLock {
                var old = try read()
                guard old.refreshRequestID != nil || old.refreshRequestedAt != nil || old.refreshReceipt != nil
                    || old.bridgeTest != nil || old.bridgeTestReceipt != nil else { return }
                old.refreshRequestID = nil
                old.refreshRequestedAt = nil
                old.refreshReceipt = nil
                old.bridgeTest = nil
                old.bridgeTestReceipt = nil
                try write(old)
            }
        }
        return saved
    }

    private func withLock<Value>(_ operation: () throws -> Value) throws -> Value {
        try prepare()
        let lock = directory.appendingPathComponent("attendance.lock").path
        let fd = open(lock, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw StorageError.lockFailed }
        defer { close(fd) }
        while flock(fd, LOCK_EX) != 0 {
            guard errno == EINTR else { throw StorageError.lockFailed }
        }
        defer { flock(fd, LOCK_UN) }
        return try operation()
    }

    private func prepare() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        var attributes = stat()
        guard lstat(directory.path, &attributes) == 0,
              attributes.st_mode & S_IFMT == S_IFDIR,
              attributes.st_uid == getuid(),
              chmod(directory.path, 0o700) == 0 else { throw StorageError.invalidDirectory }
    }

    private func read() throws -> SyncSnapshot {
        do {
            let snapshot = try JSONDecoder().decode(SyncSnapshot.self, from: Data(contentsOf: file))
            guard snapshot.schema == 1 else { throw StorageError.unsupportedVersion }
            return snapshot
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return SyncSnapshot()
        }
    }

    private func write(_ snapshot: SyncSnapshot) throws {
        let temporary = directory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temporary) }
        try JSONEncoder().encode(snapshot).write(to: temporary, options: .withoutOverwriting)
        guard chmod(temporary.path, 0o600) == 0, rename(temporary.path, file.path) == 0 else {
            throw StorageError.writeFailed
        }
    }
}
