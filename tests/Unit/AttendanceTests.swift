import Foundation
import GuardCore
import Testing

struct AttendanceTests {
    private let schedule = Schedule()

    private func date(_ day: String, _ hour: Int, _ minute: Int = 0) throws -> Date {
        let calendar = schedule.calendar
        let start = try #require(WorkDay(rawValue: day)?.start(in: calendar))
        return try #require(calendar.date(bySettingHour: hour, minute: minute, second: 0, of: start))
    }

    private func record(_ day: String = "2015-11-19", in checkIn: Date?, out: Date? = nil,
                        verified: Date) throws -> AttendanceRecord {
        let key = try #require(WorkDay(rawValue: day))
        let punches = checkIn == nil && out == nil ? [] : [Punch(checkIn: checkIn, checkOut: out)]
        return AttendanceRecord(day: key, punches: punches, verifiedAt: verified)
    }

    @Test func testWorkingMissingAndCompleted() throws {
        let checkIn = try date("2015-11-19", 8, 17)
        for (hour, minute, expected) in [
            (7, 35, AttendanceStatus.working), (17, 45, .working), (18, 0, .missingCheckout)
        ] {
            let now = try date("2015-11-19", hour, minute)
            let row = try record(in: checkIn, verified: now)
            let evaluation = AttendanceEngine.evaluate(now: now, schedule: schedule, records: [row.day: row])
            #expect(evaluation.status == expected)
        }
        let end = try date("2015-11-19", 18, 8)
        let completed = try record(in: checkIn, out: end, verified: end)
        #expect(AttendanceEngine.evaluate(now: end, schedule: schedule, records: [completed.day: completed]).status == .completed)

        let multiple = AttendanceRecord(day: completed.day, punches: [
            Punch(checkIn: checkIn, checkOut: end.addingTimeInterval(-7200)),
            Punch(checkIn: end.addingTimeInterval(-3600), checkOut: nil)
        ], verifiedAt: end)
        #expect(AttendanceEngine.evaluate(now: end, schedule: schedule, records: [multiple.day: multiple]).status == .missingCheckout)
    }

    @Test func testHolidayWithoutAndWithCheckIn() throws {
        var holiday = schedule
        let now = try date("2015-11-19", 18)
        let empty = try record(in: nil, verified: now)
        holiday.holidays.insert(empty.day)
        #expect(AttendanceEngine.evaluate(now: now, schedule: holiday, records: [empty.day: empty]).status == .dayOff)
        #expect(AttendanceEngine.evaluate(now: now, schedule: holiday, records: [:]).status == .unknown)
        let checkedIn = try record(in: date("2015-11-19", 8), verified: now)
        #expect(AttendanceEngine.evaluate(now: now, schedule: holiday, records: [checkedIn.day: checkedIn]).status == .missingCheckout)
        holiday.overrides[empty.day] = ShiftOverride(start: 8 * 60, end: 19 * 60, overnight: false)
        #expect(AttendanceEngine.evaluate(now: now, schedule: holiday, records: [checkedIn.day: checkedIn]).status == .working)
    }

    @Test func testEveningPersonalUseAndCachedVerificationReminder() throws {
        let now = try date("2015-11-19", 19)
        let empty = try record(in: nil, verified: now)
        let personal = AttendanceEngine.evaluate(now: now, schedule: schedule, records: [empty.day: empty])
        #expect(personal.status == .noCheckIn)
        let stale = try record(in: date("2015-11-19", 8), verified: date("2015-11-19", 12))
        let cached = AttendanceEngine.evaluate(now: now, schedule: schedule, records: [stale.day: stale])
        #expect(cached.status == .unknown)
        #expect(cached.stale)
        let lost = AttendanceEngine.evaluate(now: now, schedule: schedule, records: [stale.day: stale], issue: .sessionExpired)
        #expect(lost.status == .unknown)
    }

    @Test func testPreThresholdObservationDoesNotBecomeMissing() throws {
        let now = try date("2015-11-19", 18)
        let row = try record(in: date("2015-11-19", 8), verified: now.addingTimeInterval(-1))
        let records = [row.day: row]
        let result = AttendanceEngine.evaluate(now: now, schedule: schedule, records: records)
        #expect(result.status == .unknown)
        #expect(!result.stale)
        #expect(AttendanceEngine.incompleteDays(records: records, schedule: schedule, now: now).isEmpty)
    }

    @Test func testHeartbeatAndEvidenceExpireIndependently() throws {
        let observed = try date("2015-11-19", 18)
        let row = try record(in: date("2015-11-19", 8), verified: observed)
        var snapshot = SyncSnapshot()
        snapshot.records[row.day] = row
        snapshot.lastContact = observed

        let beforeDisconnect = observed.addingTimeInterval(99)
        let disconnected = observed.addingTimeInterval(100)
        #expect(snapshot.evaluate(at: beforeDisconnect, schedule: schedule).status == .missingCheckout)
        let offline = snapshot.evaluate(at: disconnected, schedule: schedule)
        #expect(!snapshot.isConnected(at: disconnected))
        #expect(offline.status == .unknown)
        #expect(!offline.stale)
        var policy = TerminationPolicy()
        #expect(policy.decide(.shutdown, enabled: true, evidence: .unavailable, now: disconnected) == .unavailable)

        let freshnessBoundary = observed.addingTimeInterval(900)
        snapshot.lastContact = freshnessBoundary
        #expect(snapshot.evaluate(at: freshnessBoundary, schedule: schedule).status == .missingCheckout)
        let aged = snapshot.evaluate(at: freshnessBoundary.addingTimeInterval(1), schedule: schedule)
        #expect(aged.status == .unknown)
        #expect(aged.stale)
    }

