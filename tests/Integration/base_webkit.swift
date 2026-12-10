import AppKit
import Foundation
import GuardCore
import WebKit

@main
struct BaseWebKitProbe {
    struct Failure: Error { let reason: String }

    @MainActor
    static func main() async throws {
        let arguments = CommandLine.arguments
        guard arguments.count >= 3, let id = UUID(uuidString: arguments[2]) else {
            throw Failure(reason: "Usage: base-webkit MODE PROFILE [LOOPBACK_ORIGIN]")
        }
        let session = BaseSessionManager(identifier: id)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        switch arguments[1] {
        case "migration":
            try await verifyLegacyMigration()
        case "correlation":
            try await verifyMismatchedReply()
        case "production":
            let browser = BaseWebViewProvider(session: session, interactive: true)
            browser.load()
            for _ in 0..<80 {
                if browser.webView.url?.host == "account.base.vn",
                   browser.webView.url?.path == "/a/login", !browser.webView.isLoading, browser.captchaFrameRequested { break }
                try await Task.sleep(for: .milliseconds(250))
            }
            guard browser.webView.url?.host == "account.base.vn",
                  browser.webView.url?.path == "/a/login", !browser.webView.isLoading, browser.captchaFrameRequested else {
                throw Failure(reason: "Public Base login did not finish")
            }
            print("Interactive navigation reached Base Account and allowed reCAPTCHA; iframe HTTP success: \(browser.captchaFrameFinished)")
            let stage = try await check(session, page: BaseVNProvider().page).0
            guard stage == .authenticationRequired else { throw Failure(reason: "Production redirect classification: \(stage)") }
        case "disconnect":
            await session.disconnect()
            print("Cleared website data in the isolated WebKit profile")
        default:
            guard arguments.count == 4,
                  let origin = URL(string: arguments[3]), origin.host == "127.0.0.1" else {
                throw Failure(reason: "Fixture probe requires a loopback URL")
            }
            let path = arguments[1]
            if path == "onboarding" {
                try await verifyOnboarding(session, origin: origin)
                return
            }
            if path == "login" || path.hasPrefix("auth-") {
                try await verifyInteractiveLogin(session, origin: origin,
                                                 mode: path == "login" ? "" : String(path.dropFirst(5)))
                return
            }
            let (stage, saved) = try await check(session, page: origin.appendingPathComponent(path),
                                                 timeout: path == "slow" ? .milliseconds(500) : .seconds(18),
                                                 cancel: path == "cancel", processExit: path == "process")
            let expected: AttendanceSyncStage = switch path {
            case "me", "out", "empty", "loading": .success
            case "invalid": .unsupportedDOM
            case "auth": .authenticationRequired
            case "forbidden": .accessDenied
            case "offline": .networkUnavailable
            case "slow": .timeout
            case "cancel": .cancelled
            case "process": .webProcessTerminated
            default: .failed
            }
            guard stage == expected else { throw Failure(reason: "\(path): expected \(expected), received \(stage)") }
            if ["me", "out", "empty", "loading"].contains(path) {
                let records = saved?.records ?? [:]
                let openDay = WorkDay(rawValue: "2015-11-19")!
                let blankDay = WorkDay(rawValue: "2015-11-20")!
                guard records[blankDay]?.punches.isEmpty == true,
                      records[openDay]?.completed == (path == "out"),
                      (records[openDay]?.checkIn == nil) == (path == "empty")
                else { throw Failure(reason: "Unexpected attendance contract") }
            }
        }
    }

