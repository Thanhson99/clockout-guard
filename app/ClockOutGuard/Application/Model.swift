import AppKit
import GuardCore
import Intents
import Network
import os
import ServiceManagement
import SwiftUI
import UserNotifications

enum Appearance: String, Codable, CaseIterable { case system, light, dark }
enum Language: String, Codable, CaseIterable { case vi, en }
enum ExceptionReason: String, Codable, CaseIterable { case urgent, network, other }

struct Preferences: Codable, Equatable {
    // Keep legacy presentation keys when saving older configurations.
    var menuBar = true
    var appearance = Appearance.system
    var language = Language.vi
    var provider = ProviderID.baseVN
    var schedule = Schedule()
    var reminders = ReminderOptions()
    var guardEnabled = true
    var guardMode = GuardMode.accessory
}

struct ExceptionEvent: Codable, Identifiable {
    let id = UUID()
    let date: Date
    let reason: ExceptionReason
    let day: WorkDay

    enum CodingKeys: String, CodingKey { case date, reason, day }
}

private actor RepositoryWorker {
    let repository: JSONAttendanceRepository
    let legacy: JSONAttendanceRepository
    let archive: JSONAttendanceRepository
    private var imported: SyncSnapshot?

    init(root: JSONAttendanceRepository, profile: URL) {
        repository = JSONAttendanceRepository(directory: profile)
        legacy = root
        archive = JSONAttendanceRepository(directory: root.directory.appendingPathComponent("NativeBase/LegacyImport"))
    }

    func load() throws -> (SyncSnapshot, SyncSnapshot) {
        let current = try repository.load()
        do { return (current, try legacyEvidence()) }
        catch {
            Logger(subsystem: "vn.clockoutguard", category: "NativeBase").error("Legacy attendance import could not be loaded")
            return (current, SyncSnapshot())
        }
    }

    private func legacyEvidence() throws -> SyncSnapshot {
        if let imported { return imported }
        let imported = try legacy.archiveLegacyAttendance(into: archive)
        self.imported = imported
        return imported
    }

    func reset() throws {
        // Keep an empty import marker so the preserved rollback file cannot repopulate the app.
        try archive.reset()
        imported = SyncSnapshot()
        try repository.reset()
    }

    func saveNative(_ message: NativeMessage) throws -> SyncSnapshot {
        try Task.checkCancellation()
        return try repository.update {
            try Task.checkCancellation()
            message.merge(into: &$0, at: Date())
        }
    }
}

@MainActor
final class Model: ObservableObject {
    let terminationProbe = CommandLine.arguments.contains("--termination-probe")
    private let defaults: UserDefaults
    private let root: JSONAttendanceRepository?
    private var nativeWorker: RepositoryWorker?
    private var nativeSession: BaseSessionManager
    private let nativeSync = AttendanceSyncCoordinator()
    private let baseAuthentication = BaseAuthenticationService()
    private var nativeVerified = false
    private var nativeLastAttempt: Date?
    private var attemptedSlots: [AttendanceReminderKey: Date] = [:]
    @Published private(set) var reminderPlans: [AttendanceReminderKind: AttendanceReminderPlan] = [:]
    @Published private(set) var activeReminder: AttendanceReminderPlan?
    @Published private(set) var persistentReminderID: String? {
        didSet { onReminderPresentationChange?(persistentReminderID != nil) }
    }
    var onReminderPresentationChange: ((Bool) -> Void)?
    private var networkMonitor: NWPathMonitor?
    private var networkAvailable: Bool?
    @Published private(set) var onboardingProgress: OnboardingProgress?
    private static let onboardingKey = "onboarding-progress-v1"
    @Published private(set) var nativeStage = AttendanceSyncStage.idle
    @Published private(set) var nativeLoginOpen = false
    @Published private(set) var nativeDisconnecting = false
    let provider: any AttendanceProvider
    private let reminderPresentationProbe: Bool
    private let notifications: UNUserNotificationCenter
    private var snapshot = SyncSnapshot()
    private var archived = SyncSnapshot()
    private var reminderProgress: [AttendanceReminderKey: AttendanceReminderProgress]
    private var scheduleTimer: Task<Void, Never>?
    private var schedulingStopped = false
    private var sessionActive = true
    private var reminderSessionStart = Date()
    private var systemStatusRevision = 0
    private var policy = TerminationPolicy()
    private var reading = false
    private var reloadRequested = false
    @Published private var resetting = false
    private var generation = 0
    private var storageFailed = false
    private var exceptionReason: ExceptionReason?

    @Published var preferences: Preferences {
        didSet {
            save(preferences, key: "preferences-v1")
            updateDerived()
            if oldValue.appearance != preferences.appearance || oldValue.language != preferences.language { onPresentationChange?() }
        }
    }
    @Published private(set) var result: AttendanceEvaluation
    @Published private(set) var monthlyHistory: MonthlyAttendanceHistory
    var history: Set<WorkDay> { Set(monthlyHistory.days(status: .unresolved)) }
    var currentHistoryMonth: String { historyMonth(for: Date()) }
    var currentMonthMissing: Int { monthlyHistory.days(month: currentHistoryMonth, status: .unresolved).count }
    @Published private(set) var exceptions: [ExceptionEvent]
    @Published private(set) var connected = false
    @Published private(set) var loading = true
    @Published private(set) var refreshPending = false
    @Published private(set) var notificationStatus = UNAuthorizationStatus.notDetermined
    @Published private(set) var notificationMessage = ""
    @Published private(set) var notificationRequestFailed = false
    @Published private(set) var loginStatus = SMAppService.Status.notRegistered
    @Published private(set) var loginFailed = false
    @Published private(set) var exceptionUntil: Date?
    @Published var storageError = false
    var onPresentationChange: (() -> Void)?
    var onAttendanceChange: (() -> Void)?

