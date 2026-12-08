import AppKit
import GuardCore
import os
import WebKit

/// An app-owned profile keeps sign-in separate from browsers and other WebKit data.
@MainActor
struct BaseSessionManager {
    let identifier: UUID

    func makeView() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.websiteDataStore = WKWebsiteDataStore(forIdentifier: identifier)
        return WKWebView(frame: NSRect(x: 0, y: 0, width: 960, height: 700), configuration: configuration)
    }

    func disconnect() async {
        let store = WKWebsiteDataStore(forIdentifier: identifier)
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
    }
}

@MainActor
final class BaseWebViewProvider: NSObject, NativeAttendanceProvider, WKNavigationDelegate, WKUIDelegate, NSWindowDelegate {
    private let page: URL
    private let log = Logger(subsystem: "vn.clockoutguard", category: "NativeBase")
    private let view: WKWebView
    private let interactive: Bool
    private let authenticationTimeout: Duration
    private var authenticationDeadline: Task<Void, Never>?
    private var submitting = false
    private(set) var captchaFrameRequested = false
    private var submitScriptFailed = false
    private var submittedNavigation = false
    private var authenticationEnded = false
    private var checkingAccountLanding = false
    private var popup: NSWindow?
    private let profileID: UUID
    private(set) var authenticationRequestID = UUID()
    private var syncRequestID: UUID?
    var authenticationProgress: (() -> Void)?
    var captchaFrameFinished = false
    var popupOpened = false
    private var ready = false
    private var failure: AttendanceSyncStage?
    private var revision = 0
    var didNavigate: (() -> Void)?
    var interactiveFailure: ((AttendanceSyncStage) -> Void)?
    var webView: WKWebView { view }

    init(session: BaseSessionManager, interactive: Bool = false, page: URL = BaseVNProvider().page,
         authenticationTimeout: Duration = .seconds(30)) {
        profileID = session.identifier
        self.authenticationTimeout = authenticationTimeout
        self.page = page
        self.interactive = interactive
        view = session.makeView()
        super.init()
        view.navigationDelegate = self
        view.uiDelegate = self
        if interactive {
            let controller = view.configuration.userContentController
            controller.add(LoginObserver(self), name: "clockOutLoginEvent")
            controller.addUserScript(WKUserScript(source: Self.loginObserver, injectionTime: .atDocumentStart,
                                                   forMainFrameOnly: true))
        }
    }

    func restartAuthentication() {
        authenticationDeadline?.cancel()
        authenticationRequestID = UUID()
        authenticationEnded = false
        submitting = false
        checkingAccountLanding = false
        captchaFrameRequested = false
        submitScriptFailed = false
        submittedNavigation = false
        syncRequestID = nil
        popup?.close()
        authenticationProgress?()
        load()
    }

    func load() {
        if interactive { armAuthenticationDeadline() }
        failure = nil
        ready = false
        view.load(URLRequest(url: page, cachePolicy: .reloadIgnoringLocalCacheData))
    }

    func stop() {
        authenticationDeadline?.cancel()
        authenticationDeadline = nil
        view.stopLoading()
        popup?.close()
    }

    func closeAuthentication() {
        trace("auth_window_closed", view.url)
        stop()
    }

    private func armAuthenticationDeadline() {
        guard authenticationDeadline == nil else { return }
        authenticationDeadline = Task { [weak self, authenticationTimeout] in
            do { try await Task.sleep(for: authenticationTimeout) } catch { return }
            guard let self else { return }
            let phase = submittedNavigation ? "waiting_for_redirect"
                : (submitting ? "waiting_for_submit_navigation" : "loading_login_page")
            trace("authentication_timeout", view.url, detail: phase)
            stop()
            reportAuthenticationFailure(submitScriptFailed ? .javaScriptFailure : .authenticationTimeout)
        }
    }

    private func beginSubmission() {
        guard !submitting else { return }
        if authenticationEnded {
            authenticationRequestID = UUID()
            syncRequestID = nil
            authenticationEnded = false
        }
        submitting = true
        submitScriptFailed = false
        failure = nil
        authenticationProgress?()
        trace("login_submit", view.url)
        armAuthenticationDeadline()
    }

