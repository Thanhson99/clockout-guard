import AppKit
import Darwin
import CoreServices
import GuardCore
import os
import SwiftUI
import UserNotifications

@main
@MainActor
struct Entry {
    static func main() {
        let probe = CommandLine.arguments.contains("--termination-probe")
        let repo = probe ? nil : try? JSONAttendanceRepository.local()
        let app = NSApplication.shared
        if !probe && app.activationPolicy() != .accessory { app.setActivationPolicy(.accessory) }
        let delegate = Controller(repository: repo, visualProbe: visualProbeURL())
        guard delegate.claimInstance(in: repo?.directory) else { return }
        app.delegate = delegate
        app.run()
        withExtendedLifetime(delegate) {}
    }

    private static func visualProbeURL() -> URL? {
        let arguments = CommandLine.arguments
        guard Bundle.main.bundleIdentifier?.hasPrefix("vn.clockoutguard.probe.") == true,
              let index = arguments.firstIndex(of: "--visual-ux-probe"), arguments.indices.contains(index + 1),
              let isolatedHome = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"],
              isolatedHome == arguments[index + 1] else { return nil }
        return URL(fileURLWithPath: isolatedHome, isDirectory: true)
    }
}

@MainActor
final class Controller: NSObject, NSApplicationDelegate, NSWindowDelegate, UNUserNotificationCenterDelegate {
    let model: Model
    private let popover = NSPopover()
    private let visualProbe: URL?
    private let probePreferenceDomain: String?
    private let sessionLog = Logger(subsystem: "vn.clockoutguard", category: "SessionEnd")
    private let probeLog = Logger(subsystem: "vn.clockoutguard", category: "TerminationProbe")
    private var item: NSStatusItem?
    private var onboarding: NSWindow?
    private var settings: NSWindow?
    private var history: NSWindow?
    private var reminderPanel: NSPanel?
    private var reminderPreviewPanel: NSPanel?
    private let reminderPanelWidth: CGFloat = 720
    private let reminderPreviewSelection = ReminderPreviewSelection()
    private var reminderContentHeight: CGFloat = 260
    private var reminderPreviewHeight: CGFloat = 330
    private var guardWindow: NSWindow?
    private var guardTestWindow: NSWindow?
    private var sessionEndTimer: Timer?
    private var instanceLock: Int32 = -1
    private var pendingSessionRequest: SessionEnd?
    private lazy var statusMark: NSImage? = {
        let image = Bundle.main.url(forResource: "StatusMark", withExtension: "pdf").flatMap(NSImage.init(contentsOf:))
            ?? NSImage(systemSymbolName: "clock", accessibilityDescription: nil)
        image?.size = NSSize(width: 18, height: 18)
        image?.isTemplate = true
        return image
    }()
    private var onboardingProbe: Bool {
        visualProbe != nil && CommandLine.arguments.contains("--onboarding-ux-probe")
    }

    private var headlessProbe: Bool {
        model.terminationProbe && CommandLine.arguments.contains("--headless-probe")
    }

    init(repository: JSONAttendanceRepository?, visualProbe: URL? = nil) {
        let domain = visualProbe.map { _ in "vn.clockoutguard.visual-probe." + UUID().uuidString }
        probePreferenceDomain = domain
        model = Model(repository: repository, defaults: domain.flatMap(UserDefaults.init(suiteName:)) ?? .standard,
                      reminderPresentationProbe: visualProbe != nil)
        self.visualProbe = visualProbe
    }