    @MainActor
    static func verifyOnboarding(_ session: BaseSessionManager, origin: URL) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let domain = "vn.clockoutguard.probe.onboarding." + UUID().uuidString
        let defaults = UserDefaults(suiteName: domain)!
        defaults.set(session.identifier.uuidString, forKey: "native-base-profile")
        defer {
            defaults.removePersistentDomain(forName: domain)
            try? FileManager.default.removeItem(at: directory)
        }
        let repository = JSONAttendanceRepository(directory: directory)
        let model = Model(repository: repository, defaults: defaults)
        defer { model.stopScheduling() }
        await model.reload()
        func verify(_ path: String) async throws {
            model.startNativeSync(BaseWebViewProvider(session: session, page: origin.appendingPathComponent(path)))
            for _ in 0..<160 where model.refreshPending { try await Task.sleep(for: .milliseconds(100)) }
            guard !model.refreshPending else { throw Failure(reason: "Onboarding fixture did not finish") }
        }
        guard model.onboardingRoute == .welcome,
              !model.finishOnboarding(shift: Schedule().shift, weekdays: Schedule().weekdays)
        else { throw Failure(reason: "Fresh onboarding skipped verification") }
        try await verify("invalid")
        guard model.nativeStage == .unsupportedDOM, model.onboardingRoute == .welcome, model.lastSync == nil
        else { throw Failure(reason: "Invalid calendar advanced onboarding") }
        try await verify("me")
        let saved = try JSONAttendanceRepository(
            directory: directory.appendingPathComponent("NativeBase/" + session.identifier.uuidString)).load()
        guard model.nativeStage == .success, model.onboardingRoute == .setup, !saved.records.isEmpty
        else { throw Failure(reason: "Verified save did not advance onboarding") }
        let reopened = Model(repository: repository, defaults: defaults)
        defer { reopened.stopScheduling() }
        guard reopened.onboardingRoute == .setup else { throw Failure(reason: "Interrupted setup did not resume") }
        let custom = ShiftOverride(start: 545, end: 1070, overnight: false)
        guard model.finishOnboarding(shift: custom, weekdays: [2, 3, 4, 5])
        else { throw Failure(reason: "Valid setup could not finish") }
        let updated = Model(repository: repository, defaults: defaults)
        defer { updated.stopScheduling() }
        await updated.reload()
        guard updated.onboardingRoute == .dashboard, updated.preferences.schedule.shift == custom, updated.lastSync != nil
        else { throw Failure(reason: "Reopen lost saved attendance or settings") }
        try await verify("auth")
        guard model.nativeStage == .authenticationRequired, model.onboardingRoute == .dashboard,
              model.needsNativeReconnect, model.lastSync != nil
        else { throw Failure(reason: "Expired connection lost onboarding or cached attendance") }
        print("Onboarding waits for a verified save, resumes setup, and preserves settings and attendance after expiry")
    }

    @MainActor
    static func verifyInteractiveLogin(_ session: BaseSessionManager, origin: URL, mode: String) async throws {
        var route = URLComponents(url: origin.appendingPathComponent("login"), resolvingAgainstBaseURL: false)!
        route.query = mode
        let browser = BaseWebViewProvider(session: session, interactive: true, page: origin.appendingPathComponent("me"),
                                          authenticationTimeout: ["hang", "script", "cancel"].contains(mode)
                                              ? .milliseconds(900) : .seconds(6))
        defer { browser.stop() }
        let coordinator = AttendanceSyncCoordinator(timeout: .seconds(4))
        var outcome: AttendanceSyncStage?
        var saved = false
        browser.interactiveFailure = { outcome = $0 }
        coordinator.didChange = { if !$0.inProgress { outcome = $0 } }
        browser.didNavigate = {
            coordinator.start(browser, requestID: browser.authenticationRequestID) { message in
                saved = !message.records.isEmpty
            }
        }
        defer { browser.didNavigate = nil }
        browser.webView.load(URLRequest(url: route.url!))
        for _ in 0..<50 where browser.webView.title != "Fixture sign-in" {
            try await Task.sleep(for: .milliseconds(100))
        }
        guard browser.webView.title == "Fixture sign-in" else { throw Failure(reason: "Fixture sign-in did not load") }
        if mode == "cancel" {
            _ = try await browser.webView.evaluateJavaScript("document.forms[0].requestSubmit()")
            try await Task.sleep(for: .milliseconds(150))
            browser.closeAuthentication()
            try await Task.sleep(for: .seconds(1))
            guard outcome == nil, !saved else { throw Failure(reason: "Closed auth continued") }
            print("Closing sign-in did not verify attendance")
            return
        }
        let action = mode == "blocked" ? "document.querySelector('a').click()" : "document.forms[0].requestSubmit()"
        _ = try await browser.webView.evaluateJavaScript(action)
        let expected: AttendanceSyncStage = switch mode {
        case "wrong": .invalidCredentials
        case "hang": .authenticationTimeout
        case "script": .javaScriptFailure
        case "blocked": .redirectBlocked
        default: .success
        }
        for _ in 0..<65 where outcome == nil {
            try await Task.sleep(for: .milliseconds(100))
        }
        guard outcome == expected, saved == (expected == .success),
              mode != "popup" || browser.popupOpened else {
            throw Failure(reason: "Interactive \(mode) returned \(String(describing: outcome))")
        }
        print("Interactive \(mode.isEmpty ? "login" : mode): \(expected.rawValue)")
        if saved { try await Task.sleep(for: .seconds(2)) }
    }

    @MainActor
    static func verifyLegacyMigration() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let repository = JSONAttendanceRepository(directory: directory)
        let domain = "vn.clockoutguard.probe.preferences." + UUID().uuidString
        let defaults = UserDefaults(suiteName: domain)!
        defer {
            defaults.removePersistentDomain(forName: domain)
            try? FileManager.default.removeItem(at: directory)
        }
        let now = Date()
        let schedule = Schedule()
        let day = WorkDay(now, in: schedule.calendar)
        let cached = AttendanceRecord(day: day, punches: [Punch(checkIn: now.addingTimeInterval(-60), checkOut: nil)],
                                      verifiedAt: now)
        defaults.set(false, forKey: "native-base-enabled")
        defaults.set(try JSONEncoder().encode(Set([day])), forKey: "history-v2")
        _ = try repository.update {
            $0.records[day] = cached
            $0.lastSuccess = now
            $0.lastContact = now
            $0.refreshRequestedAt = now
            $0.refreshRequestID = UUID()
        }
        let model = Model(repository: repository, defaults: defaults)
        defer { model.stopScheduling() }
        await model.reload()
        guard defaults.object(forKey: "native-base-enabled") == nil, model.needsBaseConnection,
              model.lastSync == nil, model.result.status == .unknown, model.showsCachedRecord,
              model.result.record == cached, model.history.contains(day)
        else { throw Failure(reason: "Legacy preferences or display-only cache migration failed") }
        let preserved = try repository.load()
        guard preserved.records[day] == cached, preserved.refreshRequestID == nil,
              preserved.refreshRequestedAt == nil else { throw Failure(reason: "Legacy refresh was not retired safely") }
        _ = try repository.update { $0.records = [:] }
        let reopened = Model(repository: repository, defaults: defaults)
        defer { reopened.stopScheduling() }
        await reopened.reload()
        guard reopened.result.record == cached, reopened.result.status == .unknown else {
            throw Failure(reason: "A late bridge write changed the migrated cache")
        }
        let profileID = defaults.string(forKey: "native-base-profile")!
        let native = JSONAttendanceRepository(directory: directory.appendingPathComponent("NativeBase/" + profileID))
        _ = try native.update {
            $0.records[day] = AttendanceRecord(day: day, punches: [], verifiedAt: now)
            $0.lastSuccess = now
        }
        await reopened.reload()
        guard reopened.result.record?.punches.isEmpty == true,
              reopened.result.status == .unknown, reopened.lastSync == now else {
            throw Failure(reason: "Migrated punches overrode an empty native observation")
        }
        print("Migrated legacy preferences and display cache; retired pending requests and preserved history")
    }

    @MainActor
    private final class WrongRequestProvider: NativeAttendanceProvider {
        func read(requestID: UUID, stage: @escaping (AttendanceSyncStage) -> Void) async throws -> NativeMessage {
            stage(.parsing)
            let now = Date()
            let body: [String: Any] = ["kind": "snapshot", "version": 1, "provider": ProviderID.baseVN.rawValue,
                                      "observedAt": now.timeIntervalSince1970, "requestId": UUID().uuidString,
                                      "rows": [] as [String]]
            return try NativeMessage(data: JSONSerialization.data(withJSONObject: body), now: now)
        }
        func stop() {}
    }

    @MainActor
    static func verifyMismatchedReply() async throws {
        let coordinator = AttendanceSyncCoordinator(timeout: .seconds(2))
        var saved = false
        coordinator.start(WrongRequestProvider()) { _ in saved = true }
        for _ in 0..<40 where coordinator.state.inProgress {
            try await Task.sleep(for: .milliseconds(50))
        }
        guard coordinator.state == .failed, !saved else { throw Failure(reason: "Uncorrelated result was accepted") }
        print("Mismatched request ID was rejected before saving")
    }

    @MainActor
    static func check(_ session: BaseSessionManager, page: URL, timeout: Duration = .seconds(18),
                      cancel: Bool = false, processExit: Bool = false) async throws -> (AttendanceSyncStage, SyncSnapshot?) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let repository = JSONAttendanceRepository(directory: directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let coordinator = AttendanceSyncCoordinator(timeout: timeout)
        var saved: SyncSnapshot?
        let provider = BaseWebViewProvider(session: session, page: page)
        coordinator.start(provider) {
            message in saved = try repository.update { message.merge(into: &$0, at: Date()) }
        }
        // A second start must neither replace the active provider nor execute its save callback.
        coordinator.start(BaseWebViewProvider(session: session, page: page)) {
            _ in throw Failure(reason: "Duplicate refresh persisted")
        }
        if cancel { coordinator.cancel() }
        if processExit {
            try await Task.sleep(for: .milliseconds(200))
            provider.webViewWebContentProcessDidTerminate(provider.webView)
        }
        for _ in 0..<210 where coordinator.state.inProgress {
            try await Task.sleep(for: .milliseconds(100))
        }
        guard !coordinator.state.inProgress else { throw Failure(reason: "Refresh did not terminate") }
        if coordinator.state == .timeout { try await Task.sleep(for: .seconds(3)) }
        if coordinator.state != .success, saved != nil { throw Failure(reason: "Failed refresh persisted") }
        print("\(page.path): \(coordinator.state.rawValue)")
        return (coordinator.state, saved)
    }
}