    init(repository: JSONAttendanceRepository?, defaults: UserDefaults = .standard,
         provider: any AttendanceProvider = BaseVNProvider(), reminderPresentationProbe: Bool = false) {
        self.provider = provider
        self.reminderPresentationProbe = reminderPresentationProbe
        self.defaults = defaults
        root = repository
        onboardingProgress = defaults.string(forKey: Self.onboardingKey).flatMap(OnboardingProgress.init(rawValue:))
        let identifier = defaults.string(forKey: "native-base-profile").flatMap(UUID.init(uuidString:)) ?? UUID()
        nativeSession = BaseSessionManager(identifier: identifier)
        notifications = .current()
        var settings = Preferences()
        if terminationProbe {
            settings.guardEnabled = !CommandLine.arguments.contains("--guard-off")
            settings.guardMode = Bundle.main.object(forInfoDictionaryKey: "LSUIElement") as? Bool == true
                ? .accessory : .regular
        } else {
            settings = Self.read(Preferences.self, key: "preferences-v1", from: defaults) ?? settings
        }
        if settings.reminders.earlyEnabled == nil {
            settings.reminders.earlyEnabled = false
        }
        preferences = settings
        let legacyDays = Self.read(Set<WorkDay>.self, key: "history-v2", from: defaults) ?? []
        monthlyHistory = terminationProbe ? MonthlyAttendanceHistory()
            : Self.read(MonthlyAttendanceHistory.self, key: "history-v3", from: defaults)
                ?? MonthlyAttendanceHistory(legacyUnresolved: legacyDays)
        exceptions = terminationProbe ? [] : Self.read([ExceptionEvent].self, key: "exceptions-v1", from: defaults) ?? []
        let legacyReminders = Self.read(ReminderLedger.self, key: "reminders-v1", from: defaults) ?? ReminderLedger()
        reminderProgress = terminationProbe ? [:]
            : Self.read([AttendanceReminderKey: AttendanceReminderProgress].self, key: "reminders-v2", from: defaults)
                ?? AttendanceReminders.migrate(legacyReminders, schedule: settings.schedule, options: settings.reminders)
        loading = !terminationProbe
        result = AttendanceEngine.evaluate(now: Date(), schedule: settings.schedule, records: [:])
        if !terminationProbe, let root {
            nativeWorker = Self.makeNativeWorker(in: root, identifier: identifier)
            defaults.set(identifier.uuidString, forKey: "native-base-profile")
            defaults.removeObject(forKey: "native-base-enabled")
            if needsNativeReconnect { nativeStage = .authenticationRequired }
        }
        if !terminationProbe {
            save(monthlyHistory, key: "history-v3")
            saveReminderProgress()
            if let old = legacyReminders.notificationID { removeReminder(notificationIdentifier(old)) }
        }
        nativeSync.didChange = { [weak self] stage in self?.nativeStateChanged(stage) }
        baseAuthentication.onClose = { [weak self] in
            guard let self else { return }
            nativeLoginOpen = false
            if nativeSync.state.inProgress { nativeSync.cancel() }
            else if nativeStage == .authenticating { nativeStateChanged(.cancelled) }
        }
    }

    private static func read<T: Decodable>(_ type: T.Type, key: String, from defaults: UserDefaults) -> T? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    private func save<T: Encodable>(_ value: T, key: String) {
        guard !terminationProbe else { return }
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
    }

    var lastSync: Date? { snapshot.lastSuccess }
    var hasAttendanceHistory: Bool { !snapshot.records.isEmpty || !archived.records.isEmpty || !history.isEmpty }
    var showsCachedRecord: Bool { result.record != nil && (!connected || result.stale || snapshot.lastSuccess == nil) }

    func t(_ vietnamese: String, _ english: String) -> String {
        preferences.language == .vi ? vietnamese : english
    }

    func statusTitle(_ status: AttendanceStatus) -> String {
        switch status {
        case .completed: t("Đã chấm công ra", "Checked out")
        case .working: t("Đang làm việc", "Working")
        case .missingCheckout: t("Thiếu chấm công ra", "Checkout missing")
        case .noCheckIn: t("Chưa chấm công vào", "No check-in")
        case .dayOff: t("Ngày nghỉ", "Day off")
        case .unknown: t("Chưa xác minh", "Unverified")
        }
    }

    func clock(_ date: Date?) -> String {
        guard let date else { return "—" }
        let format = DateFormatter()
        format.locale = Locale(identifier: preferences.language == .vi ? "vi_VN" : "en_US")
        format.timeZone = provider.timeZone
        format.dateFormat = "HH:mm"
        return format.string(from: date)
    }

    func timestamp(_ date: Date?) -> String {
        guard let date else { return "—" }
        let format = DateFormatter()
        format.locale = Locale(identifier: preferences.language == .vi ? "vi_VN" : "en_US")
        format.timeZone = preferences.schedule.calendar.timeZone
        format.dateStyle = .medium
        format.timeStyle = .short
        return format.string(from: date)
    }

    func openBase() {
        NSWorkspace.shared.open(provider.page)
    }