    @Test func testDayOffRequiresRecentEmptyEvidence() throws {
        let saturday = "2015-11-21"
        let observed = try date(saturday, 18)
        let empty = try record(saturday, in: nil, verified: observed)
        let records = [empty.day: empty]
        let verified = AttendanceEngine.evaluate(now: observed, schedule: schedule, records: records)
        #expect(verified.status == .dayOff)
        let aged = AttendanceEngine.evaluate(now: observed.addingTimeInterval(901), schedule: schedule, records: records)
        #expect(aged.status == .unknown)
        let offline = AttendanceEngine.evaluate(now: observed, schedule: schedule, records: records, issue: .pageUnavailable)
        #expect(offline.status == .unknown)
    }

    @Test func testPreviousMissingDayIsHistoryOnly() throws {
        let row = try record("2015-11-18", in: date("2015-11-18", 8, 49), verified: date("2015-11-18", 18))
        let now = try date("2015-11-19", 8)
        #expect(AttendanceEngine.incompleteDays(records: [row.day: row], schedule: schedule, now: now) == [row.day])
        #expect(AttendanceEngine.evaluate(now: now, schedule: schedule, records: [row.day: row]).status == .unknown)
    }

    @Test func testCalendarSnapshotKeepsPreviousMissingDayAndCurrentShiftSeparate() throws {
        let now = try date("2015-11-19", 12)
        let repository = JSONAttendanceRepository(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: repository.directory) }
        let rows: [[String: Any]] = [
            ["day": "2015-11-17", "punches": [["inMinute": 515, "outMinute": 1046]]],
            ["day": "2015-11-18", "punches": [["inMinute": 529]]],
            ["day": "2015-11-19", "punches": [["inMinute": 497]]],
            ["day": "2015-11-20", "punches": []]
        ]
        let payload = try JSONSerialization.data(withJSONObject: [
            "kind": "snapshot", "version": 1, "provider": "base.vn",
            "observedAt": now.timeIntervalSince1970, "rows": rows
        ])
        #expect(NativeBridge.reply(to: payload, repository: repository, now: now).ok)
        let snapshot = try repository.load()
        let dashboard = snapshot.evaluate(at: now, schedule: schedule)
        #expect(dashboard.status == .working)
        #expect(dashboard.record?.checkIn == (try date("2015-11-19", 8, 17)))
        #expect(dashboard.record?.checkOut == nil)
        #expect(AttendanceEngine.incompleteDays(records: snapshot.records, schedule: schedule, now: now)
            .map(\.rawValue) == ["2015-11-18"])
        #expect(snapshot.records[try #require(WorkDay(rawValue: "2015-11-20"))]?.punches.isEmpty == true)
    }

    @Test func testOvernightAtYearBoundary() throws {
        var night = schedule
        night.shift = ShiftOverride(start: 22 * 60, end: 6 * 60, overnight: true)
        let checkIn = try date("2026-12-31", 22)
        let now = try date("2027-01-01", 5, 50)
        let row = try record("2026-12-31", in: checkIn, verified: now)
        let during = AttendanceEngine.evaluate(now: now, schedule: night, records: [row.day: row])
        #expect(during.day == row.day)
        #expect(during.status == .working)
        let later = try date("2027-01-01", 6, 1)
        #expect(AttendanceEngine.evaluate(now: later, schedule: night, records: [row.day: row]).status == .unknown)
        let verified = try record("2026-12-31", in: checkIn, verified: later)
        #expect(AttendanceEngine.evaluate(now: later, schedule: night, records: [row.day: verified]).status == .missingCheckout)
        let checkout = try record("2026-12-31", in: checkIn, out: later, verified: later)
        #expect(AttendanceEngine.evaluate(now: later, schedule: night, records: [row.day: checkout]).status == .completed)
        let nextNight = try date("2027-01-01", 22)
        #expect(AttendanceEngine.evaluate(now: nextNight, schedule: night, records: [row.day: row]).day != row.day)
        #expect(WorkDay(rawValue: "2026-02-29") == nil)
        #expect(WorkDay(rawValue: "2028-02-29") != nil)
    }

    @Test func testSessionWarningAndOverrideNeverApplyToOrdinaryQuit() {
        let now = Date(timeIntervalSince1970: 42)
        var policy = TerminationPolicy()
        #expect(policy.decide(.shutdown, enabled: true, evidence: .clear, now: now) == .allow)
        #expect(policy.decide(.shutdown, enabled: true, evidence: .unavailable, now: now) == .unavailable)
        #expect(policy.decide(.shutdown, enabled: false, evidence: .verifiedOpen, now: now) == .allow)
        #expect(policy.decide(.restart, enabled: true, evidence: .verifiedOpen, now: now) == .warn)
        #expect(policy.decide(.logout, enabled: true, evidence: .verifiedOpen, now: now) == .warn)
        #expect(policy.decide(.unclassified, enabled: true, evidence: .verifiedOpen, now: now) == .unavailable)
        #expect(TerminationPolicy.warningSeconds == 12)
        policy.arm(at: now)
        #expect(policy.decide(.appQuit, enabled: true, evidence: .verifiedOpen, now: now) == .allow)
        #expect(policy.decide(.shutdown, enabled: true, evidence: .verifiedOpen, now: now) == .consumeException)
        #expect(policy.decide(.shutdown, enabled: true, evidence: .verifiedOpen, now: now) == .warn)
        policy.arm(at: now)
        #expect(policy.decide(.shutdown, enabled: true, evidence: .verifiedOpen,
                              now: now.addingTimeInterval(120)) == .warn)
    }

    @Test func testGuardUsesFreshOpenShiftBeforeAndAfterEndAndIgnoresHistoricalOpenShifts() throws {
        var policy = TerminationPolicy()
        for hour in [12, 18, 19] {
            let now = try date("2015-11-19", hour)
            let open = try openShift(at: now)
            let evidence = TerminationPolicy.evidence(for: open, schedule: schedule, now: now, providerAvailable: true)
            #expect(policy.decide(.shutdown, enabled: true, evidence: evidence, now: now) == .warn)
            #expect(policy.decide(.restart, enabled: true, evidence: evidence, now: now) == .warn)
        }
        let before = try date("2015-11-19", 17, 55)
        let after = try date("2015-11-19", 18)
        let open = try openShift(at: after, verified: before)
        #expect(open.status == .unknown)
        #expect(TerminationPolicy.evidence(for: open, schedule: schedule, now: after, providerAvailable: true) == .verifiedOpen)
        #expect(TerminationPolicy.evidence(for: open, schedule: schedule, now: after, providerAvailable: false) == .unavailable)
        let stale = try openShift(at: after, verified: date("2015-11-19", 12))
        #expect(TerminationPolicy.evidence(for: stale, schedule: schedule, now: after, providerAvailable: true) == .unavailable)
        let yesterday = try record("2015-11-18", in: date("2015-11-18", 8), verified: after)
        let current = try record(in: nil, verified: after)
        let off = AttendanceEngine.evaluate(now: after, schedule: schedule, records: [yesterday.day: yesterday, current.day: current])
        #expect(TerminationPolicy.evidence(for: off, schedule: schedule, now: after, providerAvailable: true) == .clear)

        var overnight = schedule
        overnight.shift = ShiftOverride(start: 22 * 60, end: 6 * 60, overnight: true)
        let crossing = try date("2015-11-20", 5, 55)
        let checkedIn = try record(in: date("2015-11-19", 22), verified: crossing)
        let active = AttendanceEngine.evaluate(now: crossing, schedule: overnight, records: [checkedIn.day: checkedIn])
        #expect(TerminationPolicy.evidence(for: active, schedule: overnight, now: crossing, providerAvailable: true) == .verifiedOpen)
        let ended = crossing.addingTimeInterval(10 * 60)
        let historical = AttendanceEngine.evaluate(now: ended, schedule: overnight, records: [checkedIn.day: checkedIn])
        #expect(TerminationPolicy.evidence(for: historical, schedule: overnight, now: ended, providerAvailable: true) == .clear)
    }

    @Test func testLoginRegistrationAndDisabledState() {
        var called: [String] = []
        func update(_ state: LoginRegistration, _ enabled: Bool) {
            state.update(enabled: enabled, register: { called.append("register") },
                         unregister: { called.append("unregister") })
        }
        update(.disabled, false)
        update(.disabled, true)
        update(.requiresApproval, true)
        update(.requiresApproval, false)
        update(.enabled, false)
        update(.unavailable, false)
        #expect(called == ["register", "unregister", "unregister"])
    }

    private func openShift(at now: Date, verified: Date? = nil) throws -> AttendanceEvaluation {
        let row = try record(in: date("2015-11-19", 8, 17), verified: verified ?? now)
        return AttendanceEngine.evaluate(now: now, schedule: schedule, records: [row.day: row])
    }

    @Test func testEarlyAndEndRemindersCoalesceWhenCloseTogether() throws {
        let early = try date("2015-11-19", 17, 55)
        let end = try date("2015-11-19", 18)
        var options = ReminderOptions()
        var ledger = ReminderLedger()
        let result = try openShift(at: early)
        func plan(_ now: Date) -> ReminderPlan {
            ReminderPolicy.plan(for: result, schedule: schedule, options: options, ledger: ledger,
                                now: now, providerAvailable: true, canNotify: true)
        }
        #expect(plan(early).due == nil)
        #expect(plan(early).nextCheck == end)
        options.earlyEnabled = true
        #expect(plan(early).due == .early)
        ledger.reserve(.early, for: result.day, at: early, id: UUID())
        #expect(plan(early).nextCheck == nil)
        #expect(plan(end).due == nil)
        #expect(plan(end.addingTimeInterval(5 * 60)).due == nil)
        ledger = ReminderLedger()
        #expect(plan(end).due == .end) // Wake or no evidence at the earlier slot.
        ledger.reserve(.early, for: result.day, at: end.addingTimeInterval(-15 * 60), id: UUID())
        #expect(plan(end).due == .end)
        options.earlyEnabled = false
        ledger = ReminderLedger()
        #expect(plan(end).due == .end)
        options.atEndEnabled = false
        #expect(plan(end).due == nil)
    }

    @Test func testPermissionAndCompletedOrUnavailableEvidence() throws {
        let end = try date("2015-11-19", 18)
        let fresh = try openShift(at: end)
        let stale = try openShift(at: end, verified: date("2015-11-19", 12))
        let completed = try record(in: date("2015-11-19", 8), out: end, verified: end)
        let evaluated = AttendanceEngine.evaluate(now: end, schedule: schedule, records: [completed.day: completed])
        func due(_ result: AttendanceEvaluation, available: Bool = true, authorized: Bool = true) -> ReminderPhase? {
            ReminderPolicy.plan(for: result, schedule: schedule, options: ReminderOptions(), ledger: ReminderLedger(),
                                now: end, providerAvailable: available, canNotify: authorized).due
        }
        #expect(due(fresh) == .end)
        #expect(due(fresh, authorized: false) == nil)
        #expect(due(fresh, available: false) == nil)
        #expect(due(evaluated) == nil)
        #expect(stale.status == .unknown)
        #expect(stale.stale)
        #expect(due(stale) == .end)
    }

    @Test func testSnoozeSurvivesRestartAndCheckoutCancelsPendingReminder() throws {
        let early = try date("2015-11-19", 17, 55)
        let result = try openShift(at: early)
        let id = UUID()
        let options = ReminderOptions()
        var ledger = ReminderLedger()
        ledger.reserve(.early, for: result.day, at: early, id: id)
        let staleAction = ledger.apply(.snooze, id: UUID(), at: early, options: options)
        let applied = ledger.apply(.snooze, id: id, at: early, options: options)
        #expect(!staleAction)
        #expect(applied)
        let snooze = early.addingTimeInterval(30 * 60)
        #expect(ledger.snoozeUntil == snooze)
        ledger = try JSONDecoder().decode(ReminderLedger.self, from: JSONEncoder().encode(ledger))
        func due(at now: Date, for result: AttendanceEvaluation) -> ReminderPlan {
            ReminderPolicy.plan(for: result, schedule: schedule, options: options, ledger: ledger,
                                now: now, providerAvailable: true, canNotify: true)
        }
        #expect(due(at: early.addingTimeInterval(5 * 60), for: result).nextCheck == snooze)
        let row = try record(in: date("2015-11-19", 8), out: snooze, verified: snooze)
        let checkedOut = AttendanceEngine.evaluate(now: snooze, schedule: schedule, records: [row.day: row])
        #expect(due(at: snooze, for: checkedOut).due == nil)
        #expect(due(at: snooze, for: result).due == .snooze)
        ledger.reserve(.snooze, for: result.day, at: snooze, id: UUID())
        #expect(due(at: snooze, for: result).due == nil)
        ledger.clearPending()
        #expect(ledger.snoozeUntil == nil && ledger.notificationID == nil)
    }

    @Test func testEndReminderSnoozesUntil1830AndHonorsTheShiftLimit() throws {
        let end = try date("2015-11-19", 18)
        let halfPast = try date("2015-11-19", 18, 30)
        let result = try openShift(at: end)
        var options = ReminderOptions()
        options.dailyLimit = 2
        var ledger = ReminderLedger()
        let id = UUID()
        ledger.reserve(.end, for: result.day, at: end, id: id)
        let snoozed = ledger.apply(.snooze, id: id, at: end, options: options)
        #expect(snoozed)
        func plan(at now: Date) -> ReminderPlan {
            ReminderPolicy.plan(for: result, schedule: schedule, options: options, ledger: ledger,
                                now: now, providerAvailable: true, canNotify: true)
        }
        #expect(plan(at: end.addingTimeInterval(5 * 60)).nextCheck == halfPast)
        #expect(plan(at: halfPast).due == .snooze)
        let lastID = UUID()
        ledger.reserve(.snooze, for: result.day, at: halfPast, id: lastID)
        _ = ledger.apply(.snooze, id: lastID, at: halfPast, options: options)
        #expect(plan(at: halfPast.addingTimeInterval(30 * 60)).due == nil)
    }

    @Test func testDashboardSnoozeAt1815UsesAnAbsoluteDeadlineAndDoesNotAffectGuard() throws {
        let now = try date("2015-11-19", 18, 15)
        let deadline = try date("2015-11-19", 18, 45)
        let end = try date("2015-11-19", 18)
        let result = try openShift(at: now)
        let options = ReminderOptions()
        var ledger = ReminderLedger()
        ledger.reserve(.end, for: result.day, at: end, id: UUID())
        func canSnooze() -> Bool {
            ReminderPolicy.canSnooze(for: result, schedule: schedule, options: options, ledger: ledger, now: now)
        }
        #expect(canSnooze())
        ledger.snooze(for: result.day, at: now, options: options)
        #expect(!canSnooze())
        ledger = try JSONDecoder().decode(ReminderLedger.self, from: JSONEncoder().encode(ledger))
        #expect(ledger.snoozeUntil == deadline)
        #expect(ReminderPolicy.preview(schedule: schedule, options: options, ledger: ledger, now: now) == deadline)
        #expect(ReminderPolicy.plan(for: result, schedule: schedule, options: options, ledger: ledger,
                                   now: deadline, providerAvailable: true, canNotify: true).due == .snooze)
        var guardPolicy = TerminationPolicy()
        let evidence = TerminationPolicy.evidence(for: result, schedule: schedule, now: now, providerAvailable: true)
        #expect(guardPolicy.decide(.shutdown, enabled: true, evidence: evidence, now: now) == .warn)
    }

    @Test func testNextReminderPreviewReactsToSettingsAndSkipsNonWorkingDays() throws {
        let thursday = try date("2015-11-19", 12)
        let friday = try date("2015-11-20", 18)
        let monday = try date("2015-11-23", 18)
        var options = ReminderOptions()
        var schedule = Schedule()
        #expect(schedule.shift.start == 8 * 60 + 30)
        func preview(at now: Date) -> Date? {
            ReminderPolicy.preview(schedule: schedule, options: options, ledger: ReminderLedger(), now: now)
        }
        let end = try date("2015-11-19", 18)
        #expect(preview(at: thursday) == end)
        options.earlyEnabled = true
        #expect(preview(at: thursday) == end.addingTimeInterval(-5 * 60))
        options.earlyEnabled = false
        schedule.holidays.insert(WorkDay(thursday, in: schedule.calendar))
        #expect(preview(at: thursday) == friday)
        #expect(preview(at: friday.addingTimeInterval(60)) == monday)
        options.enabled = false
        #expect(preview(at: thursday) == nil)
        schedule.shift.start = 8 * 60
        options.earlyEnabled = true
        options.atEndEnabled = false
        options.interval = 45
        let saved = try JSONEncoder().encode(schedule)
        let restored = try JSONDecoder().decode(Schedule.self, from: saved)
        #expect(restored == schedule)
        #expect(restored.shift.start == 8 * 60)
        let restoredOptions = try JSONDecoder().decode(ReminderOptions.self, from: JSONEncoder().encode(options))
        #expect(restoredOptions == options)
    }

    @Test func testLegacyReminderPreferencesDecodeAndDoNotRepeatAnExistingEndReminder() throws {
        let oldOptions = Data(#"{"enabled":true,"interval":15,"dailyLimit":4,"quietEnabled":false,"quietStart":1320,"quietEnd":420}"#.utf8)
        let options = try JSONDecoder().decode(ReminderOptions.self, from: oldOptions)
        #expect(options.interval == 15)
        #expect(options.earlyEnabled == nil)
        #expect(options.atEndEnabled == nil)
        let end = try date("2015-11-19", 18)
        let result = try openShift(at: end)
        let data = try JSONEncoder().encode(["lastSent": end.timeIntervalSinceReferenceDate])
        var fields = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        fields["day"] = result.day.rawValue
        fields["count"] = 1
        let ledger = try JSONDecoder().decode(ReminderLedger.self, from: JSONSerialization.data(withJSONObject: fields))
        #expect(ReminderPolicy.plan(for: result, schedule: schedule, options: options, ledger: ledger,
                                   now: end, providerAvailable: true, canNotify: true).due == nil)
    }

    @Test func testWakeAfterEndCatchesUpOnceAndDismissAppliesOnlyToTheShift() throws {
        let wake = try date("2015-11-19", 19)
        let result = try openShift(at: wake, verified: date("2015-11-19", 17, 50))
        var options = ReminderOptions()
        options.earlyEnabled = true
        var ledger = ReminderLedger()
        func plan(_ result: AttendanceEvaluation, now: Date) -> ReminderPhase? {
            ReminderPolicy.plan(for: result, schedule: schedule, options: options, ledger: ledger,
                                now: now, providerAvailable: true, canNotify: true).due
        }
        #expect(plan(result, now: wake) == .end)
        let id = UUID()
        ledger.reserve(.end, for: result.day, at: wake, id: id)
        #expect(plan(result, now: wake) == nil)
        let dismissed = ledger.apply(.dismiss, id: id, at: wake, options: options)
        #expect(dismissed)
        let nextEnd = try date("2015-11-20", 18)
        let next = try record("2015-11-20", in: date("2015-11-20", 8), verified: nextEnd)
        let records = [result.day: try #require(result.record), next.day: next]
        let nextShift = AttendanceEngine.evaluate(now: nextEnd, schedule: schedule, records: records)
        #expect(plan(nextShift, now: nextEnd) == .end)
    }

    @Test func testQuietHoursAndDaysOff() throws {
        let end = try date("2015-11-19", 18)
        var options = ReminderOptions()
        options.quietEnabled = true
        options.quietStart = 17 * 60
        options.quietEnd = 19 * 60
        var holidays = schedule
        let result = try openShift(at: end)
        holidays.holidays.insert(result.day)
        func plan(_ result: AttendanceEvaluation, in schedule: Schedule, at now: Date) -> ReminderPlan {
            ReminderPolicy.plan(for: result, schedule: schedule, options: options, ledger: ReminderLedger(),
                                now: now, providerAvailable: true, canNotify: true)
        }
        #expect(plan(result, in: schedule, at: end).nextCheck == end.addingTimeInterval(60 * 60))
        options.quietStart = options.quietEnd
        #expect(plan(result, in: schedule, at: end).nextCheck == nil)
        options.quietEnabled = false
        #expect(plan(result, in: holidays, at: end).due == nil)
        let saturday = try date("2015-11-21", 18)
        let row = try record("2015-11-21", in: date("2015-11-21", 8), verified: saturday)
        let weekend = AttendanceEngine.evaluate(now: saturday, schedule: schedule, records: [row.day: row])
        #expect(plan(weekend, in: schedule, at: saturday).nextCheck == nil)
    }

    @Test func testOvernightAndTimeZoneChangesRecalculateAbsoluteDeadline() throws {
        var night = schedule
        night.shift = ShiftOverride(start: 22 * 60, end: 6 * 60, overnight: true)
        let before = try date("2015-11-20", 5, 50)
        let row = try record(in: date("2015-11-19", 22), verified: before)
        let evaluation = AttendanceEngine.evaluate(now: before, schedule: night, records: [row.day: row])
        #expect(evaluation.day == row.day)
        func next(_ schedule: Schedule) -> Date? {
            ReminderPolicy.plan(for: evaluation, schedule: schedule, options: ReminderOptions(), ledger: ReminderLedger(),
                                now: before, providerAvailable: true, canNotify: true).nextCheck
        }
        #expect(next(night) == before.addingTimeInterval(10 * 60))
        night.timeZone = "Etc/UTC"
        #expect(next(night) == before.addingTimeInterval(7 * 3600 + 10 * 60))
    }

    @Test func unavailableEvidenceRequestsVerificationWithoutClaimingAnOpenShift() throws {
        let end = try date("2015-11-19", 18)
        let prior = try record("2015-11-18", in: date("2015-11-18", 8), verified: date("2015-11-18", 18))
        let result = AttendanceEngine.evaluate(now: end, schedule: schedule, records: [prior.day: prior])
        #expect(result.record == nil)
        #expect(ReminderPolicy.evidence(for: result, providerAvailable: false) == .unverified)
        let plan = ReminderPolicy.plan(for: result, schedule: schedule, options: ReminderOptions(),
                                       ledger: ReminderLedger(), now: end.addingTimeInterval(9),
                                       providerAvailable: false, canNotify: true, allowVerification: true)
        #expect(plan.due == .end)
        #expect(plan.scheduledAt == end)
        let denied = ReminderPolicy.plan(for: result, schedule: schedule, options: ReminderOptions(),
                                         ledger: ReminderLedger(), now: end, providerAvailable: false,
                                         canNotify: false, allowVerification: true)
        #expect(denied.due == nil)
    }

    @Test func reminderRefreshIsDeduplicatedPerSlotWithOneFollowUpPerShift() throws {
        let end = try date("2015-11-19", 18)
        let snoozeTime = try date("2015-11-19", 18, 15)
        let resumed = try date("2015-11-19", 18, 45)
        let result = try openShift(at: end)
        var gate = ReminderSyncGate()
        let started = gate.beginSlot(end, for: result.day)
        let duplicate = gate.beginSlot(end, for: result.day)
        #expect(started && !duplicate)
        var ledger = ReminderLedger()
        let identifier = UUID()
        ledger.reserve(.end, for: result.day, at: end, id: identifier)
        let snoozed = ledger.apply(.snooze, id: identifier, at: snoozeTime, options: ReminderOptions())
        #expect(snoozed)
        #expect(ledger.snoozeUntil == resumed)
        let retry = gate.beginSlot(resumed, for: result.day)
        let followUp = gate.beginFollowUp(for: result.day)
        let repeatedFollowUp = gate.beginFollowUp(for: result.day)
        #expect(retry && followUp && !repeatedFollowUp)
    }

}