    func claimInstance(in directory: URL?) -> Bool {
        guard let directory else { return true }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
        } catch { return true }
        instanceLock = open(directory.appendingPathComponent("app.lock").path,
                            O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard instanceLock >= 0 else { return true }
        guard flock(instanceLock, LOCK_EX | LOCK_NB) == 0 else { return false }
        return true
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        ProcessInfo.processInfo.disableSuddenTermination()
        popover.behavior = .transient
        popover.animates = false
        popover.contentSize = NSSize(width: Dashboard.width, height: 340)
        installPopoverContent()
        model.onPresentationChange = { [weak self] in self?.applyPresentation() }
        model.onAttendanceChange = { [weak self] in self?.updateIcon() }
        model.onReminderPresentationChange = { [weak self] visible in
            if visible { self?.showReminderPanel() }
            else { self?.reminderPanel?.orderOut(nil) }
        }
        applyPresentation()
        if model.terminationProbe {
            recordProbe("launch", decision: "none")
            if !headlessProbe { showPopover() }
            if headlessProbe, let index = CommandLine.arguments.firstIndex(of: "--menu-ux-probe"),
               CommandLine.arguments.indices.contains(index + 1) {
                let report = URL(fileURLWithPath: CommandLine.arguments[index + 1])
                Task { await self.probeMenu(at: report) }
            }
            return
        }
        if CommandLine.arguments.contains("--dashboard") {
            showPopover()
        } else if (visualProbe == nil || onboardingProbe) && !Self.backgroundLaunch {
            showLaunchDestination()
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            workspace.addObserver(self, selector: #selector(workspaceChanged(_:)), name: name, object: nil)
        }
        workspace.addObserver(self, selector: #selector(notePowerOff),
                              name: NSWorkspace.willPowerOffNotification, object: nil)
        for name in [NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.willSleepNotification] {
            workspace.addObserver(self, selector: #selector(sessionInactive), name: name, object: nil)
        }
        for name in [Notification.Name.NSSystemTimeZoneDidChange, .NSSystemClockDidChange, .NSCalendarDayChanged] {
            NotificationCenter.default.addObserver(self, selector: #selector(systemChanged), name: name, object: nil)
        }
        Task {
            await model.refreshSystemStatus(updateSchedule: false)
            await model.reload()
            model.startNativeLifecycle()
        }
        if let visualProbe {
            Task {
                if onboardingProbe { await probeOnboarding(in: visualProbe) }
                else { await probeVisuals(in: visualProbe) }
            }
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) { systemChanged() }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    private static var backgroundLaunch: Bool {
        if CommandLine.arguments.contains("--background") { return true }
        let event = NSAppleEventManager.shared().currentAppleEvent
        guard event?.eventID == kAEOpenApplication,
              let reason = event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue else { return false }
        return reason == keyAELaunchedAsLogInItem || reason == keyAELaunchedAsServiceItem
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if model.terminationProbe {
            if !flag { showPopover() }
        } else {
            showLaunchDestination()
        }
        return false
    }

    private func showLaunchDestination() {
        if model.nativeLoginOpen {
            model.connectNativeBase()
        } else if model.onboardingRoute == .dashboard {
            onboarding?.orderOut(nil)
            showPopover()
        } else {
            showOnboarding()
        }
    }

    private func showOnboarding() {
        onboarding = present(onboarding, title: "ClockOut Guard", size: NSSize(width: 570, height: 550),
                             view: OnboardingView(model: model, finished: { [weak self] in
            self?.onboarding?.close()
            self?.showPopover()
        }))
        onboarding?.minSize = NSSize(width: 420, height: 440)
    }

    @objc private func workspaceChanged(_ notification: Notification) {
        model.setSessionActive(true)
        model.syncNativeInBackground(force: notification.name == NSWorkspace.didWakeNotification)
        systemChanged()
    }

    @objc private func notePowerOff() {
        sessionLog.notice("NSWorkspace reported impending session end")
    }

    @objc private func sessionInactive() { model.setSessionActive(false) }

    @objc private func systemChanged() {
        Task {
            await model.refreshSystemStatus(updateSchedule: false)
            await model.reload()
        }
    }

    private func applyPresentation() {
        if !model.terminationProbe { model.configureNotifications(delegate: self) }
        NSApp.appearance = switch model.preferences.appearance {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
        popover.appearance = NSApp.appearance
        if item == nil {
            let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            status.button?.image = statusMark
            status.button?.imageScaling = .scaleNone
            status.button?.setAccessibilityIdentifier("clockout-status")
            status.button?.target = self
            status.button?.action = #selector(togglePopover)
            status.button?.sendAction(on: [.leftMouseDown])
            item = status
        }
        updateIcon()
        let menu = NSMenu()
        let application = NSMenuItem()
        menu.addItem(application)
        let submenu = NSMenu()
        application.submenu = submenu
        submenu.addItem(withTitle: "ClockOut Guard", action: #selector(showPopover), keyEquivalent: "").target = self
        submenu.addItem(withTitle: model.t("Cài đặt…", "Settings…"), action: #selector(showSettings), keyEquivalent: ",").target = self
        submenu.addItem(.separator())
        submenu.addItem(withTitle: model.t("Thoát ClockOut Guard", "Quit ClockOut Guard"), action: #selector(quitApp), keyEquivalent: "q").target = self
        NSApp.mainMenu = menu
    }

    private func updateIcon() {
        guard let button = item?.button else { return }
        let title = "ClockOut Guard • \(DashboardStatus(model: model).title)"
        guard button.toolTip != title else { return }
        button.toolTip = title
        button.setAccessibilityLabel(title)
    }

    private func installPopoverContent(palette: PopoverPalette? = nil) {
        popover.contentViewController = NSHostingController(rootView: Dashboard(model: model, actions: actions,
                                                                                 paletteOverride: palette) {
            [weak self] height in self?.resizePopover(to: height)
        })
    }

    private func resizePopover(to height: CGFloat) {
        let visibleHeight = item?.button?.window?.screen?.visibleFrame.height ?? 560
        let size = NSSize(width: Dashboard.width, height: min(520, max(260, height + 3), max(260, visibleHeight - 48)))
        if abs(size.height - popover.contentSize.height) > 2 { popover.contentSize = size }
    }

    @objc private func togglePopover() {
        if popover.isShown { popover.close() } else { showPopover() }
    }

    @objc private func showPopover() {
        guard !popover.isShown, let button = item?.button else { return }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        systemChanged()
    }

    private var actions: DashboardActions {
        DashboardActions(settings: { [weak self] in self?.showSettings() },
                         history: { [weak self] in self?.showHistory() },
                         quit: { [weak self] in self?.quitApp() })
    }

    @objc private func showSettings() {
        settings = present(settings, title: model.t("Cài đặt", "Settings"), size: NSSize(width: 680, height: 580),
                           view: SettingsView(model: model,
                                              testGuard: { [weak self] in self?.showGuardPreview() },
                                              testReminder: { [weak self] in self?.showReminderPanel(preview: true) }))
        systemChanged()
    }

    private func showHistory() {
        history = present(history, title: model.t("Lịch sử", "History"), size: NSSize(width: 480, height: 450),
                          view: HistoryView(model: model))
    }

    private func showReminderPanel(preview: Bool = false) {
        if !preview, model.persistentReminderID == nil { return }
        if let existing = preview ? reminderPreviewPanel : reminderPanel {
            orderReminder(existing, preview: preview)
            return
        }
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: reminderPanelWidth, height: 340),
                            styleMask: [.titled, .utilityWindow, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.delegate = self
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        if preview { reminderPreviewPanel = panel }
        else { reminderPanel = panel }
        let view = CheckoutReminderPanel(model: model, selection: reminderPreviewSelection, preview: preview,
                                         onHeight: { [weak self, weak panel] height in
            Task { @MainActor [weak self, weak panel] in
                guard let self, let panel, height > 0 else { return }
                if preview { reminderPreviewHeight = ceil(height) }
                else { reminderContentHeight = ceil(height) }
                layoutReminderPanel(panel)
            }
        }, dismissPreview: { [weak panel] in panel?.close() })
        let host = NSHostingController(rootView: view)
        host.sizingOptions = []
        panel.contentViewController = host
        orderReminder(panel, preview: preview)
    }

    private func orderReminder(_ panel: NSPanel, preview: Bool) {
        panel.title = preview ? model.t("Thử bảng nhắc", "Reminder preview") : "ClockOut Guard"
        if !panel.isVisible {
            let pointer = NSEvent.mouseLocation
            let screen = NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main
            layoutReminderPanel(panel, in: screen?.visibleFrame, center: true)
            if preview { panel.makeKeyAndOrderFront(nil) }
            else { panel.orderFrontRegardless() }
        } else if preview {
            panel.makeKeyAndOrderFront(nil)
        }
    }

    private func layoutReminderPanel(_ panel: NSPanel, in visibleFrame: NSRect? = nil, center: Bool = false) {
        guard let visible = visibleFrame ?? panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame else { return }
        let bounds = visible.insetBy(dx: 12, dy: 12)
        let chrome = panel.frameRect(forContentRect: NSRect(x: 0, y: 0, width: 1, height: 1)).height - 1
        let contentHeight = panel === reminderPreviewPanel ? reminderPreviewHeight : reminderContentHeight
        let size = NSSize(width: min(reminderPanelWidth, bounds.width), height: max(1, min(contentHeight, bounds.height - chrome)))
        var frame = panel.frameRect(forContentRect: NSRect(origin: .zero, size: size))
        frame.origin.x = center ? bounds.midX - frame.width / 2 : panel.frame.midX - frame.width / 2
        frame.origin.y = center ? bounds.midY - frame.height / 2 : panel.frame.maxY - frame.height
        frame.origin.x = max(bounds.minX, min(frame.minX, bounds.maxX - frame.width))
        frame.origin.y = max(bounds.minY, min(frame.minY, bounds.maxY - frame.height))
        if frame != panel.frame { panel.setFrame(frame, display: panel.isVisible) }
    }

    func windowDidChangeScreen(_ notification: Notification) {
        guard let panel = notification.object as? NSPanel,
              panel === reminderPanel || panel === reminderPreviewPanel else { return }
        layoutReminderPanel(panel)
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        for panel in [reminderPanel, reminderPreviewPanel].compactMap({ $0 }) where panel.isVisible {
            layoutReminderPanel(panel)
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender !== reminderPreviewPanel && sender !== reminderPanel
    }

    @objc private func quitApp() {
        if sessionEndTimer != nil { finishSessionEnd(continueSessionEnd: true, outcome: .userConfirmed) }
        else { NSApp.terminate(nil) }
    }

    private func showGuardPreview() {
        guardTestWindow = present(guardTestWindow, title: model.t("Kiểm tra cảnh báo", "Preview shutdown warning"),
                                  size: NSSize(width: 480, height: 280),
                                  view: GuardView(model: model, preview: true))
    }

    private func showSessionWarning(_ request: SessionEnd) {
        guard sessionEndTimer != nil, !headlessProbe else { return }
        guardWindow = present(nil, title: model.t("Kiểm tra giờ RA", "Check your checkout"),
                              size: NSSize(width: 470, height: 230),
                              view: GuardView(model: model, preview: false, request: request,
                                              decision: { [weak self] in
                                                  self?.finishSessionEnd(continueSessionEnd: $0,
                                                                         outcome: $0 ? .userConfirmed : .userCancelled)
                                              }),
                              activate: false)
    }

    private func present<Content: View>(_ existing: NSWindow?, title: String, size: NSSize, view: Content, activate: Bool = true) -> NSWindow {
        popover.performClose(nil)
        let window = existing ?? NSWindow(contentRect: NSRect(origin: .zero, size: size),
                                          styleMask: [.titled, .closable, .resizable, .miniaturizable],
                                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.title = title
        if existing == nil {
            window.contentViewController = NSHostingController(rootView: view)
            window.setContentSize(size)
            window.center()
        }
        if headlessProbe {
            window.orderBack(nil)
        } else if activate {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
        } else {
            window.orderFrontRegardless()
        }
        return window
    }

    private func probeOnboarding(in directory: URL) async {
        try? await Task.sleep(for: .milliseconds(300))
        guard let window = onboarding else { return }
        let firstLaunch = window.isVisible && model.onboardingRoute == .welcome
        window.close()
        _ = applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
        try? await Task.sleep(for: .milliseconds(150))
        let reopened = window === onboarding && window.isVisible
        let checks = ["firstRunWelcome": firstLaunch, "reopenReusesWelcome": reopened,
                      "keyboardEligible": window.canBecomeKey,
                      "menuBarOnly": NSApp.activationPolicy() == .accessory,
                      "isolatedNoConnection": !model.nativeLoginOpen && !model.refreshPending,
                      "rendered": captureWindow(window, named: "onboarding-welcome", in: directory)]
        if let report = try? JSONEncoder().encode(checks) {
            try? report.write(to: directory.appendingPathComponent("visual-ux.json"), options: .atomic)
        }
    }

    private func probeVisuals(in directory: URL) async {
        // The probe runs in a disposable profile and exercises all scenarios in the same window.
        await model.reload()
        let settingsBefore = model.preferences
        let reminderBefore = model.persistentReminderID
        showReminderPanel(preview: true)
        guard let preview = reminderPreviewPanel else { return }
        let noCloseControl = !preview.styleMask.contains(.closable)
            && (preview.standardWindowButton(.closeButton)?.isHidden ?? true)
        preview.performClose(nil)
        let windowCloseBlocked = preview.isVisible && !preview.isModalPanel
        for scenario in ReminderPreviewCase.allCases {
            reminderPreviewSelection.scenario = scenario
            try? await Task.sleep(for: .milliseconds(100))
        }
        reminderPreviewSelection.scenario = .checkOut
        try? await Task.sleep(for: .milliseconds(150))
        let sameWindow = preview === reminderPreviewPanel && preview.isVisible
            && preview.screen?.visibleFrame.contains(preview.frame) == true
        let screenshot = captureWindow(preview, named: "reminder-preview", in: directory)
        let closedWithButton = preview.contentView.map(pressPreviewClose) == true && !preview.isVisible
        let isolated = model.preferences == settingsBefore && model.persistentReminderID == reminderBefore
            && !model.refreshPending && !model.nativeLoginOpen

        model.preferences.reminders.interval = 5
        let day = WorkDay(rawValue: "2030-12-09")!
        let shift = model.preferences.schedule.window(for: day)!
        let afterEnd = shift.end.addingTimeInterval(120)
        model.setSessionActive(false)
        model.setSessionActive(true, at: afterEnd)
        model.updateDerived(now: afterEnd)
        let quietResume = reminderPanel?.isVisible != true && model.reminderPlans[.checkOut]?.at == shift.end.addingTimeInterval(300)
        model.updateDerived(now: shift.end.addingTimeInterval(300))
        let automaticPanel = reminderPanel?.isVisible == true && reminderPanel !== preview
            && model.activeReminder?.key.kind == .checkOut
        reminderPanel?.performClose(nil)
        let productionStaysVisible = reminderPanel?.isVisible == true && reminderPanel?.isModalPanel == false
            && reminderPanel?.styleMask.contains(.closable) == false
            && (reminderPanel?.standardWindowButton(.closeButton)?.isHidden ?? true)
        let repeatAt = shift.end.addingTimeInterval(600)
        model.hideReminderPanel()
        let openBaseKeepsSchedule = reminderPanel?.isVisible == false && model.reminderPlans[.checkOut]?.at == repeatAt
        model.updateDerived(now: repeatAt)
        let repeatReturns = reminderPanel?.isVisible == true
        let pendingID = model.persistentReminderID
        model.applyReminderProbeEvidence(AttendanceRecord(day: day,
                                                          punches: [Punch(checkIn: shift.start, checkOut: nil)],
                                                          verifiedAt: repeatAt), now: repeatAt)
        let incompleteKeepsReminder = pendingID != nil && model.persistentReminderID == pendingID
            && model.result.record?.completed == false

        let snoozeUntil = repeatAt.addingTimeInterval(300)
        if let id = model.persistentReminderID { model.handleReminder(.snooze, identifier: id, now: repeatAt) }
        let snoozeKeepsSchedule = reminderPanel?.isVisible == false && model.reminderPlans[.checkOut]?.at == snoozeUntil
        model.updateDerived(now: snoozeUntil)
        let snoozeReturns = reminderPanel?.isVisible == true

        let verifiedAt = snoozeUntil
        model.applyReminderProbeEvidence(AttendanceRecord(day: day,
                                                          punches: [Punch(checkIn: shift.start, checkOut: shift.end)],
                                                          verifiedAt: verifiedAt), now: verifiedAt)
        let verifiedDismisses = reminderPanel?.isVisible == false && model.result.record?.completed == true
        let secondDay = WorkDay(rawValue: "2030-12-10")!
        let secondEnd = model.preferences.schedule.window(for: secondDay)!.end
        model.updateDerived(now: secondEnd)
        let skipWasVisible = reminderPanel?.isVisible == true
        if let id = model.persistentReminderID { model.handleReminder(.dismiss, identifier: id, now: secondEnd) }
        model.updateDerived(now: secondEnd.addingTimeInterval(300))
        let skipKeepsAttendanceUnverified = skipWasVisible && reminderPanel?.isVisible == false
            && model.result.record?.completed != true && model.reminderPlans[.checkOut]?.key.day != secondDay
        let checks = ["previewHasNoCloseControl": noCloseControl, "windowCloseBlocked": windowCloseBlocked,
                      "previewReusesWindow": sameWindow, "previewClosesWithButton": closedWithButton,
                      "previewLeavesModelUnchanged": isolated, "rendered": screenshot,
                      "productionReminderOpens": automaticPanel, "quietResume": quietResume,
                      "productionStaysVisible": productionStaysVisible, "verifiedCheckoutDismisses": verifiedDismisses,
                      "openBaseKeepsSchedule": openBaseKeepsSchedule && repeatReturns,
                      "incompleteKeepsReminder": incompleteKeepsReminder,
                      "snoozeKeepsSchedule": snoozeKeepsSchedule && snoozeReturns,
                      "skipKeepsAttendanceUnverified": skipKeepsAttendanceUnverified,
                      "menuBarOnly": NSApp.activationPolicy() == .accessory]
        if let report = try? JSONEncoder().encode(checks) {
            try? report.write(to: directory.appendingPathComponent("visual-ux.json"), options: .atomic)
        }
    }

    private func pressPreviewClose(_ view: NSView) -> Bool {
        if let button = view as? NSButton, button.identifier?.rawValue == "close-reminder-preview" {
            button.performClick(nil)
            return true
        }
        return view.subviews.contains(where: pressPreviewClose)
    }

    private func captureWindow(_ panel: NSWindow, named name: String, in directory: URL) -> Bool {
        guard let view = panel.contentView, view.bounds.width > 0, view.bounds.height > 0 else { return false }
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return false }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { return false }
        do {
            try png.write(to: directory.appendingPathComponent(name + ".png"))
            return true
        } catch { return false }
    }

    private func probeMenu(at report: URL) async {
        try? await Task.sleep(for: .milliseconds(200))
        let button = item?.button
        let vector = button?.image?.representations.contains { $0 is NSPDFImageRep } == true
        let iconOK = button?.image?.isTemplate == true && button?.image?.size == NSSize(width: 18, height: 18)
            && vector && (button?.bounds.width ?? 0) >= 18
        let accessory = NSApp.activationPolicy() == .accessory
        let transient = popover.behavior == .transient
        button?.sendAction(button?.action, to: button?.target)
        try? await Task.sleep(for: .milliseconds(250))
        let opened = popover.isShown
        button?.sendAction(button?.action, to: button?.target)
        let closed = !popover.isShown
        showSettings()
        let openedSettings = settings?.isVisible == true
        settings?.performClose(nil)
        try? await Task.sleep(for: .milliseconds(150))
        let closedSettings = settings?.isVisible == false && item?.button === button

        model.preferences.appearance = .light
        let light = NSApp.appearance?.name == .aqua && item?.button?.image === statusMark
        model.preferences.appearance = .dark
        let dark = NSApp.appearance?.name == .darkAqua && item?.button?.image === statusMark
        let singleItem = item?.button != nil && item?.button === button
        let settingsKeptPolicy = (NSApp.activationPolicy() == .accessory) == accessory
        let checks = ["template": iconOK, "accessory": accessory, "transient": transient, "opened": opened,
                      "closed": closed, "settingsOpened": openedSettings, "settingsClosed": closedSettings,
                      "light": light, "dark": dark, "singleItem": singleItem, "settingsKeptPolicy": settingsKeptPolicy]
        if let data = try? JSONEncoder().encode(checks) { try? data.write(to: report, options: .atomic) }
    }

    private func recordProbe(_ phase: String, decision: String) {
        guard model.terminationProbe else { return }
        let mode = switch NSApp.activationPolicy() {
        case .regular: "regular"
        case .accessory: "accessory"
        case .prohibited: "prohibited"
        @unknown default: "unknown"
        }
        let agent = Bundle.main.object(forInfoDictionaryKey: "LSUIElement") as? Bool == true
        probeLog.notice("phase=\(phase, privacy: .public) mode=\(mode, privacy: .public) lsui=\(agent, privacy: .public) decision=\(decision, privacy: .public)")
    }

    private func sessionEnd(for event: NSAppleEventDescriptor?) -> SessionEnd {
        if model.terminationProbe {
            if CommandLine.arguments.contains("--simulate-session-warning") { return .shutdown }
            if CommandLine.arguments.contains("--simulate-session-restart") { return .restart }
        }
        guard let event, event.eventClass == AEEventClass(kCoreEventClass),
              event.eventID == AEEventID(kAEQuitApplication) else { return .appQuit }
        guard let reason = event.paramDescriptor(forKeyword: AEKeyword(kAEQuitReason)) else { return .unclassified }
        switch reason.enumCodeValue == 0 ? reason.typeCodeValue : reason.enumCodeValue {
        case OSType(kAEShutDown): return .shutdown
        case OSType(kAERestart): return .restart
        case OSType(kAEReallyLogOut): return .logout
        case OSType(kAEQuitAll): return .appQuit
        default: return .unclassified
        }
    }

    private func recordOutcome(_ outcome: SessionWarningOutcome, request: SessionEnd) {
        sessionLog.notice("request=\(request.rawValue, privacy: .public) outcome=\(outcome.rawValue, privacy: .public)")
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard sessionEndTimer == nil else { return .terminateLater }
        let request = sessionEnd(for: NSAppleEventManager.shared().currentAppleEvent)
        let decision = model.termination(request)
        recordProbe("callback", decision: String(describing: decision))
        guard decision == .warn else {
            recordOutcome(decision == .unavailable ? .unavailable : .skipped, request: request)
            return .terminateNow
        }

        pendingSessionRequest = request
        let timer = Timer(timeInterval: TerminationPolicy.warningSeconds, target: self,
                          selector: #selector(sessionEndTimedOut), userInfo: nil, repeats: false)
        sessionEndTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.add(timer, forMode: .modalPanel)
        RunLoop.main.perform(inModes: [.default, .modalPanel]) { [weak self] in
            MainActor.assumeIsolated { self?.showSessionWarning(request) }
        }
        return .terminateLater
    }

    @objc private func sessionEndTimedOut() {
        recordProbe("deadline", decision: "continue")
        finishSessionEnd(continueSessionEnd: true, outcome: .timedOut)
    }

    private func finishSessionEnd(continueSessionEnd: Bool, outcome: SessionWarningOutcome) {
        guard let timer = sessionEndTimer, let request = pendingSessionRequest else { return }
        timer.invalidate()
        sessionEndTimer = nil
        pendingSessionRequest = nil
        recordOutcome(outcome, request: request)
        guardWindow?.close()
        guardWindow = nil
        recordProbe("reply", decision: continueSessionEnd ? "continue" : "cancel-by-user")
        NSApp.reply(toApplicationShouldTerminate: continueSessionEnd)
    }

    func applicationWillTerminate(_ notification: Notification) {
        sessionEndTimer?.invalidate()
        model.stopScheduling()
        if let domain = probePreferenceDomain {
            UserDefaults(suiteName: domain)?.removePersistentDomain(forName: domain)
        }
        recordProbe("willTerminate", decision: "none")
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        let identifier = response.notification.request.identifier
        let action = response.actionIdentifier
        if action == "show-checkout-reminder"
            || (action == UNNotificationDefaultActionIdentifier && identifier.hasPrefix("checkout-")
                && response.notification.request.content.categoryIdentifier == "checkout-panel") {
            await MainActor.run { model.revealPersistentReminder(identifier) }
        } else if action == "open-base" || action == UNNotificationDefaultActionIdentifier {
            await MainActor.run { model.openBase() }
        } else if let reminderAction = ReminderAction(rawValue: action) {
            await MainActor.run { model.handleReminder(reminderAction, identifier: identifier) }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}