    func reload() async {
        guard !terminationProbe, !resetting else { return }
        if reading { reloadRequested = true; return }
        reading = true
        let generation = self.generation
        defer {
            reading = false
            if reloadRequested {
                reloadRequested = false
                Task { await reload() }
            }
        }
        do {
            guard let worker = nativeWorker else { throw StorageError.invalidDirectory }
            let loaded = try await worker.load()
            guard generation == self.generation else { return }
            (snapshot, archived) = loaded
            storageFailed = false
        } catch {
            guard generation == self.generation else { return }
            storageFailed = true
        }
        loading = false
        updateDerived()
    }

    func updateDerived(now: Date = Date()) {
        connected = !storageFailed && nativeVerified && networkAvailable != false
        let schedule = preferences.schedule
        let nativeResult = AttendanceEngine.evaluate(now: now, schedule: schedule, records: snapshot.records,
                                                     issue: connected ? nil : .pageUnavailable)
        // Imported records are display-only and cannot imply an active overnight shift.
        if snapshot.lastSuccess == nil, let cached = archived.records[nativeResult.day] {
            result = AttendanceEngine.evaluate(now: now, schedule: schedule, records: [nativeResult.day: cached],
                                               issue: .pageUnavailable)
        } else {
            result = nativeResult
        }
        updateHistory(now: now)
    }

    func applyReminderProbeEvidence(_ record: AttendanceRecord, now: Date) {
        guard reminderPresentationProbe else { return }
        snapshot.records[record.day] = record
        snapshot.lastSuccess = record.verifiedAt
        nativeVerified = true
        updateDerived(now: now)
    }

    private func updateHistory(now: Date) {
        var updated = monthlyHistory
        updated.reconcile(native: snapshot.records, imported: archived.records, schedule: preferences.schedule, now: now)
        if monthlyHistory != updated {
            monthlyHistory = updated
            save(monthlyHistory, key: "history-v3")
        }
        if let exceptionUntil, now >= exceptionUntil { self.exceptionUntil = nil }
        onAttendanceChange?()
        reschedule(at: now)
    }

    var canRequestRefresh: Bool {
        nativeWorker != nil && !terminationProbe && !resetting && !refreshPending && !nativeLoginOpen && !nativeDisconnecting
    }

    var refreshAvailabilityMessage: String? {
        if terminationProbe { return t("Làm mới không khả dụng trong bản mô phỏng.", "Refresh is unavailable in simulation.") }
        if nativeWorker == nil || storageFailed { return t("Không mở được kho dữ liệu cục bộ.", "The local attendance store is unavailable.") }
        if resetting { return t("Đang đặt lại dữ liệu.", "Resetting attendance data.") }
        return nil
    }

    var refreshNotice: String? { nativeStageNotice }

    func requestRefresh() async {
        guard canRequestRefresh else { return }
        startNativeSync()
    }

    func reset() async {
        guard let worker = nativeWorker, !resetting, !nativeDisconnecting else { storageError = true; return }
        resetting = true
        nativeSync.cancel()
        baseAuthentication.close()
        nativeVerified = false
        generation += 1
        defer {
            resetting = false
            reschedule()
        }
        do {
            try await worker.reset()
            snapshot = SyncSnapshot()
            archived = SyncSnapshot()
            loading = false
            storageFailed = false
            monthlyHistory = MonthlyAttendanceHistory()
            exceptions = []
            reminderProgress = [:]
            attemptedSlots = [:]
            activeReminder = nil
            persistentReminderID = nil
            policy = TerminationPolicy()
            exceptionUntil = nil
            exceptionReason = nil
            for key in ["history-v1", "history-v2", "history-v3", "exceptions-v1", "reminders-v1", "reminders-v2"] { defaults.removeObject(forKey: key) }
            notifications.removeAllPendingNotificationRequests()
            notifications.removeAllDeliveredNotifications()
            preferences = Preferences()
        } catch {
            storageError = true
        }
    }

    var loginRegistration: LoginRegistration {
        switch loginStatus {
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notRegistered: .disabled
        case .notFound: .unavailable
        @unknown default: .unavailable
        }
    }

    func refreshSystemStatus(updateSchedule: Bool = true) async {
        guard !terminationProbe else { return }
        loginStatus = SMAppService.mainApp.status
        systemStatusRevision += 1
        let revision = systemStatusRevision
        let settings = await notifications.notificationSettings()
        guard revision == systemStatusRevision else { return }
        notificationStatus = settings.authorizationStatus
        if updateSchedule { reschedule() }
    }

    func setLogin(_ enabled: Bool) {
        guard !terminationProbe else { return }
        let service = SMAppService.mainApp
        loginStatus = service.status
        do {
            try loginRegistration.update(enabled: enabled, register: { try service.register() },
                                         unregister: { try service.unregister() })
            loginFailed = false
        } catch {
            loginFailed = true
        }
        loginStatus = service.status
    }

    func requestNotifications() async {
        guard !terminationProbe else { return }
        notificationMessage = ""
        do {
            _ = try await notifications.requestAuthorization(options: [.alert, .sound])
            notificationRequestFailed = false
        } catch {
            notificationRequestFailed = true
            notificationMessage = t("Không thể xin quyền thông báo. Hãy kiểm tra cài đặt macOS.",
                                    "Could not request notification permission. Check macOS Settings.")
        }
        await refreshSystemStatus()
    }

    func openNotificationSettings() {
        openSystemSettings("com.apple.Notifications-Settings.extension")
    }