struct ReminderEngine2Tests {
    private let schedule = Schedule()
    private let options = ReminderOptions()

    private func date(_ hour: Int, _ minute: Int = 0) -> Date {
        date("2025-12-08", hour, minute)
    }

    private func date(_ day: String, _ hour: Int, _ minute: Int = 0) -> Date {
        var calendar = schedule.calendar
        calendar.locale = Locale(identifier: "en_US_POSIX")
        let start = WorkDay(rawValue: day)!.start(in: calendar)!
        return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: start)!
    }

    private func key(_ kind: AttendanceReminderKind, schedule: Schedule? = nil,
                     options: ReminderOptions? = nil, day: String = "2025-12-08") -> AttendanceReminderKey {
        AttendanceReminders.keys(for: WorkDay(rawValue: day)!, schedule: schedule ?? self.schedule,
                                 options: options ?? self.options).first { $0.kind == kind }!
    }

    private func plan(_ key: AttendanceReminderKey, at now: Date, row: AttendanceRecord? = nil,
                      online: Bool = true, progress: AttendanceReminderProgress = .init(),
                      options: ReminderOptions? = nil) -> AttendanceReminderPlan {
        AttendanceReminders.plan(for: key, record: row, online: online, options: options ?? self.options,
                                 schedule: schedule, progress: progress, now: now)
    }

    @Test(arguments: [
        ("{}", AttendanceAlertMode.persistent),
        (#"{"persistentPanel":false}"#, .notification),
        (#"{"persistentPanel":true}"#, .persistent),
        (#"{"presentation":"panel"}"#, .panel),
        (#"{"persistentPanel":false,"presentation":"persistent"}"#, .persistent),
        (#"{"persistentPanel":true,"presentation":"notification"}"#, .notification)
    ])
    func reminderPresentationPreservesSavedChoices(fields: (String, AttendanceAlertMode)) throws {
        var fixture = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(ReminderOptions())) as? [String: Any])
        let overrides = try #require(JSONSerialization.jsonObject(with: Data(fields.0.utf8)) as? [String: Any])
        fixture.merge(overrides) { _, new in new }
        fixture["interval"] = 15
        let decoded = try JSONDecoder().decode(ReminderOptions.self, from: JSONSerialization.data(withJSONObject: fixture))
        #expect(decoded.effectivePresentation == fields.1)
        #expect(decoded.persistentPanel == overrides["persistentPanel"] as? Bool)
        #expect(decoded.interval == 15)
        let restored = try JSONDecoder().decode(ReminderOptions.self, from: JSONEncoder().encode(decoded))
        #expect(restored == decoded)

        let checkOut = key(.checkOut, options: restored)
        var progress = AttendanceReminderProgress()
        progress.deliver(at: date(18), basis: date(18), id: UUID())
        #expect(plan(checkOut, at: date(18), progress: progress, options: restored).at
                == (fields.1 == .persistent ? date(18, 5) : nil))
        progress.snooze(at: date(18, 15), minutes: restored.interval)
        #expect(plan(checkOut, at: date(18, 20), progress: progress, options: restored).at == date(18, 30))
    }

    @Test func checkInSuppressesForAnExistingPunchAndRepeatsForVerifiedEmptyDay() {
        let key = key(.checkIn)
        let start = date(8, 30)
        #expect(key.scheduled == start)
        let checkedIn = AttendanceRecord(day: key.day, punches: [Punch(checkIn: date(7, 56), checkOut: nil)],
                                         verifiedAt: date(7, 56))
        #expect(plan(key, at: start, row: checkedIn).state == .providerVerified)
        let empty = AttendanceRecord(day: key.day, punches: [], verifiedAt: start)
        let initial = plan(key, at: start, row: empty)
        #expect(initial.state == .unresolved && initial.at == start)
        #expect(plan(key, at: start, row: empty, online: false).state == .verificationUnavailable)
        let stale = AttendanceRecord(day: key.day, punches: [], verifiedAt: date(7))
        #expect(plan(key, at: start, row: stale).state == .verificationUnavailable)
        var progress = AttendanceReminderProgress()
        progress.deliver(at: start, basis: initial.basis, id: UUID())
        #expect(plan(key, at: start, row: empty, progress: progress).at == date(8, 35))
        #expect(plan(key, at: date(8, 35), progress: progress).at == date(8, 35))
    }

    @Test func checkoutUsesExactMainSlotEvenAfterEarlyAndDismissedReminderIsScoped() {
        var options = options
        options.earlyEnabled = true
        let out = key(.checkOut, options: options)
        let early = date(17, 55)
        let end = date(18)
        #expect(out.scheduled == end)
        #expect(plan(out, at: early, options: options).isEarly)
        var progress = AttendanceReminderProgress()
        progress.deliver(at: early, basis: early, id: UUID())
        let open = AttendanceRecord(day: out.day, punches: [Punch(checkIn: date(8), checkOut: nil)], verifiedAt: end)
        let main = plan(out, at: end, row: open, progress: progress, options: options)
        #expect(main.at == end && !main.isEarly && main.state == .unresolved)
        progress.deliver(at: end, basis: main.basis, id: UUID())
        #expect(plan(out, at: end, row: open, progress: progress, options: options).at == date(18, 5))
        #expect(plan(out, at: date(18, 5), progress: progress, options: options).state == .verificationUnavailable)
        progress.dismiss(at: date(18, 5))
        #expect(plan(out, at: date(18, 10), row: open, progress: progress).state == .dismissedForShift)
        #expect(plan(key(.checkIn), at: date(8, 30)).state == .verificationUnavailable)
        let empty = AttendanceRecord(day: out.day, punches: [], verifiedAt: end)
        #expect(plan(out, at: end, row: empty).at == nil)
    }

    @Test func snoozeSurvivesRelaunchAndAcknowledgementDoesNotVerify() throws {
        let out = key(.checkOut)
        let end = date(18)
        var progress = AttendanceReminderProgress()
        progress.deliver(at: end, basis: end, id: UUID())
        progress.snooze(at: date(18, 15), minutes: 30)
        let restored = try JSONDecoder().decode(AttendanceReminderProgress.self, from: JSONEncoder().encode(progress))
        #expect(plan(out, at: date(18, 20), progress: restored).at == date(18, 45))
        #expect(plan(out, at: date(18, 45), online: false, progress: restored).state == .verificationUnavailable)
        progress.acknowledge(at: date(18, 45))
        #expect(plan(out, at: date(18, 50), progress: progress).state == .manuallyAcknowledged)
        #expect(progress.acknowledgedAt == date(18, 45))
        let closed = AttendanceRecord(day: out.day, punches: [Punch(checkIn: date(8), checkOut: end)], verifiedAt: end)
        #expect(plan(out, at: date(18, 50), row: closed, progress: progress).state == .providerVerified)
        #expect(plan(out, at: end, row: closed).at == nil)
    }

    @Test func wakeCoalescesMissedSlotsAndKeepsIntentionalTimes() throws {
        var options = options
        options.checkOutMinute = 18 * 60 + 22
        options.interval = 15
        let out = key(.checkOut, options: options)
        let wake = date(18, 43)
        let missed = plan(out, at: wake, options: options)
        #expect(out.scheduled == date(18, 22))
        #expect(missed.at == date(18, 42))
        var progress = AttendanceReminderProgress()
        progress.deliver(at: missed.at!, basis: missed.basis, id: UUID())
        #expect(plan(out, at: wake, progress: progress, options: options).at == date(18, 47))
        var old = ReminderLedger()
        old.snooze(for: out.day, at: date(18, 30), options: options)
        let migrated = AttendanceReminders.migrate(old, schedule: schedule, options: options)
        #expect(migrated[out]?.snoozedUntil == date(18, 45))
        let decoded = try JSONDecoder().decode(ReminderOptions.self, from: JSONEncoder().encode(options))
        #expect(decoded.checkOutMinute == options.checkOutMinute && decoded.interval == 15)
    }

    @Test func monthlyHistoryPreservesAndReconcilesOldRecords() {
        let november = WorkDay(rawValue: "2025-11-28")!
        let december = WorkDay(rawValue: "2025-12-01")!
        var history = MonthlyAttendanceHistory(legacyUnresolved: [november, december])
        #expect(history.days(month: "2025-12", status: .unresolved) == [december])
        #expect(history.days(status: .unresolved) == [december, november])
        let corrected = AttendanceRecord(day: november,
                                         punches: [Punch(checkIn: date("2025-11-28", 8), checkOut: date("2025-11-28", 18))],
                                         verifiedAt: date(12))
        history.reconcile(native: [november: corrected], imported: [:], schedule: schedule, now: date(13))
        #expect(history.days(month: "2025-11", status: .resolved) == [november])
        #expect(history.entries[november]?.source == .native)
        #expect(history.entries[december]?.source == .legacy)
    }

    @Test func overnightReminderRemainsOnTheStartingWorkdayAcrossMonths() {
        var schedule = schedule
        schedule.shift = ShiftOverride(start: 22 * 60, end: 6 * 60, overnight: true)
        let out = key(.checkOut, schedule: schedule, day: "2025-12-31")
        #expect(out.day.rawValue == "2025-12-31")
        #expect(out.scheduled == date("2026-01-01", 6))
    }
}

struct ReminderPanelCopyTests {
    private let schedule = Schedule()

    @Test func startingBetweenSlotsWaitsForTheNextBoundary() throws {
        let day = try #require(WorkDay(rawValue: "2030-12-09"))
        let options = ReminderOptions()
        let keys = AttendanceReminders.keys(for: day, schedule: schedule, options: options)
        #expect(keys.count == 2)
        for key in keys {
            let opened = key.scheduled.addingTimeInterval(120)
            func plan(at now: Date, since start: Date, record: AttendanceRecord? = nil) -> AttendanceReminderPlan {
                AttendanceReminders.plan(for: key, record: record, online: true, options: options,
                                         schedule: schedule, progress: .init(), now: now, notBefore: start)
            }
            let next = key.scheduled.addingTimeInterval(300)
            #expect(plan(at: opened, since: opened).at == next)
            #expect(plan(at: next, since: opened).at == next)
            let waiting = key.scheduled.addingTimeInterval(-60)
            #expect(plan(at: waiting, since: waiting).at == key.scheduled)
            #expect(plan(at: key.scheduled, since: waiting).at == key.scheduled)

            let row = AttendanceRecord(day: day, punches: [Punch(checkIn: key.shiftStart, checkOut:
                                       key.kind == .checkOut ? key.shiftEnd : nil)], verifiedAt: opened)
            #expect(plan(at: opened, since: opened, record: row).state == .providerVerified)
        }
    }

    @Test func confirmedMissingPunchUsesTheCorrectHeadlineAndShiftMessage() throws {
        let day = try #require(WorkDay(rawValue: "2030-12-09"))
        let keys = AttendanceReminders.keys(for: day, schedule: schedule, options: ReminderOptions())
        let start = try #require(keys.first { $0.kind == .checkIn })
        let end = try #require(keys.first { $0.kind == .checkOut })
        let empty = AttendanceRecord(day: day, punches: [], verifiedAt: start.scheduled)
        let open = AttendanceRecord(day: day, punches: [Punch(checkIn: start.scheduled, checkOut: nil)],
                                    verifiedAt: end.scheduled)
        let checkIn = scenario(start, row: empty, now: start.scheduled)
        let checkOut = scenario(end, row: open, now: end.scheduled)
        #expect(checkIn == .missing(.checkIn))
        #expect(checkOut == .missing(.checkOut))
        #expect(checkIn.copy(vietnamese: true).title == "Nhắc chấm công vào")
        #expect(checkOut.copy(vietnamese: true).title == "Nhắc chấm công ra")
        #expect(checkOut.copy(vietnamese: false).title == "Checkout reminder")
        #expect(checkIn.copy(vietnamese: true).message == "Bạn chưa chấm công vào cho hôm nay trên Base.vn.")
        #expect(checkOut.copy(vietnamese: true).message == "Bạn chưa chấm công ra cho hôm nay trên Base.vn.")
        #expect(ReminderPanelState.unavailable(.unavailable).copy(vietnamese: true).message
                == "ClockOut Guard chưa lấy được dữ liệu mới từ Base.vn. Hãy mở Base.vn hoặc xác minh lại.")
        #expect(checkOut.copy(vietnamese: true, early: true).message.hasPrefix("Sắp"))
        #expect(!checkOut.copy(vietnamese: true, today: false).message.contains("hôm nay"))
        #expect(scenario(end, row: empty, now: end.scheduled) == .unavailable(.unavailable))
    }

    @Test func unavailableAndStaleEvidenceNeverClaimMissingAttendance() throws {
        let day = try #require(WorkDay(rawValue: "2030-12-09"))
        let key = try #require(AttendanceReminders.keys(for: day, schedule: schedule, options: ReminderOptions()).last)
        let fresh = AttendanceRecord(day: day, punches: [Punch(checkIn: key.shiftStart, checkOut: nil)],
                                     verifiedAt: key.scheduled)
        let stale = AttendanceRecord(day: day, punches: fresh.punches,
                                     verifiedAt: key.scheduled.addingTimeInterval(-1800))
        let closed = AttendanceRecord(day: day, punches: [Punch(checkIn: key.shiftStart, checkOut: key.scheduled)],
                                      verifiedAt: key.scheduled)
        #expect(scenario(key, row: fresh, now: key.scheduled, connected: false, issue: .offline) == .unavailable(.offline))
        #expect(scenario(key, row: fresh, now: key.scheduled, issue: .verifying) == .unavailable(.verifying))
        for row in [nil, stale, closed] {
            let state = scenario(key, row: row, now: key.scheduled, issue: .timeout)
            #expect(state == .unavailable(.timeout))
            #expect(state.copy(vietnamese: true).title == "Không thể xác minh chấm công")
            #expect(!state.copy(vietnamese: true).message.contains("chưa ghi nhận"))
        }
    }

    private func scenario(_ key: AttendanceReminderKey, row: AttendanceRecord?, now: Date, connected: Bool = true,
                          issue: ReminderPanelIssue = .unavailable) -> ReminderPanelState {
        ReminderPanelState(key: key, occurrence: key.scheduled, record: row, connected: connected,
                           freshnessMinutes: schedule.freshnessMinutes, now: now, issue: issue)
    }
}

struct OnboardingRoutingTests {
    @Test(arguments: [
        (nil as OnboardingProgress?, false, false, OnboardingRoute.welcome),
        (nil, true, false, .dashboard),
        (nil, false, true, .dashboard),
        (.setupPending, true, false, .setup),
        (.setupPending, false, true, .dashboard),
        (.completed, true, false, .dashboard),
        (.completed, false, false, .welcome)
    ])
    func launchesIntoTheCorrectDestination(
        scenario: (OnboardingProgress?, Bool, Bool, OnboardingRoute)
    ) {
        let (progress, verified, expired, expected) = scenario
        let route = OnboardingRoute(progress: progress, verifiedProfile: verified, requiresSignIn: expired)
        #expect(route == expected)
        #expect(route.progressAfterVerifiedSave == (expected == .welcome ? .setupPending : nil))
    }
}
