import Foundation

public enum ProviderID: String, Codable, Sendable { case baseVN = "base.vn" }
public enum Validation: String, Codable, Sendable { case verified, unknown }
public enum SyncIssue: String, Codable, Error, Sendable {
    case unsupportedDOM, invalidData, sessionExpired, pageUnavailable
}

/// Describes where the provider data originates and how its times are interpreted.
public protocol AttendanceProvider: Sendable {
    var id: ProviderID { get }
    var page: URL { get }
    var source: String { get }
    var timeZone: TimeZone { get }
}

/// Base supplies wall-clock values in Vietnam time, independently of the work schedule.
public struct BaseVNProvider: AttendanceProvider {
    public let id = ProviderID.baseVN
    public let page = URL(string: "https://checkin.base.vn/me")!
    public let source = "base-calendar"
    public let timeZone = TimeZone(identifier: "Asia/Ho_Chi_Minh")!
    public init() {}
}

/// A Gregorian calendar day without an implicit UTC offset.
public struct WorkDay: RawRepresentable, Hashable, Codable, Comparable, Sendable {
    public let rawValue: String

    public init?(rawValue: String) {
        let parts = rawValue.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              rawValue.utf8.allSatisfy({ $0 == 45 || (48...57).contains($0) }),
              let year = Int(parts[0]), (1900...9999).contains(year),
              let month = Int(parts[1]), let day = Int(parts[2]) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let components = DateComponents(year: year, month: month, day: day)
        guard let date = calendar.date(from: components),
              calendar.dateComponents([.year, .month, .day], from: date) == components else { return nil }
        self.rawValue = rawValue
    }

    public init(_ date: Date, in calendar: Calendar) {
        let day = calendar.dateComponents([.year, .month, .day], from: date)
        rawValue = String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
    }

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    public func start(in calendar: Calendar) -> Date? {
        let parts = rawValue.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }
}

/// A pair of provider-observed attendance timestamps.
public struct Punch: Codable, Equatable, Sendable {
    public let checkIn: Date?
    public let checkOut: Date?
    public init(checkIn: Date?, checkOut: Date?) {
        self.checkIn = checkIn
        self.checkOut = checkOut
    }
}

/// Provider evidence associated with a single attendance date.
public struct AttendanceRecord: Codable, Equatable, Sendable {
    public let provider: ProviderID
    public let day: WorkDay
    public let punches: [Punch]
    public let verifiedAt: Date
    public let source: String
    public let observedTimeZone: String?
    public let validation: Validation
    public let issue: SyncIssue?

    public init(provider: ProviderID = .baseVN, day: WorkDay, punches: [Punch],
                verifiedAt: Date, source: String = "base-calendar", validation: Validation = .verified,
                issue: SyncIssue? = nil, observedTimeZone: String? = nil) {
        self.provider = provider
        self.day = day
        self.punches = punches
        self.verifiedAt = verifiedAt
        self.source = source
        self.observedTimeZone = observedTimeZone
        self.validation = validation
        self.issue = issue
    }

    public var checkIn: Date? { punches.compactMap(\.checkIn).min() }
    public var checkOut: Date? { punches.compactMap(\.checkOut).max() }
    public var hasOpenPunch: Bool { punches.contains { $0.checkIn != nil && $0.checkOut == nil } }
    public var completed: Bool {
        validation == .verified && !punches.isEmpty && punches.allSatisfy {
            guard let start = $0.checkIn, let end = $0.checkOut else { return false }
            return end >= start
        }
    }
}

/// Business status evaluated for the active shift.
public enum AttendanceStatus: String, Codable, Sendable {
    case completed, working, missingCheckout, noCheckIn, dayOff, unknown
}

/// Shift boundaries expressed as minutes from local midnight.
public struct ShiftOverride: Codable, Equatable, Sendable {
    public var start: Int
    public var end: Int
    public var overnight: Bool
    public init(start: Int, end: Int, overnight: Bool) {
        self.start = start
        self.end = end
        self.overnight = overnight
    }
}

/// Work calendar, reminder lead time and date-specific shift rules.
public struct Schedule: Codable, Equatable, Sendable {
    public var timeZone = "Asia/Ho_Chi_Minh"
    public var weekdays: Set<Int> = [2, 3, 4, 5, 6]
    public var shift = ShiftOverride(start: 510, end: 1080, overnight: false)
    public var reminderLead = 5
    public var warningDelay = 0
    public var holidays: Set<WorkDay> = []
    public var leave: Set<WorkDay> = []
    public var overrides: [WorkDay: ShiftOverride] = [:]
    public var freshnessMinutes = 15
    public init() {}

    public var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: timeZone) ?? BaseVNProvider().timeZone
        return calendar
    }

    public func window(for day: WorkDay) -> DateInterval? {
        let shift = overrides[day] ?? self.shift
        let calendar = self.calendar
        guard (0..<1440).contains(shift.start), (0..<1440).contains(shift.end),
              let startDay = day.start(in: calendar),
              let endDay = calendar.date(byAdding: .day, value: shift.overnight ? 1 : 0, to: startDay),
              let start = calendar.date(bySettingHour: shift.start / 60, minute: shift.start % 60, second: 0, of: startDay),
              let end = calendar.date(bySettingHour: shift.end / 60, minute: shift.end % 60, second: 0, of: endDay),
              end > start, end.timeIntervalSince(start) <= 90_000 else { return nil }
        return DateInterval(start: start, end: end)
    }

    public func isDayOff(_ day: WorkDay) -> Bool {
        if overrides[day] != nil { return false }
        guard let start = day.start(in: calendar) else { return false }
        return holidays.contains(day) || leave.contains(day) || !weekdays.contains(calendar.component(.weekday, from: start))
    }
}