    func sendTestNotification() async {
        guard !terminationProbe else { return }
        let status = await notifications.notificationSettings().authorizationStatus
        guard status == .authorized || status == .provisional else {
            notificationMessage = t("Cần cấp quyền thông báo.", "Notification permission is required.")
            return
        }
        let content = UNMutableNotificationContent()
        content.title = t("Kiểm tra ClockOut Guard", "ClockOut Guard test")
        content.body = t("Thông báo mẫu, không chứa dữ liệu chấm công.", "Test notification with synthetic content.")
        content.sound = .default
        content.categoryIdentifier = "checkout-preview"
        do {
            try await notifications.add(UNNotificationRequest(identifier: "notification-preview", content: content, trigger: nil))
            notificationMessage = t("Đã gửi yêu cầu tới macOS.", "Request submitted to macOS.")
        } catch {
            notificationMessage = t("macOS không nhận yêu cầu.", "macOS rejected the request.")
        }
    }

    private func openSystemSettings(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:\(pane)") { NSWorkspace.shared.open(url) }
    }

    func configureNotifications(delegate: UNUserNotificationCenterDelegate) {
        notifications.delegate = delegate
        let open = UNNotificationAction(identifier: "open-base", title: t("Mở Base.vn", "Open Base.vn"),
                                        options: [.foreground])
        let snooze = UNNotificationAction(identifier: ReminderAction.snooze.rawValue,
                                          title: t("Vẫn đang làm việc", "Still Working"), options: [])
        let show = UNNotificationAction(identifier: "show-checkout-reminder",
                                        title: t("Mở lời nhắc", "Show Reminder"), options: [.foreground])
        notifications.setNotificationCategories([
            UNNotificationCategory(identifier: "checkout", actions: [open, snooze], intentIdentifiers: []),
            UNNotificationCategory(identifier: "checkout-panel", actions: [show, snooze], intentIdentifiers: []),
            UNNotificationCategory(identifier: "checkout-preview", actions: [open], intentIdentifiers: [])
        ])
    }

    private var providerAvailable: Bool { connected }

    private var canNotify: Bool {
        sessionActive && (notificationStatus == .authorized || notificationStatus == .provisional)
    }

    func setSessionActive(_ active: Bool, at now: Date = Date()) {
        if active && !sessionActive { reminderSessionStart = now }
        sessionActive = active
        if !active {
            persistentReminderID = nil
            if !nativeLoginOpen { nativeSync.cancel() }
            reschedule()
        }
    }

    func stopScheduling() {
        schedulingStopped = true
        scheduleTimer?.cancel()
        scheduleTimer = nil
        nativeSync.cancel()
        baseAuthentication.close()
        networkMonitor?.cancel()
    }

    func scheduleClock(_ date: Date?) -> String {
        guard let date else { return "—" }
        let format = DateFormatter()
        format.timeZone = preferences.schedule.calendar.timeZone
        format.dateFormat = "HH:mm"
        return format.string(from: date)
    }

    func historyMonth(for date: Date) -> String {
        String(WorkDay(date, in: preferences.schedule.calendar).rawValue.prefix(7))
    }

    func reminderName(_ kind: AttendanceReminderKind) -> String {
        kind == .checkIn ? t("Nhắc chấm công vào", "Check-in reminder") : t("Nhắc chấm công ra", "Checkout reminder")
    }

    func reminderPreview(_ kind: AttendanceReminderKind) -> String {
        guard let plan = reminderPlans[kind], let date = plan.at else { return "—" }
        let time = preferences.schedule.calendar.isDateInToday(date) ? scheduleClock(date) : timestamp(date)
        switch plan.state {
        case .snoozed: return t("\(time) · Đã hoãn", "\(time) · Snoozed")
        case .verifying: return t("\(time) · Đang xác minh", "\(time) · Verifying")
        default: return plan.isEarly ? t("\(time) · Nhắc sớm", "\(time) · Early reminder") : time
        }
    }

    var dashboardDate: String {
        let format = DateFormatter()
        format.locale = Locale(identifier: preferences.language == .vi ? "vi_VN" : "en_US")
        format.timeZone = preferences.schedule.calendar.timeZone
        format.setLocalizedDateFormatFromTemplate("EEEddMMM")
        return format.string(from: Date())
    }

    var expectedShiftEnd: Date? {
        preferences.schedule.isDayOff(result.day) ? nil : preferences.schedule.window(for: result.day)?.end
    }

    private func saveReminderProgress() { save(reminderProgress, key: "reminders-v2") }

    private var reminderMode: AttendanceAlertMode { preferences.reminders.effectivePresentation }