    private func reportAuthenticationFailure(_ stage: AttendanceSyncStage) {
        authenticationDeadline?.cancel()
        authenticationDeadline = nil
        submitting = false
        checkingAccountLanding = false
        submittedNavigation = false
        authenticationEnded = true
        failure = stage
        trace("auth_outcome", view.url, detail: stage.rawValue)
        interactiveFailure?(stage)
    }

    func read(requestID: UUID, stage: @escaping (AttendanceSyncStage) -> Void) async throws -> NativeMessage {
        guard let path = Bundle.main.url(forResource: "BaseCalendar-v1", withExtension: "js"),
              let parser = try? String(contentsOf: path, encoding: .utf8) else { throw AttendanceSyncStage.javaScriptFailure }
        syncRequestID = requestID
        if !interactive { load() }
        stage(.loading)

        // Retry transient render states only inside the coordinator's bounded request.
        var unsupportedSince: ContinuousClock.Instant?
        var lastDiagnostic: String?
        var startedReading = false
        while true {
            try Task.checkCancellation()
            if let failure { throw failure }
            if ready, isAttendancePage(view.url) {
                if !startedReading {
                    stage(.waitingForCalendar)
                    startedReading = true
                }
                let revision = self.revision
                let parsingStarted = ContinuousClock.now
                let reading: Any?
                do {
                    reading = try await view.callAsyncJavaScript(
                    parser + """
                    \nif (location.protocol !== expectedProtocol || location.hostname !== expectedHost
                        || location.port !== expectedPort
                        || (location.pathname !== expectedPath && location.pathname !== expectedPath + '/'))
                      return JSON.stringify({issue: 'sessionExpired'});
                    return JSON.stringify(ClockOutCalendar.read(document));
                    """, arguments: ["expectedProtocol": (page.scheme ?? "") + ":",
                                      "expectedHost": page.host ?? "", "expectedPath": page.path,
                                      "expectedPort": page.port.map(String.init) ?? ""],
                    in: nil, contentWorld: .world(name: "ClockOutBaseCalendar"))
                } catch {
                    try Task.checkCancellation()
                    if let failure { throw failure }
                    if revision != self.revision { continue }
                    let code = (error as NSError).code
                    trace("parser_javascript", view.url, detail: String(code))
                    throw AttendanceSyncStage.javaScriptFailure
                }
                try Task.checkCancellation()
                guard revision == self.revision, isAttendancePage(view.url) else { continue }
                guard let string = reading as? String, string.utf8.count <= NativeFrame.maxSize,
                      var result = try JSONSerialization.jsonObject(with: Data(string.utf8)) as? [String: Any] else {
                    throw AttendanceSyncStage.unsupportedDOM
                }
                let diagnostic = result["calendarDiagnostic"] as? String
                if diagnostic != lastDiagnostic {
                    lastDiagnostic = diagnostic
                    unsupportedSince = nil
                    if let diagnostic, diagnostic.count <= 64,
                       diagnostic.utf8.allSatisfy({ (97...122).contains($0) || $0 == 95 }) {
                        log.info("requestId=\(requestID.uuidString, privacy: .public) parser=\(diagnostic, privacy: .public)")
                    }
                }
                if let rows = result["rows"] as? [[String: Any]], !rows.isEmpty {
                    stage(.parsing)
                    let elapsed = parsingStarted.duration(to: .now).components
                    let parserMs = elapsed.seconds * 1_000 + elapsed.attoseconds / 1_000_000_000_000_000
                    log.info("requestId=\(requestID.uuidString, privacy: .public) parserMs=\(parserMs, privacy: .public)")
                    let now = Date()
                    result = ["rows": rows, "version": 1, "provider": ProviderID.baseVN.rawValue,
                              "kind": "snapshot", "observedAt": now.timeIntervalSince1970,
                              "requestId": requestID.uuidString]
                    do {
                        return try NativeMessage(data: JSONSerialization.data(withJSONObject: result), now: now)
                    } catch {
                        throw AttendanceSyncStage.unsupportedDOM
                    }
                }
                if result["issue"] as? String == SyncIssue.sessionExpired.rawValue {
                    throw AttendanceSyncStage.authenticationRequired
                }
                if result["loading"] as? Bool == true {
                    unsupportedSince = nil
                } else {
                    let first = unsupportedSince ?? .now
                    unsupportedSince = first
                    // A late application shell may not yet expose busy markers or a calendar root.
                    let grace: Duration = diagnostic == "calendar_not_found" || diagnostic == "month_header_missing"
                        ? .seconds(12) : .seconds(5)
                    if first.duration(to: .now) >= grace { throw AttendanceSyncStage.unsupportedDOM }
                }
            }
            try await Task.sleep(for: .milliseconds(400))
        }
    }