/// A workday evaluation and the evidence used to reach it.
public struct AttendanceEvaluation: Sendable {
    public let day: WorkDay
    public let status: AttendanceStatus
    public let record: AttendanceRecord?
    public let stale: Bool
}

/// Evaluates the active shift and its evidence without depending on system services.
public enum AttendanceEngine {
    public static func evaluate(now: Date, schedule: Schedule, records: [WorkDay: AttendanceRecord],
                                issue: SyncIssue? = nil) -> AttendanceEvaluation {
        let calendar = schedule.calendar
        let today = WorkDay(now, in: calendar)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: now).map { WorkDay($0, in: calendar) }
        let day = yesterday.flatMap { previous -> WorkDay? in
            guard let window = schedule.window(for: previous), window.end > calendar.startOfDay(for: now),
                  now < window.end.addingTimeInterval(TimeInterval(max(0, schedule.warningDelay) + 120) * 60),
                  schedule.window(for: today).map({ now < $0.start }) ?? true,
                  records[today]?.checkIn == nil,
                  records[previous]?.checkIn != nil || (!schedule.isDayOff(previous) && now <= window.end) else { return nil }
            return previous
        } ?? today
        let record = records[day]
        let stale = record.map { now.timeIntervalSince($0.verifiedAt) > Double(schedule.freshnessMinutes) * 60 } ?? false
        let window = schedule.window(for: day)
        guard issue == nil, let record, record.validation == .verified, !stale,
              record.verifiedAt <= now.addingTimeInterval(60), let window else {
            return AttendanceEvaluation(day: day, status: .unknown, record: record, stale: stale)
        }
        if record.completed {
            return AttendanceEvaluation(day: day, status: .completed, record: record, stale: false)
        }
        guard record.hasOpenPunch else {
            let off = record.punches.isEmpty && schedule.isDayOff(day)
            return AttendanceEvaluation(day: day, status: off ? .dayOff : .noCheckIn, record: record, stale: false)
        }
        let threshold = window.end.addingTimeInterval(Double(schedule.warningDelay) * 60)
        let status: AttendanceStatus
        if now < threshold {
            status = .working
        } else {
            status = record.verifiedAt >= threshold ? .missingCheckout : .unknown
        }
        return AttendanceEvaluation(day: day, status: status,
                                    record: record, stale: false)
    }

    public static func incompleteDays(records: [WorkDay: AttendanceRecord], schedule: Schedule, now: Date) -> [WorkDay] {
        records.values.filter { record in
            guard let window = schedule.window(for: record.day) else { return false }
            return record.validation == .verified && record.hasOpenPunch
                && record.verifiedAt >= window.end.addingTimeInterval(Double(schedule.warningDelay) * 60)
                && record.verifiedAt <= now
        }.map(\.day).sorted(by: >)
    }
}

public struct MonthlyAttendanceHistory: Codable, Equatable, Sendable {
    public enum Source: String, Codable, Sendable { case legacy, native }
    public enum Status: String, Codable, Sendable { case unresolved, resolved }

    public struct Entry: Codable, Equatable, Sendable {
        public let source: Source
        public let status: Status
        public let observedAt: Date?
    }

    public private(set) var entries: [WorkDay: Entry]

    public init(legacyUnresolved: Set<WorkDay> = []) {
        entries = Dictionary(uniqueKeysWithValues: legacyUnresolved.map {
            ($0, Entry(source: .legacy, status: .unresolved, observedAt: nil))
        })
    }

    public mutating func reconcile(native: [WorkDay: AttendanceRecord], imported: [WorkDay: AttendanceRecord],
                                   schedule: Schedule, now: Date) {
        for day in AttendanceEngine.incompleteDays(records: imported, schedule: schedule, now: now)
            where entries[day] == nil {
            entries[day] = Entry(source: .legacy, status: .unresolved, observedAt: imported[day]?.verifiedAt)
        }
        for record in imported.values where record.completed && record.verifiedAt <= now && entries[record.day] == nil {
            entries[record.day] = Entry(source: .legacy, status: .resolved, observedAt: record.verifiedAt)
        }
        let missing = Set(AttendanceEngine.incompleteDays(records: native, schedule: schedule, now: now))
        for record in native.values where record.verifiedAt <= now && (record.completed || missing.contains(record.day)) {
            guard entries[record.day]?.source != .native
                    || (entries[record.day]?.observedAt ?? .distantPast) <= record.verifiedAt else { continue }
            entries[record.day] = Entry(source: .native, status: record.completed ? .resolved : .unresolved,
                                        observedAt: record.verifiedAt)
        }
    }

    public func days(month: String? = nil, status: Status? = nil) -> [WorkDay] {
        entries.keys.filter { day in
            (month == nil || String(day.rawValue.prefix(7)) == month)
                && (status == nil || entries[day]?.status == status)
        }.sorted(by: >)
    }
}
