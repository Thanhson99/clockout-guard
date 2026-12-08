import Foundation

public enum GuardMode: String, Codable, CaseIterable, Sendable { case regular, accessory }

public enum SessionEnd: String, Sendable { case appQuit, unclassified, shutdown, restart, logout }
public enum GuardDecision: Equatable, Sendable { case allow, unavailable, warn, consumeException }
public enum GuardEvidence: Equatable, Sendable { case unavailable, clear, verifiedOpen }
public enum SessionWarningOutcome: String, Sendable { case userConfirmed, timedOut, unavailable, skipped, userCancelled }

/// A session warning always defaults to continuing after a bounded wait.
public struct TerminationPolicy: Sendable {
    public static let warningSeconds: TimeInterval = 12
    public private(set) var exceptionUntil: Date?
    public init() {}

    public mutating func arm(at date: Date) { exceptionUntil = date.addingTimeInterval(120) }

    public static func evidence(for result: AttendanceEvaluation, schedule: Schedule, now: Date,
                                providerAvailable: Bool) -> GuardEvidence {
        guard !schedule.isDayOff(result.day), let window = schedule.window(for: result.day) else { return .clear }
        let today = WorkDay(now, in: schedule.calendar)
        if result.day != today && now >= window.end { return .clear }
        guard providerAvailable, !result.stale, let record = result.record, record.validation == .verified,
              record.verifiedAt <= now.addingTimeInterval(60) else { return .unavailable }
        return record.hasOpenPunch ? .verifiedOpen : .clear
    }

    public mutating func decide(_ request: SessionEnd, enabled: Bool, evidence: GuardEvidence, now: Date) -> GuardDecision {
        if request == .appQuit { return .allow }
        if request == .unclassified { return .unavailable }
        guard enabled else { return .allow }
        if let until = exceptionUntil {
            exceptionUntil = nil
            if now < until { return .consumeException }
        }
        switch evidence {
        case .unavailable: return .unavailable
        case .clear: return .allow
        case .verifiedOpen: return .warn
        }
    }
}

public enum LoginRegistration: Equatable, Sendable {
    case disabled, enabled, requiresApproval, unavailable

    public var registered: Bool { self == .enabled || self == .requiresApproval }

    public func update(enabled: Bool, register: () throws -> Void, unregister: () throws -> Void) rethrows {
        guard registered != enabled else { return }
        if enabled { try register() } else { try unregister() }
    }
}

public struct ReminderOptions: Codable, Equatable, Sendable {
    public var enabled = true
    public var earlyEnabled: Bool? = false
    public var atEndEnabled: Bool? = true
    public var interval = 30
    public var dailyLimit = 4
    public var persistentPanel: Bool?
    public var quietEnabled = false
    public var checkInEnabled: Bool?
    public var checkInMinute: Int?
    public var checkOutMinute: Int?
    public var repeatMinutes: Int?
    public var presentation: AttendanceAlertMode?
    public var quietStart = 22 * 60
    public var quietEnd = 7 * 60
    public init() {}

    /// A saved false is a notification-only choice. A missing key uses the current default.
    public var effectivePresentation: AttendanceAlertMode {
        if let presentation { return presentation }
        switch persistentPanel {
        case true?: return .persistent
        case false?: return .notification
        case nil: return .persistent
        }
    }
}

public enum ReminderPhase: String, Codable, Hashable, Sendable { case early, end, snooze }
public enum ReminderAction: String, Sendable { case snooze = "snooze-checkout", dismiss = "dismiss-checkout" }

public struct ReminderLedger: Codable, Sendable {
    public var day: WorkDay?
    public var count = 0
    public var lastSent: Date?
    public var phases: Set<ReminderPhase>?
    public var snoozeUntil: Date?
    public var dismissed: Bool?
    public var notificationID: UUID?
    public init() {}