    private func reschedule(at now: Date = Date()) {
        scheduleTimer?.cancel()
        scheduleTimer = nil
        guard !schedulingStopped, !terminationProbe, !loading, !resetting else { return }

        let schedule = preferences.schedule
        let calendar = schedule.calendar
        let today = calendar.startOfDay(for: now)
        let keys = (-1...10).flatMap { offset -> [AttendanceReminderKey] in
            guard let date = calendar.date(byAdding: .day, value: offset, to: today) else { return [] }
            return AttendanceReminders.keys(for: WorkDay(date, in: calendar), schedule: schedule, options: preferences.reminders)
        }
        let plans = keys.map {
            AttendanceReminders.plan(for: $0, record: snapshot.records[$0.day], online: connected,
                                     options: preferences.reminders, schedule: schedule,
                                     progress: reminderProgress[$0] ?? AttendanceReminderProgress(), now: now,
                                     notBefore: reminderSessionStart)
        }
        let valid = Set(plans.filter {
            ![.providerVerified, .expired, .manuallyAcknowledged, .dismissedForShift].contains($0.state)
        }.map(\.key))
        var progressChanged = false
        for (key, state) in reminderProgress {
            if let id = state.notification, !valid.contains(key) {
                removeReminder(notificationIdentifier(id))
                reminderProgress[key]?.notification = nil
                progressChanged = true
            }
            if now.timeIntervalSince(key.shiftEnd) > 7 * 86400 {
                reminderProgress.removeValue(forKey: key)
                progressChanged = true
            }
        }
        attemptedSlots = attemptedSlots.filter { valid.contains($0.key) }
        if progressChanged { saveReminderProgress() }
        if let active = activeReminder, !valid.contains(active.key) { activeReminder = nil }
        if reminderMode == .notification { persistentReminderID = nil }

        let ordered = plans.filter { $0.at != nil }.sorted {
            if $0.at == $1.at { return $0.key.kind.rawValue < $1.key.kind.rawValue }
            return ($0.at ?? .distantFuture) < ($1.at ?? .distantFuture)
        }
        let due = ordered.filter { ($0.at ?? .distantFuture) <= now }
        var verifying = Set<AttendanceReminderKey>()
        if sessionActive {
            for plan in due {
                guard let slot = plan.at else { continue }
                if refreshPending {
                    attemptedSlots[plan.key] = slot
                    verifying.insert(plan.key)
                    continue
                }
                if plan.state == .verificationUnavailable && attemptedSlots[plan.key] != slot
                    && canRequestRefresh && canReadNativeInBackground {
                    attemptedSlots[plan.key] = slot
                    verifying.insert(plan.key)
                    startNativeSync()
                } else {
                    deliverReminder(plan)
                }
            }
        }

        let afterDelivery = plans.map { plan -> AttendanceReminderPlan in
            if verifying.contains(plan.key) {
                return plan.verifying()
            }
            return AttendanceReminders.plan(for: plan.key, record: snapshot.records[plan.key.day],
                                            online: connected, options: preferences.reminders, schedule: schedule,
                                            progress: reminderProgress[plan.key] ?? AttendanceReminderProgress(), now: now,
                                            notBefore: reminderSessionStart)
        }.filter { $0.at != nil }.sorted { ($0.at ?? .distantFuture) < ($1.at ?? .distantFuture) }
        reminderPlans = Dictionary(AttendanceReminderKind.allCases.compactMap { kind in
            afterDelivery.first(where: { $0.key.kind == kind }).map { (kind, $0) }
        }, uniquingKeysWith: { old, _ in old })

        let nextMidnight = calendar.dateInterval(of: .day, for: now)?.end
        let freshness = result.record?.verifiedAt.addingTimeInterval(Double(schedule.freshnessMinutes) * 60 + 0.1)
        let preflight = canReadNativeInBackground ? afterDelivery.compactMap { plan -> Date? in
            guard let due = plan.at, due > now,
                  (snapshot.records[plan.key.day]?.verifiedAt ?? .distantPast) < due.addingTimeInterval(-60)
            else { return nil }
            return due.addingTimeInterval(-45)
        }.filter { $0 > now }.min() : nil
        let lifecycle = [nextMidnight, freshness, preflight].compactMap { $0 }
        let next = (afterDelivery.compactMap(\.at) + plans.map(\.expires) + keys.map(\.scheduled) + lifecycle)
            .filter { $0 > now }.min()
        guard let next else { return }
        scheduleTimer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, next.timeIntervalSinceNow))) } catch { return }
            guard let self, !Task.isCancelled else { return }
            await refreshSystemStatus(updateSchedule: false)
            guard !Task.isCancelled else { return }
            if next == preflight { syncNativeInBackground(force: true) }
            await reload()
        }
    }

    private func notificationIdentifier(_ id: UUID) -> String { "checkout-\(id.uuidString)" }

    private func reminderKey(_ identifier: String) -> AttendanceReminderKey? {
        reminderProgress.first { $0.value.notification.map(notificationIdentifier) == identifier }?.key
    }

    func revealPersistentReminder(_ identifier: String? = nil) {
        guard reminderMode != .notification,
              let id = identifier ?? activeReminder.flatMap({ reminderProgress[$0.key]?.notification }).map(notificationIdentifier),
              let key = reminderKey(id), sessionActive else { return }
        let plan = AttendanceReminders.plan(for: key, record: snapshot.records[key.day], online: connected,
                                           options: preferences.reminders, schedule: preferences.schedule,
                                           progress: reminderProgress[key] ?? AttendanceReminderProgress(), now: Date())
        activeReminder = plan
        persistentReminderID = id
    }

    func hideReminderPanel() { persistentReminderID = nil }

    func reminderPanelRecord(for key: AttendanceReminderKey) -> AttendanceRecord? {
        guard let record = snapshot.records[key.day], record.day == key.day, record.validation == .verified else { return nil }
        return record
    }

    func reminderPanelState(for plan: AttendanceReminderPlan, now: Date = Date()) -> ReminderPanelState {
        let issue: ReminderPanelIssue
        if refreshPending || nativeLoginOpen { issue = .verifying }
        else if networkAvailable == false || nativeStage == .networkUnavailable { issue = .offline }
        else if needsBaseConnection { issue = .reconnect }
        else if nativeStage == .timeout { issue = .timeout }
        else { issue = .unavailable }
        return ReminderPanelState(key: plan.key, occurrence: plan.at ?? plan.key.scheduled,
                                  record: reminderPanelRecord(for: plan.key), connected: connected,
                                  freshnessMinutes: preferences.schedule.freshnessMinutes, now: now, issue: issue)
    }

    private func removeReminder(_ identifier: String) {
        if persistentReminderID == identifier { persistentReminderID = nil }
        notifications.removePendingNotificationRequests(withIdentifiers: [identifier])
        notifications.removeDeliveredNotifications(withIdentifiers: [identifier])
    }

    func handleReminder(_ action: ReminderAction, identifier: String, now: Date = Date()) {
        guard let key = reminderKey(identifier) else { return }
        switch action {
        case .snooze: reminderProgress[key]?.snooze(at: now, minutes: preferences.reminders.interval)
        case .dismiss: reminderProgress[key]?.dismiss(at: now)
        }
        removeReminder(identifier)
        if activeReminder?.key == key { activeReminder = nil }
        saveReminderProgress()
        reschedule(at: now)
    }

    func acknowledgeReminder(_ identifier: String, now: Date = Date()) {
        guard let key = reminderKey(identifier) else { return }
        reminderProgress[key]?.acknowledge(at: now)
        removeReminder(identifier)
        if activeReminder?.key == key { activeReminder = nil }
        saveReminderProgress()
        reschedule(at: now)
    }

    private var focusSuppressesPanel: Bool {
        if reminderPresentationProbe { return false }
        let focus = INFocusStatusCenter.default
        return focus.authorizationStatus == .authorized && focus.focusStatus.isFocused == true
    }

    private func deliverReminder(_ plan: AttendanceReminderPlan) {
        guard let occurrence = plan.at else { return }
        if let previous = reminderProgress[plan.key]?.notification {
            let identifier = notificationIdentifier(previous)
            // A repeat updates the open panel in place.
            notifications.removePendingNotificationRequests(withIdentifiers: [identifier])
            notifications.removeDeliveredNotifications(withIdentifiers: [identifier])
        }
        let id = UUID()
        let identifier = notificationIdentifier(id)
        reminderProgress[plan.key, default: AttendanceReminderProgress()].deliver(at: occurrence, basis: plan.basis, id: id)
        saveReminderProgress()
        activeReminder = plan
        if reminderMode != .notification, !focusSuppressesPanel { persistentReminderID = identifier }

        guard canNotify, !reminderPresentationProbe else { return }
        let content = UNMutableNotificationContent()
        content.title = reminderName(plan.key.kind)
        if plan.state == .verificationUnavailable {
            content.body = t("Chưa xác minh được chấm công. Hãy kiểm tra trên Base.vn.",
                             "Attendance could not be verified. Check Base.vn.")
        } else {
            content.body = reminderPanelState(for: plan).copy(vietnamese: preferences.language == .vi, early: plan.isEarly).message
        }
        content.sound = .default
        content.interruptionLevel = .active
        content.categoryIdentifier = reminderMode == .notification ? "checkout" : "checkout-panel"
        Task {
            do {
                try await notifications.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
            } catch {
                os_log("Unable to deliver attendance reminder.")
            }
            if reminderProgress[plan.key]?.notification != id { removeReminder(identifier) }
        }
    }

    func armException(reason: ExceptionReason) {
        policy.arm(at: Date())
        exceptionUntil = policy.exceptionUntil
        exceptionReason = reason
    }

    func termination(_ request: SessionEnd) -> GuardDecision {
        let now = Date()
        if request == .appQuit { return .allow }
        if request == .unclassified { return .unavailable }
        let schedule = preferences.schedule
        let attendance = AttendanceEngine.evaluate(now: now, schedule: schedule, records: snapshot.records)
        let evidence: GuardEvidence = terminationProbe ? .verifiedOpen
            : TerminationPolicy.evidence(for: attendance, schedule: schedule, now: now,
                                         providerAvailable: providerAvailable)
        let decision = policy.decide(request, enabled: preferences.guardEnabled, evidence: evidence, now: now)
        exceptionUntil = policy.exceptionUntil
        if decision == .consumeException, !terminationProbe, let reason = exceptionReason {
            exceptions = Array(([ExceptionEvent(date: now, reason: reason, day: attendance.day)] + exceptions).prefix(100))
            save(exceptions, key: "exceptions-v1")
        }
        if policy.exceptionUntil == nil { exceptionReason = nil }
        return decision
    }
}