    private func isAttendancePage(_ url: URL?) -> Bool {
        guard let url, url.scheme == page.scheme, url.host == page.host, url.port == page.port,
              url.user == nil, url.password == nil else { return false }
        return url.path == page.path || url.path == page.path + "/"
    }

    private static func isHTTPS(_ url: URL) -> Bool {
        url.scheme == "https" && url.user == nil && url.password == nil && (url.port == nil || url.port == 443)
    }

    private static func isSignIn(_ url: URL) -> Bool {
        guard isHTTPS(url), let host = url.host else { return false }
        return ["account.base.vn", "accounts.google.com", "login.microsoftonline.com", "login.microsoft.com",
                "login.live.com"].contains(host)
            || (host == "checkin.base.vn" && ["/login", "/signin", "/a/login"].contains(url.path))
    }

    private func fixtureOrigin(_ url: URL?) -> Bool {
        guard page.host == "127.0.0.1", let url else { return false }
        return url.scheme == page.scheme && url.host == page.host && url.port == page.port
    }

    private static func captchaURL(_ url: URL) -> Bool {
        isHTTPS(url) && url.host == "www.google.com" && url.path.hasPrefix("/recaptcha/")
    }

    private func allowsTop(_ url: URL) -> Bool {
        isAttendancePage(url) || fixtureOrigin(url) || Self.isSignIn(url)
            || (Self.isHTTPS(url) && url.host == "checkin.base.vn" && url.path == "/")
    }

    private func safeRoute(_ url: URL?) -> (host: String, route: String) {
        guard let url else { return ("none", "none") }
        if isAttendancePage(url) { return (url.host ?? "none", "attendance") }
        if fixtureOrigin(url) { return ("loopback", "fixture") }
        if Self.captchaURL(url) { return ("www.google.com", "captcha") }
        guard Self.isHTTPS(url), let host = url.host else { return ("unapproved", "other") }
        if host == "account.base.vn" {
            if ["/a/login", "/a/a/login", "/login"].contains(url.path) { return (host, "login") }
            return (host, "account")
        }
        if host == "checkin.base.vn" { return (host, "checkin") }
        return Self.isSignIn(url) ? (host, "identity") : ("unapproved", "other")
    }

    private func trace(_ event: String, _ url: URL?, detail: String = "") {
        let id = (syncRequestID ?? authenticationRequestID).uuidString
        let route = safeRoute(url)
        log.info("requestId=\(id, privacy: .public) event=\(event, privacy: .public) host=\(route.host, privacy: .public) route=\(route.route, privacy: .public) code=\(detail, privacy: .public)")
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .cancel }
        if interactive {
            if let target = action.targetFrame, !target.isMainFrame {
                let source = action.sourceFrame.securityOrigin.host
                if Self.captchaURL(url), ["account.base.vn", "www.google.com"].contains(source) {
                    captchaFrameRequested = true
                    trace("captcha_frame_allowed", url)
                    return .allow
                }
                if Self.isSignIn(url) || fixtureOrigin(url) { return .allow }
                return .cancel
            }
            let allowed = allowsTop(url)
            trace("navigation_policy", url, detail: allowed ? "allow" : "block")
            if allowed, action.request.httpMethod == "POST", webView === view {
                beginSubmission()
                submittedNavigation = true
            }
            if !allowed {
                reportAuthenticationFailure(safeRoute(webView.url).route == "identity" ? .unsupportedSSO : .redirectBlocked)
            }
            return allowed ? .allow : .cancel
        }
        guard action.targetFrame?.isMainFrame == true else { return .cancel }
        let allowed = isAttendancePage(url) && action.request.httpMethod == "GET"
        trace("navigation_policy", url, detail: allowed ? "allow" : "block")
        guard allowed else {
            failure = Self.isSignIn(url) ? .authenticationRequired : .redirectBlocked
            if failure == .authenticationRequired { trace("authentication_redirect", url) }
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard let http = response.response as? HTTPURLResponse else { return .allow }
        if !response.isForMainFrame {
            if let url = http.url, Self.captchaURL(url), (200..<300).contains(http.statusCode) {
                captchaFrameFinished = true
                trace("captcha_frame_response", url, detail: String(http.statusCode))
            }
            return .allow
        }
        trace("http_response", http.url, detail: String(http.statusCode))
        let outcome: AttendanceSyncStage
        switch http.statusCode {
        case 200..<300: return .allow
        case 401:
            let authRoute = safeRoute(http.url).route
            outcome = interactive && submitting && ["login", "fixture"].contains(authRoute)
                ? .invalidCredentials : .authenticationRequired
        case 400 where interactive && safeRoute(http.url).route == "identity",
             403 where interactive && safeRoute(http.url).route == "identity": outcome = .unsupportedSSO
        case 403: outcome = .accessDenied
        case 429, 500...599: outcome = .networkUnavailable
        default: outcome = .failed
        }
        failure = outcome
        if interactive {
            reportAuthenticationFailure(outcome)
            return .allow
        }
        return .cancel
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        trace("navigation_start", webView.url)
        if webView === view {
            revision += 1
            ready = false
            if interactive { failure = nil }
        }
    }