    public mutating func reserve(_ phase: ReminderPhase, for day: WorkDay, at now: Date, id: UUID) {
        if self.day != day { self = ReminderLedger() }
        self.day = day
        count += 1
        lastSent = now
        phases = (phases ?? []).union([phase])
        snoozeUntil = nil
        notificationID = id
    }

    public mutating func apply(_ action: ReminderAction, id: UUID, at now: Date, options: ReminderOptions) -> Bool {
        guard notificationID == id, let day else { return false }
        notificationID = nil
        switch action {
        case .snooze: snooze(for: day, at: now, options: options)
        case .dismiss:
            snoozeUntil = nil
            dismissed = true
        }
        return true
    }

    public mutating func snooze(for day: WorkDay, at now: Date, options: ReminderOptions) {
        if self.day != day { self = ReminderLedger() }
        self.day = day
        notificationID = nil
        snoozeUntil = now.addingTimeInterval(Double(max(5, options.interval)) * 60)
    }

    public mutating func clearPending() {
        notificationID = nil
        snoozeUntil = nil
    }
}

public enum ReminderEvidence: Equatable, Sendable { case open, checkedOut, empty, unverified }

public struct ReminderPlan: Sendable {
    public var due: ReminderPhase?
    public var nextCheck: Date?
    public var scheduledAt: Date?
}

/// Plans a notification for the active shift from an explicit clock and current evidence.
public enum ReminderPolicy {
    public static let catchUpSeconds: TimeInterval = 120 * 60

    public static func earlyDate(in window: DateInterval, leadMinutes: Int) -> Date? {
        guard leadMinutes > 0 else { return nil }
        return max(window.start, window.end.addingTimeInterval(-Double(leadMinutes) * 60))
    }

    public static let minimumReminderSpacing: TimeInterval = 10 * 60

    public static func plan(for result: AttendanceEvaluation, schedule: Schedule, options: ReminderOptions,
                            ledger: ReminderLedger, now: Date, providerAvailable: Bool,
                            canNotify: Bool, allowVerification: Bool = false) -> ReminderPlan {
        let idle = ReminderPlan()
        let evidence = evidence(for: result, providerAvailable: providerAvailable)
        let cachedOpen = providerAvailable && result.record?.validation == .verified
            && result.record?.hasOpenPunch == true
            && (result.record?.verifiedAt ?? .distantFuture) <= now.addingTimeInterval(60)
        guard canNotify, evidence == .open || (evidence == .unverified && (allowVerification || cachedOpen)),
              let slot = slot(for: result.day, schedule: schedule, options: options, ledger: ledger,
                              now: now, catchUp: true) else { return idle }
        return slot.date > now ? ReminderPlan(nextCheck: slot.date) : ReminderPlan(due: slot.phase, scheduledAt: slot.date)
    }

    public static func evidence(for result: AttendanceEvaluation, providerAvailable: Bool) -> ReminderEvidence {
        guard providerAvailable, !result.stale else { return .unverified }
        switch result.status {
        case .working, .missingCheckout: return .open
        case .completed: return .checkedOut
        case .noCheckIn, .dayOff: return .empty
        case .unknown: return .unverified
        }
    }

    /// A schedule preview is conditional on the shift still having an open punch.
    public static func preview(schedule: Schedule, options: ReminderOptions, ledger: ReminderLedger, now: Date) -> Date? {
        guard options.enabled else { return nil }
        let calendar = schedule.calendar
        return (-1...28).compactMap { offset -> Date? in
            guard let date = calendar.date(byAdding: .day, value: offset, to: now) else { return nil }
            return slot(for: WorkDay(date, in: calendar), schedule: schedule, options: options, ledger: ledger,
                        now: now, catchUp: false)?.date
        }.min()
    }