extension Model {
    private static func makeNativeWorker(in root: JSONAttendanceRepository, identifier: UUID) -> RepositoryWorker {
        let profile = root.directory.appendingPathComponent("NativeBase", isDirectory: true)
            .appendingPathComponent(identifier.uuidString, isDirectory: true)
        return RepositoryWorker(root: root, profile: profile)
    }

    var nativeIntegrationAvailable: Bool { nativeWorker != nil && !terminationProbe }

    func connectNativeBase() {
        guard nativeIntegrationAvailable, !nativeDisconnecting, !resetting else { return }
        if !nativeLoginOpen {
            defaults.set(true, forKey: "native-base-login-attempted")
            nativeSync.cancel()
            nativeLoginOpen = true
            nativeStage = .authenticating
        }
        baseAuthentication.show(session: nativeSession, title: t("Đăng nhập Base.vn", "Sign in to Base.vn"),
                                retryTitle: t("Tải lại trang đăng nhập", "Reload sign-in"),
                                initialStatus: t("Đăng nhập trực tiếp trên trang Base.vn.", "Sign in directly on the Base.vn page."),
                                status: { [weak self] stage in self?.notice(for: stage) ?? "" },
                                progress: { [weak self] in
            guard let self else { return }
            nativeSync.cancel()
            nativeStage = .authenticating
        }, failure: { [weak self] stage in
            guard let self, !nativeSync.state.inProgress else { return }
            nativeStateChanged(stage)
        }, verify: { [weak self] provider in
            self?.startNativeSync(provider)
        })
    }