    func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
        trace("navigation_redirect", webView.url)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        trace("navigation_finish", webView.url)
        if webView === view { ready = true }
        guard interactive, failure == nil else { return }
        if isAttendancePage(webView.url) {
            if webView !== view {
                popup?.close()
                load()
                return
            }
            authenticationDeadline?.cancel()
            authenticationDeadline = nil
            submitting = false
            didNavigate?()
        } else if submitting, safeRoute(webView.url).route == "account", !checkingAccountLanding {
            checkingAccountLanding = true
            load()
        } else if webView === view && !submitting {
            authenticationDeadline?.cancel()
            authenticationDeadline = nil
        } else if webView === view, (checkingAccountLanding || submittedNavigation),
                  safeRoute(view.url).route == "login" {
            trace("login_page_returned", view.url)
            reportAuthenticationFailure(.authenticationRequired)
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        noteFailure(error, url: webView.url)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        noteFailure(error, url: webView.url)
    }

    private func noteFailure(_ error: Error, url: URL?) {
        let error = error as NSError
        trace("navigation_failure", url, detail: String(error.code))
        guard failure == nil, !(error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled) else { return }
        let outcome: AttendanceSyncStage
        if error.domain == NSURLErrorDomain {
            switch error.code {
            case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorCannotFindHost,
                NSURLErrorCannotConnectToHost, NSURLErrorDNSLookupFailed, NSURLErrorTimedOut:
                outcome = .networkUnavailable
            default: outcome = .failed
            }
        } else {
            outcome = .failed
        }
        failure = outcome
        if interactive { reportAuthenticationFailure(outcome) }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        trace("web_process_terminated", webView.url)
        failure = .webProcessTerminated
        if interactive { reportAuthenticationFailure(.webProcessTerminated) }
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard interactive, webView === view, let url = action.request.url else { return nil }
        let allowed = action.sourceFrame.isMainFrame && allowsTop(url) && popup == nil
            && configuration.websiteDataStore.identifier == profileID
        trace("popup", url, detail: allowed ? "allow" : "block")
        guard allowed else {
            reportAuthenticationFailure(.unsupportedSSO)
            return nil
        }
        beginSubmission()
        let child = WKWebView(frame: NSRect(x: 0, y: 0, width: 720, height: 650), configuration: configuration)
        child.navigationDelegate = self
        child.uiDelegate = self
        let window = NSWindow(contentRect: child.frame, styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "Base.vn"
        window.delegate = self
        window.contentView = child
        window.center()
        popup = window
        popupOpened = true
        window.makeKeyAndOrderFront(nil)
        return child
    }

    func webViewDidClose(_ webView: WKWebView) {
        if popup?.contentView === webView { popup?.close() }
    }

    func windowWillClose(_ notification: Notification) {
        if let child = popup?.contentView as? WKWebView {
            child.stopLoading()
            child.navigationDelegate = nil
            child.uiDelegate = nil
        }
        popup?.contentView = nil
        popup = nil
    }

    private final class LoginObserver: NSObject, WKScriptMessageHandler {
        weak var owner: BaseWebViewProvider?
        init(_ owner: BaseWebViewProvider) { self.owner = owner }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            owner?.handleLoginEvent(message)
        }
    }