    public static func canSnooze(for result: AttendanceEvaluation, schedule: Schedule,
                                 options: ReminderOptions, ledger: ReminderLedger, now: Date) -> Bool {
        let allDayQuiet = options.quietEnabled && options.quietStart == options.quietEnd
        guard options.enabled, !allDayQuiet, (options.atEndEnabled ?? true) || options.earlyEnabled == true,
              !schedule.isDayOff(result.day), result.record?.validation == .verified,
              result.record?.hasOpenPunch == true, let window = schedule.window(for: result.day)
        else { return false }
        let first = (options.earlyEnabled == true ? earlyDate(in: window, leadMinutes: schedule.reminderLead) : nil)
            ?? window.end
        let until = now.addingTimeInterval(Double(max(5, options.interval)) * 60)
        guard now >= first, until < window.end.addingTimeInterval(catchUpSeconds) else { return false }
        return ledger.day != result.day || (ledger.dismissed != true && ledger.count < max(1, options.dailyLimit)
            && ledger.snoozeUntil == nil)
    }

    private static func slot(for day: WorkDay, schedule: Schedule, options: ReminderOptions,
                             ledger: ReminderLedger, now: Date, catchUp: Bool) -> (phase: ReminderPhase, date: Date)? {
        let allDayQuiet = options.quietEnabled && options.quietStart == options.quietEnd
        guard options.enabled, !allDayQuiet, !schedule.isDayOff(day), let window = schedule.window(for: day)
        else { return nil }

        let sameDay = ledger.day == day
        let limit = window.end.addingTimeInterval(catchUpSeconds)
        guard now < limit, !sameDay || (ledger.dismissed != true && ledger.count < max(1, options.dailyLimit))
        else { return nil }

        let sent = sameDay ? ledger.phases ?? [] : []
        let lastSent = sameDay ? ledger.lastSent : nil
        let legacy = ledger.phases == nil ? lastSent : nil
        let atEnd = options.atEndEnabled ?? true
        let earlyAt = (options.earlyEnabled ?? options.enabled)
            ? earlyDate(in: window, leadMinutes: schedule.reminderLead) : nil
        let recentEarly = (sent.contains(.early) || legacy != nil)
            && (lastSent ?? .distantPast) >= window.end.addingTimeInterval(-minimumReminderSpacing)
        let snoozedAfterEnd = sent.contains(.snooze) && (lastSent ?? .distantPast) >= window.end
        let endSent = sent.contains(.end) || recentEarly || snoozedAfterEnd
        let earlySent = sent.contains(.early) || legacy != nil
        let phase: ReminderPhase
        let date: Date
        if let snooze = sameDay ? ledger.snoozeUntil : nil {
            (phase, date) = (.snooze, snooze)
        } else if let earlyAt, now < window.end, !earlySent, !endSent, catchUp || now <= earlyAt {
            (phase, date) = (.early, earlyAt)
        } else if atEnd, !endSent, catchUp || now <= window.end {
            (phase, date) = (.end, window.end)
        } else {
            return nil
        }

        guard date < limit, catchUp || now <= date else { return nil }
        let proposed = max(date, now)
        if let quietEnd = quietUntil(at: proposed, options: options, calendar: schedule.calendar) {
            if phase == .early && quietEnd >= window.end {
                let main = quietUntil(at: window.end, options: options, calendar: schedule.calendar) ?? window.end
                return atEnd && main < limit ? (.end, main) : nil
            }
            return quietEnd < limit ? (phase, quietEnd) : nil
        }
        return (phase, date)
    }

    fileprivate static func quietUntil(at now: Date, options: ReminderOptions, calendar: Calendar) -> Date? {
        let start = options.quietStart
        let end = options.quietEnd
        guard options.quietEnabled, start != end, (0..<1440).contains(start), (0..<1440).contains(end)
        else { return nil }
        let minute = calendar.component(.hour, from: now) * 60 + calendar.component(.minute, from: now)
        let quiet = start < end ? (start..<end).contains(minute) : minute >= start || minute < end
        guard quiet else { return nil }
        return calendar.nextDate(after: now, matching: DateComponents(hour: end / 60, minute: end % 60),
                                 matchingPolicy: .nextTime)
    }
}