    func cancelNativeRefresh() {
        nativeSync.cancel()
        baseAuthentication.close()
    }

    func disconnectNativeBase() async {
        guard nativeIntegrationAvailable, !nativeDisconnecting, !resetting else { return }
        nativeDisconnecting = true
        defer { nativeDisconnecting = false }
        nativeSync.cancel()
        baseAuthentication.close()
        nativeVerified = false
        defaults.removeObject(forKey: "native-base-verified-profile")
        defaults.removeObject(forKey: "native-base-reauthentication-required")
        defaults.removeObject(forKey: "native-base-login-attempted")
        setOnboardingProgress(nil)
        nativeStage = .idle
        nativeLastAttempt = nil
        attemptedSlots = [:]
        updateDerived()
        await nativeSession.disconnect()
        // Keep attendance in the old profile directory. A new account cannot merge into it.
        let identifier = UUID()
        defaults.set(identifier.uuidString, forKey: "native-base-profile")
        nativeSession = BaseSessionManager(identifier: identifier)
        if let root { nativeWorker = Self.makeNativeWorker(in: root, identifier: identifier) }
        generation += 1
        snapshot = SyncSnapshot()
        updateDerived()
        await reload()
    }

    func startNativeLifecycle() {
        guard nativeIntegrationAvailable, networkMonitor == nil else { return }
        let monitor = NWPathMonitor()
        networkMonitor = monitor
        monitor.pathUpdateHandler = { [weak self] path in
            let available = path.status == .satisfied
            Task { @MainActor [weak self] in self?.nativeNetworkChanged(available) }
        }
        monitor.start(queue: DispatchQueue(label: "vn.clockoutguard.native-network"))
        syncNativeInBackground()
    }

    private func nativeNetworkChanged(_ available: Bool) {
        let recovered = available && networkAvailable == false
        guard networkAvailable != available else { return }
        networkAvailable = available
        if !available { nativeVerified = false }
        updateDerived()
        if recovered { syncNativeInBackground(force: true) }
    }

    var onboardingRoute: OnboardingRoute {
        OnboardingRoute(progress: onboardingProgress, verifiedProfile: hasVerifiedNativeProfile,
                        requiresSignIn: needsNativeReconnect)
    }

    func finishOnboarding(shift: ShiftOverride, weekdays: Set<Int>) -> Bool {
        guard onboardingRoute == .setup, !weekdays.isEmpty, weekdays.allSatisfy((1...7).contains),
              (0..<1440).contains(shift.start), (0..<1440).contains(shift.end),
              shift.overnight ? shift.end <= shift.start : shift.end > shift.start else { return false }
        var schedule = preferences.schedule
        schedule.shift = shift
        schedule.weekdays = weekdays
        preferences.schedule = schedule
        setOnboardingProgress(.completed)
        return true
    }

    private func setOnboardingProgress(_ progress: OnboardingProgress?) {
        defaults.set(progress?.rawValue, forKey: Self.onboardingKey)
        onboardingProgress = progress
    }

    var needsNativeReconnect: Bool { defaults.bool(forKey: "native-base-reauthentication-required") }

    var canDisconnectNative: Bool {
        hasVerifiedNativeProfile || needsNativeReconnect || snapshot.lastSuccess != nil
            || defaults.bool(forKey: "native-base-login-attempted")
    }

    var needsBaseConnection: Bool { !hasVerifiedNativeProfile || needsNativeReconnect }

    var connectionActionTitle: String {
        if needsNativeReconnect { return t("Đăng nhập lại", "Sign in again") }
        if needsBaseConnection { return t("Kết nối Base.vn", "Connect Base.vn") }
        return t("Mở Base.vn", "Open Base.vn")
    }

    private var hasVerifiedNativeProfile: Bool {
        defaults.string(forKey: "native-base-verified-profile") == nativeSession.identifier.uuidString
    }

    private var canReadNativeInBackground: Bool {
        hasVerifiedNativeProfile && sessionActive && !schedulingStopped && networkAvailable != false
    }

    func syncNativeInBackground(force: Bool = false) {
        guard canReadNativeInBackground, canRequestRefresh,
              force || (nativeLastAttempt.map({ Date().timeIntervalSince($0) >= 60 }) ?? true) else { return }
        startNativeSync()
    }

    func startNativeSync(_ visibleProvider: BaseWebViewProvider? = nil) {
        guard nativeIntegrationAvailable, !nativeDisconnecting, !resetting, !schedulingStopped, !nativeSync.state.inProgress,
              let nativeWorker else { return }
        nativeLastAttempt = Date()
        let generation = generation
        nativeSync.start(visibleProvider ?? BaseWebViewProvider(session: nativeSession),
                         requestID: visibleProvider?.authenticationRequestID ?? UUID()) { [weak self] message in
            let saved = try await nativeWorker.saveNative(message)
            guard let self, self.generation == generation else { throw CancellationError() }
            try Task.checkCancellation()
            self.generation += 1
            self.snapshot = saved
            self.storageFailed = false
            self.loading = false
            // Opt into startup reads only once authenticated attendance has actually been saved.
            if let progress = onboardingRoute.progressAfterVerifiedSave { setOnboardingProgress(progress) }
            defaults.set(nativeSession.identifier.uuidString, forKey: "native-base-verified-profile")
            defaults.removeObject(forKey: "native-base-reauthentication-required")
        }
    }