    private func handleLoginEvent(_ message: WKScriptMessage) {
        let origin = message.frameInfo.securityOrigin
        guard message.frameInfo.isMainFrame, message.webView === view,
              (origin.protocol == "https" && origin.host == "account.base.vn" && [0, 443].contains(origin.port))
                || fixtureOrigin(message.frameInfo.request.url),
              let event = message.body as? String else { return }
        switch event {
        case "submit": beginSubmission()
        case "script_error", "captcha_resource_error":
            trace(event, view.url)
            if submitting { submitScriptFailed = true }
            if event == "captcha_resource_error" { reportAuthenticationFailure(.javaScriptFailure) }
        default: break
        }
    }

    // This observer sends only fixed event names. It never reads input values, URL queries or exception text.
    private static let loginObserver = """
    (() => {
      if (location.hostname !== 'account.base.vn' && location.hostname !== '127.0.0.1') return;
      const report = code => window.webkit.messageHandlers.clockOutLoginEvent.postMessage(code);
      const signInForm = form => form instanceof HTMLFormElement && !!form.querySelector('input[type=password]');
      document.addEventListener('submit', event => {
        if (event.isTrusted && signInForm(event.target)) report('submit');
      }, true);
      document.addEventListener('click', event => {
        const button = event.target instanceof Element
          ? event.target.closest('button, input[type=submit], .submit[onclick^="Account.login"]') : null;
        if (event.isTrusted && button && (button.type === 'submit' || button.matches('.submit[onclick^="Account.login"]'))
            && signInForm(button.closest('form'))) report('submit');
      }, true);
      document.addEventListener('keydown', event => {
        if (event.isTrusted && event.key === 'Enter' && event.target instanceof HTMLInputElement
            && signInForm(event.target.form)) report('submit');
      }, true);
      window.addEventListener('error', event => {
        if (event instanceof ErrorEvent) report('script_error');
        else if (event.target instanceof HTMLScriptElement) {
          const url = new URL(event.target.src, location.href);
          if (url.hostname === 'www.google.com' && url.pathname === '/recaptcha/api.js') report('captcha_resource_error');
        }
      }, true);
      window.addEventListener('unhandledrejection', () => report('script_error'));
    })();
    """

    func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
                 initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision {
        .deny
    }
}

@MainActor
final class BaseAuthenticationService: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var provider: BaseWebViewProvider?
    private var statusLabel: NSTextField?
    private var lastRequestID: UUID?
    var requestID: UUID? { provider?.authenticationRequestID ?? lastRequestID }
    var onClose: (() -> Void)?

    func show(session: BaseSessionManager, title: String, retryTitle: String, initialStatus: String,
              status: @escaping (AttendanceSyncStage) -> String, progress: @escaping () -> Void,
              failure: @escaping (AttendanceSyncStage) -> Void, verify: @escaping (BaseWebViewProvider) -> Void) {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return
        }
        let provider = BaseWebViewProvider(session: session, interactive: true)
        provider.authenticationProgress = { [weak self] in
            self?.setStatus(initialStatus)
            progress()
        }
        provider.interactiveFailure = { [weak self] stage in
            self?.setStatus(status(stage))
            failure(stage)
        }
        provider.didNavigate = { [weak provider] in
            if let provider { verify(provider) }
        }
        self.provider = provider
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 700),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = title
        window.isReleasedWhenClosed = false
        window.delegate = self
        let label = NSTextField(wrappingLabelWithString: initialStatus)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        let retry = NSButton(title: retryTitle, target: self, action: #selector(retryAuthentication))
        retry.setContentHuggingPriority(.required, for: .horizontal)
        let toolbar = NSStackView(views: [label, retry])
        toolbar.edgeInsets = NSEdgeInsets(top: 6, left: 12, bottom: 6, right: 12)
        toolbar.orientation = .horizontal
        let content = NSStackView(views: [toolbar, provider.webView])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 0
        provider.webView.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        toolbar.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        window.contentView = content
        statusLabel = label
        window.center()
        self.window = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        provider.load()
    }

    func setStatus(_ value: String) { statusLabel?.stringValue = value }

    @objc private func retryAuthentication() { provider?.restartAuthentication() }

    func close() { window?.close() }

    func windowWillClose(_ notification: Notification) {
        lastRequestID = provider?.authenticationRequestID
        provider?.closeAuthentication()
        provider = nil
        statusLabel = nil
        window?.contentView = nil
        window = nil
        onClose?()
    }
}