/// Each reminder slot and workday may request a bounded refresh and follow-up.
public struct ReminderSyncGate: Sendable {
    private var attemptedSlots: Set<Date> = []
    private var followUpDay: WorkDay?
    private var day: WorkDay?

    public init() {}

    public mutating func beginSlot(_ date: Date, for day: WorkDay) -> Bool {
        if self.day != day {
            self.day = day
            attemptedSlots.removeAll()
        }
        return attemptedSlots.insert(date).inserted
    }

    public mutating func beginFollowUp(for day: WorkDay) -> Bool {
        guard followUpDay != day else { return false }
        followUpDay = day
        return true
    }
}

public enum AttendanceAlertMode: String, Codable, CaseIterable, Sendable {
    case notification, panel, persistent
}

public enum AttendanceReminderKind: String, Codable, CaseIterable, Sendable {
    case checkIn, checkOut
}

public struct AttendanceReminderKey: Codable, Hashable, Sendable {
    public let day: WorkDay
    public let timeZone: String
    public let shiftStart: Date
    public let shiftEnd: Date
    public let kind: AttendanceReminderKind
    public let scheduled: Date
}

public enum AttendanceReminderState: String, Codable, Sendable {
    case scheduled, verifying, unresolved, popupVisible, snoozed, verificationUnavailable
    case manuallyAcknowledged, providerVerified, dismissedForShift, expired
}

public enum ReminderPanelIssue: Equatable, Sendable {
    case unavailable, reconnect, offline, verifying, timeout
}

public enum ReminderPanelState: Equatable, Sendable {
    case missing(AttendanceReminderKind)
    case unavailable(ReminderPanelIssue)

    /// A missing punch can be stated only with timely, verified evidence for this shift.
    public init(key: AttendanceReminderKey, occurrence: Date, record: AttendanceRecord?, connected: Bool,
                freshnessMinutes: Int, now: Date, issue: ReminderPanelIssue) {
        if issue != .verifying, connected, let record, record.day == key.day, record.validation == .verified,
           (0...Double(freshnessMinutes) * 60).contains(now.timeIntervalSince(record.verifiedAt)),
           record.verifiedAt >= occurrence.addingTimeInterval(-60),
           key.kind == .checkIn ? record.checkIn == nil : record.checkIn != nil && !record.completed {
            self = .missing(key.kind)
        } else {
            self = .unavailable(issue)
        }
    }

    public func copy(vietnamese: Bool, early: Bool = false, today: Bool = true) -> (title: String, message: String) {
        func text(_ vi: String, _ en: String) -> String { vietnamese ? vi : en }
        switch self {
        case .missing(.checkIn):
            return (text("Bạn chưa chấm công VÀO", "You haven’t checked in"),
                    text(early ? "Base.vn chưa ghi nhận giờ VÀO của ca sắp tới."
                               : today ? "Đã đến giờ làm việc nhưng Base.vn chưa ghi nhận giờ VÀO hôm nay."
                                       : "Base.vn chưa ghi nhận giờ VÀO của ca này.",
                         early ? "Base.vn has no check-in for your upcoming shift."
                               : today ? "Your shift has started, but Base.vn has no check-in for today."
                                       : "Base.vn has no check-in for this shift."))
        case .missing(.checkOut):
            return (text("Bạn chưa chấm công RA", "You haven’t checked out"),
                    text(early ? "Sắp đến giờ tan ca. Base.vn chưa ghi nhận giờ RA."
                               : today ? "Đã đến giờ tan ca nhưng Base.vn chưa ghi nhận giờ RA hôm nay."
                                       : "Base.vn chưa ghi nhận giờ RA của ca này.",
                         early ? "Your shift is ending soon. Base.vn has no checkout yet."
                               : today ? "Your shift has ended, but Base.vn has no checkout for today."
                                       : "Base.vn has no checkout for this shift."))
        case .unavailable(.verifying):
            return (text("Đang xác minh chấm công", "Verifying attendance"),
                    text("Đang lấy dữ liệu mới nhất từ Base.vn.", "Getting the latest attendance from Base.vn."))
        case let .unavailable(issue):
            let message = switch issue {
            case .reconnect:
                text("Hãy kết nối lại Base.vn để kiểm tra giờ chấm công.", "Reconnect to Base.vn to verify your attendance.")
            case .offline:
                text("Không kết nối được với Base.vn. Hãy thử lại khi có mạng.",
                     "Base.vn is unreachable. Try again when you’re back online.")
            case .timeout:
                text("Base.vn chưa phản hồi. Bạn có thể thử lại hoặc hoãn nhắc.",
                     "Base.vn hasn’t responded. You can try again or snooze.")
            default:
                text("Chưa lấy được dữ liệu chấm công mới nhất. Hãy kết nối lại hoặc thử làm mới.",
                     "The latest attendance is unavailable. Reconnect or try refreshing.")
            }
            return (text("Chưa thể xác minh chấm công", "Attendance couldn’t be verified"), message)
        }
    }
}