    private func nativeStateChanged(_ stage: AttendanceSyncStage) {
        nativeStage = stage
        refreshPending = stage.inProgress
        if nativeLoginOpen, let status = notice(for: stage) { baseAuthentication.setStatus(status) }
        switch stage {
        case .success:
            nativeVerified = true
            baseAuthentication.close()
            updateDerived()
        case .authenticationRequired, .accessDenied:
            if hasVerifiedNativeProfile || snapshot.lastSuccess != nil {
                defaults.set(true, forKey: "native-base-reauthentication-required")
            }
            defaults.removeObject(forKey: "native-base-verified-profile")
            nativeVerified = false
            updateDerived()
        case .networkUnavailable, .timeout, .unsupportedDOM, .failed, .invalidCredentials, .redirectBlocked,
             .javaScriptFailure, .webProcessTerminated, .unsupportedSSO, .authenticationTimeout:
            nativeVerified = false
            updateDerived()
        case .cancelled:
            updateDerived()
        default: break
        }
    }

    var currentRequestID: UUID? {
        nativeLoginOpen ? baseAuthentication.requestID : nativeSync.requestID ?? baseAuthentication.requestID
    }

    var nativeConnectionTitle: String {
        if storageFailed { return t("Không mở được dữ liệu đã lưu", "Local attendance unavailable") }
        if nativeDisconnecting { return t("Đang ngắt kết nối…", "Disconnecting…") }
        switch nativeStage {
        case .authenticating: return t("Đang chờ đăng nhập", "Waiting for sign-in")
        case .authenticationRequired:
            return !needsNativeReconnect ? t("Chưa kết nối", "Not connected")
                : t("Phiên đã hết hạn. Hãy đăng nhập lại.", "Session expired. Sign in again.")
        case .loading, .waitingForCalendar, .parsing, .saving:
            return t("Đang làm mới", "Refreshing")
        case .accessDenied:
            return t("Tài khoản chưa có quyền xem lịch", "Account cannot access attendance")
        case .success where connected:
            return result.stale ? t("Dữ liệu đã cũ", "Attendance is stale") : t("Đã cập nhật", "Updated")
        case .networkUnavailable:
            return t("Không kết nối được với Base.vn", "Could not reach Base.vn")
        case .timeout:
            return t("Đã hết thời gian chờ", "Timed out")
        case .unsupportedDOM:
            return t("Chưa đọc được lịch Base.vn", "Unsupported Base.vn calendar")
        case .failed:
            return t("Tạm thời không khả dụng", "Temporarily unavailable")
        default:
            if networkAvailable == false { return t("Máy đang ngoại tuyến", "Offline") }
            if connected { return t("Đã kết nối", "Connected") }
            if hasVerifiedNativeProfile { return t("Đang xác minh phiên", "Verifying session") }
            return t("Chưa kết nối", "Not connected")
        }
    }

    var nativeStageNotice: String? { notice(for: nativeStage) }

    private func notice(for stage: AttendanceSyncStage) -> String? {
        switch stage {
        case .loading, .waitingForCalendar, .parsing, .saving:
            t("Đang xác minh lịch chấm công…", "Verifying the attendance calendar…")
        case .invalidCredentials:
            t("Base không chấp nhận thông tin đăng nhập. Hãy kiểm tra rồi thử lại.", "Base rejected the sign-in credentials. Check them and try again.")
        case .redirectBlocked:
            t("Đăng nhập chuyển đến trang chưa được hỗ trợ.", "Sign-in redirected to an unsupported destination.")
        case .javaScriptFailure:
            t("Trang đăng nhập hoặc bộ đọc lịch gặp lỗi JavaScript. Hãy tải lại.", "The sign-in page or calendar reader encountered a JavaScript error. Reload and try again.")
        case .webProcessTerminated:
            t("Tiến trình WebKit đã dừng. Hãy tải lại trang.", "The WebKit process stopped. Reload the page.")
        case .unsupportedSSO:
            t("Luồng SSO này chưa được hỗ trợ trong app. Hãy hỏi quản trị viên Base.", "This SSO flow is unsupported in the app. Ask your Base administrator.")
        case .authenticationTimeout:
            t("Base chưa xác nhận đăng nhập. Hãy tải lại trang rồi thử lại.", "Base did not confirm sign-in. Reload the page and try again.")
        case .authenticating: t("Hoàn tất đăng nhập trong cửa sổ Base.vn.", "Finish signing in in the Base.vn window.")
        case .authenticationRequired: t("Đăng nhập Base.vn trong Cài đặt → Dữ liệu.", "Sign in to Base.vn in Settings → Data.")
        case .accessDenied: t("Base.vn từ chối quyền xem lịch của tài khoản này.", "Base.vn denied this account access to attendance.")
        case .networkUnavailable: t("Không kết nối được với Base.vn qua mạng.", "Could not reach Base.vn over the network.")
        case .timeout: t("Base.vn chưa phản hồi sau 30 giây.", "Base.vn did not respond within 30 seconds.")
        case .unsupportedDOM: t("Không đọc được cấu trúc lịch Base.vn.", "The Base.vn calendar format could not be read.")
        case .cancelled: t("Đã hủy làm mới.", "Refresh cancelled.")
        case .failed: t("Không thể đồng bộ Base.vn.", "Could not sync Base.vn.")
        case .success: t("Đã làm mới dữ liệu.", "Attendance refreshed.")
        default: nil
        }
    }
}