public struct AttendanceReminderProgress: Codable, Equatable, Sendable {
    public var occurrence: Date?
    public var basis: Date?
    public var notification: UUID?
    public var snoozedUntil: Date?
    public var acknowledgedAt: Date?
    public var dismissedAt: Date?

    public init() {}

    public mutating func deliver(at occurrence: Date, basis: Date, id: UUID) {
        self.occurrence = occurrence
        self.basis = basis
        notification = id
        snoozedUntil = nil
    }

    public mutating func snooze(at actionTime: Date, minutes: Int) {
        snoozedUntil = actionTime.addingTimeInterval(Double(max(5, minutes)) * 60)
        notification = nil
    }

    public mutating func acknowledge(at actionTime: Date) {
        acknowledgedAt = actionTime
        notification = nil
        snoozedUntil = nil
    }

    public mutating func dismiss(at actionTime: Date) {
        dismissedAt = actionTime
        notification = nil
        snoozedUntil = nil
    }
}

public struct AttendanceReminderPlan: Sendable {
    public let key: AttendanceReminderKey
    public let state: AttendanceReminderState
    public let at: Date?
    public let basis: Date
    public let expires: Date
    public let isEarly: Bool

    public func verifying() -> Self {
        Self(key: key, state: .verifying, at: at, basis: basis, expires: expires, isEarly: isEarly)
    }
}

public enum AttendanceReminders {
    public static func keys(for day: WorkDay, schedule: Schedule, options: ReminderOptions) -> [AttendanceReminderKey] {
        guard options.enabled, !schedule.isDayOff(day), let shift = schedule.window(for: day) else { return [] }
        let calendar = schedule.calendar
        return AttendanceReminderKind.allCases.compactMap { kind in
            guard kind == .checkIn ? options.checkInEnabled != false : (options.atEndEnabled != false || options.earlyEnabled == true)
            else { return nil }
            let inherited = kind == .checkIn ? shift.start : shift.end
            let minute = kind == .checkIn ? options.checkInMinute : options.checkOutMinute
            let scheduled = minute.flatMap { (0..<1440).contains($0)
                ? calendar.date(bySettingHour: $0 / 60, minute: $0 % 60, second: 0, of: inherited)
                : nil
            } ?? inherited
            return AttendanceReminderKey(day: day, timeZone: calendar.timeZone.identifier, shiftStart: shift.start,
                                         shiftEnd: shift.end, kind: kind, scheduled: scheduled)
        }
    }

    public static func migrate(_ previous: ReminderLedger, schedule: Schedule,
                               options: ReminderOptions) -> [AttendanceReminderKey: AttendanceReminderProgress] {
        guard let day = previous.day,
              let key = keys(for: day, schedule: schedule, options: options).first(where: { $0.kind == .checkOut })
        else { return [:] }
        var progress = AttendanceReminderProgress()
        progress.snoozedUntil = previous.snoozeUntil
        if previous.dismissed == true { progress.dismissedAt = previous.lastSent ?? key.scheduled }
        progress.occurrence = previous.lastSent
        progress.basis = key.scheduled
        return [key: progress]
    }

    public static func plan(for key: AttendanceReminderKey, record: AttendanceRecord?, online: Bool,
                            options: ReminderOptions, schedule: Schedule, progress: AttendanceReminderProgress,
                            now: Date) -> AttendanceReminderPlan {
        let expires = key.kind == .checkIn ? key.shiftEnd
            : max(key.shiftEnd, key.scheduled).addingTimeInterval(ReminderPolicy.catchUpSeconds)
        func result(_ state: AttendanceReminderState, _ date: Date? = nil, basis: Date? = nil,
                    early: Bool = false) -> AttendanceReminderPlan {
            AttendanceReminderPlan(key: key, state: state, at: date, basis: basis ?? key.scheduled,
                                   expires: expires, isEarly: early)
        }

        let native = record.flatMap { $0.validation == .verified && $0.day == key.day
            && $0.verifiedAt <= now.addingTimeInterval(60) ? $0 : nil }
        if let native, key.kind == .checkIn ? native.checkIn != nil : native.completed {
            return result(.providerVerified)
        }
        if now >= expires || (options.quietEnabled && options.quietStart == options.quietEnd) {
            return result(.expired)
        }
        if progress.acknowledgedAt != nil { return result(.manuallyAcknowledged) }
        if progress.dismissedAt != nil { return result(.dismissedForShift) }

        var early = false
        var base = progress.snoozedUntil ?? progress.basis ?? key.scheduled
        if progress.snoozedUntil == nil, key.kind == .checkOut, options.earlyEnabled == true,
           schedule.reminderLead > 0, now < key.scheduled {
            let candidate = max(key.shiftStart, key.scheduled.addingTimeInterval(-Double(schedule.reminderLead) * 60))
            if candidate < key.scheduled, progress.occurrence.map({ $0 < candidate }) ?? true {
                base = candidate
                early = true
            }
        }
        if key.kind == .checkOut, options.atEndEnabled == false, !early, progress.snoozedUntil == nil {
            return result(progress.occurrence == nil ? .expired : .unresolved)
        }
        // A pre-shift reminder never consumes the main slot.
        if !early, progress.snoozedUntil == nil, base < key.scheduled { base = key.scheduled }

        let mode = options.effectivePresentation
        let seconds = Double(max(1, options.repeatMinutes ?? 5)) * 60
        var date = base
        if !early, mode == .persistent, now >= base {
            date = base.addingTimeInterval(floor(now.timeIntervalSince(base) / seconds) * seconds)
        }
        if let previous = progress.occurrence, progress.snoozedUntil == nil, previous >= date {
            if early { date = key.scheduled; early = false }
            else if mode == .persistent { date = date.addingTimeInterval(seconds) }
            else { return result(.unresolved) }
        }
        if let quietEnd = ReminderPolicy.quietUntil(at: max(now, date), options: options, calendar: schedule.calendar) {
            date = quietEnd
        }
        guard date < expires else { return result(.expired) }
        if date > now { return result(progress.snoozedUntil != nil ? .snoozed : .scheduled, date, basis: base, early: early) }

        let fresh = online && native.map {
            now.timeIntervalSince($0.verifiedAt) <= Double(schedule.freshnessMinutes) * 60
                && $0.verifiedAt >= date.addingTimeInterval(-60)
        } == true
        if fresh, key.kind == .checkOut, native?.checkIn == nil {
            // An empty verified day belongs to the check-in rule.
            return result(.expired)
        }
        return result(fresh ? .unresolved : .verificationUnavailable, date, basis: base, early: early)
    }
}
