import AppKit
import GuardCore
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    enum Pane: Int, CaseIterable {
        case general, attendance, reminders, guardPolicy, integrations
    }

    @ObservedObject var model: Model
    let testGuard: () -> Void
    let testReminder: () -> Void
    @State private var pane = Pane.general
    @State private var resetConfirmation = false
    @State private var date = Date()
    @State private var override = Schedule().shift

    private var visiblePane: Pane { model.terminationProbe ? .guardPolicy : pane }

    var body: some View {
        VStack(spacing: 0) {
            if !model.terminationProbe {
                Picker("", selection: $pane) {
                    ForEach(Pane.allCases, id: \.self) { item in
                        Text(paneTitle(item)).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding()
                Divider()
            }
            Form {
                switch visiblePane {
                case .general: general
                case .attendance: attendance
                case .reminders: reminders
                case .guardPolicy: guardPolicy
                case .integrations: integrations
                }
            }
            .formStyle(.grouped)
        }
        .environment(\.locale, Locale(identifier: model.preferences.language == .vi ? "vi_VN" : "en_US"))
        .confirmationDialog(model.t("Xóa dữ liệu và đặt lại tùy chọn?", "Erase data and reset preferences?"),
                            isPresented: $resetConfirmation) {
            Button(model.t("Xóa dữ liệu", "Erase data"), role: .destructive) { Task { await model.reset() } }
        } message: {
            Text(model.t("Lịch sử, ngoại lệ và bản sao lịch Base đã lưu sẽ bị xóa. Phiên Base vẫn được giữ.",
                         "Saved Base records, history and exceptions will be erased. Your Base session is retained."))
        }
        .alert(model.t("Không thể ghi dữ liệu", "Could not write local data"), isPresented: $model.storageError) {
            Button("OK", role: .cancel) {}
        }
    }

    private func paneTitle(_ pane: Pane) -> String {
        switch pane {
        case .general: model.t("Chung", "General")
        case .attendance: model.t("Lịch làm việc", "Work Schedule")
        case .reminders: model.t("Nhắc nhở", "Reminders")
        case .guardPolicy: model.t("Tắt phiên", "Shutdown")
        case .integrations: model.t("Dữ liệu", "Data")
        }
    }

    private var general: some View {
        Group {
            Section(model.t("Khởi động", "Startup")) {
                Toggle(model.t("Mở khi đăng nhập", "Launch at login"),
                       isOn: Binding(get: { model.loginRegistration.registered },
                                     set: model.setLogin))
                LabeledContent(model.t("Trạng thái macOS", "macOS status"), value: loginTitle)
                if model.loginStatus == .requiresApproval || model.loginFailed {
                    Button(model.t("Mở mục đăng nhập của macOS", "Open macOS Login Items")) {
                        SMAppService.openSystemSettingsLoginItems()
                    }
                }
            }
            Section(model.t("Giao diện", "Appearance")) {
                Picker(model.t("Chủ đề", "Theme"), selection: $model.preferences.appearance) {
                    Text(model.t("Hệ thống", "System")).tag(Appearance.system)
                    Text(model.t("Sáng", "Light")).tag(Appearance.light)
                    Text(model.t("Tối", "Dark")).tag(Appearance.dark)
                }
                Picker(model.t("Ngôn ngữ", "Language"), selection: $model.preferences.language) {
                    Text("Tiếng Việt").tag(Language.vi)
                    Text("English").tag(Language.en)
                }
            }
            Section(model.t("Quyền thông báo", "Notification permission")) {
                LabeledContent(model.t("Trạng thái macOS", "macOS status"), value: notificationTitle)
                if model.notificationStatus == .notDetermined {
                    Button(model.t("Cấp quyền", "Allow notifications")) { Task { await model.requestNotifications() } }
                }
                if model.notificationStatus == .denied || model.notificationRequestFailed {
                    Button(model.t("Mở cài đặt thông báo", "Open notification settings"), action: model.openNotificationSettings)
                }
                Button(model.t("Gửi thông báo thử", "Send test notification")) {
                    Task { await model.sendTestNotification() }
                }
                if !model.notificationMessage.isEmpty {
                    Text(model.notificationMessage).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var loginTitle: String {
        if model.loginFailed { return model.t("Không cập nhật được", "Registration failed") }
        switch model.loginStatus {
        case .enabled: return model.t("Đã bật", "Enabled")
        case .requiresApproval: return model.t("Cần phê duyệt", "Approval required")
        case .notFound: return model.t("Không tìm thấy ứng dụng", "Application unavailable")
        default: return model.t("Chưa bật", "Disabled")
        }
    }

    private var notificationTitle: String {
        switch model.notificationStatus {
        case .authorized: model.t("Đã cấp quyền", "Allowed")
        case .provisional: model.t("Cho phép gửi yên lặng", "Quiet delivery")
        case .denied: model.t("Bị từ chối", "Denied")
        default: model.t("Chưa cấp quyền", "Permission needed")
        }
    }

    private var attendance: some View {
        Group {
            Section(model.t("Lịch làm việc", "Work schedule")) {
                Picker(model.t("Múi giờ lịch", "Schedule time zone"), selection: $model.preferences.schedule.timeZone) {
                    ForEach(TimeZone.knownTimeZoneIdentifiers, id: \.self) { zone in Text(zone).tag(zone) }
                }
                HStack {
                    ForEach([2, 3, 4, 5, 6, 7, 1], id: \.self) { weekday in
                        let titles = model.preferences.language == .vi ? ["CN", "T2", "T3", "T4", "T5", "T6", "T7"]
                            : ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
                        Toggle(titles[weekday - 1], isOn: Binding(
                            get: { model.preferences.schedule.weekdays.contains(weekday) },
                            set: { enabled in
                                if enabled { model.preferences.schedule.weekdays.insert(weekday) }
                                else { model.preferences.schedule.weekdays.remove(weekday) }
                            }))
                            .toggleStyle(.button)
                    }
                }
                shiftFields($model.preferences.schedule.shift)
                if !validShift(model.preferences.schedule.shift) {
                    Text(model.t("Kiểm tra lại giờ bắt đầu, giờ kết thúc và chế độ qua đêm.",
                                 "Check the start time, end time and overnight setting.")).foregroundStyle(.orange)
                }
                Stepper(model.t("Ghi nhận thiếu giờ ra sau \(model.preferences.schedule.warningDelay) phút",
                                "Record missing checkout \(model.preferences.schedule.warningDelay) min after shift end"),
                        value: $model.preferences.schedule.warningDelay, in: 0...180, step: 5)
            }
            Section(model.t("Ngày lễ, nghỉ phép và đổi ca", "Holidays, leave and shift overrides")) {
                DatePicker(model.t("Ngày áp dụng", "Date"), selection: $date, displayedComponents: .date)
                    .environment(\.timeZone, model.preferences.schedule.calendar.timeZone)
                HStack {
                    Button(model.t("Thêm ngày nghỉ", "Add holiday")) { model.preferences.schedule.holidays.insert(selectedDay) }
                    Button(model.t("Thêm nghỉ phép", "Add leave")) { model.preferences.schedule.leave.insert(selectedDay) }
                }
                shiftFields($override)
                Button(model.t("Lưu ca thay thế", "Save override")) { model.preferences.schedule.overrides[selectedDay] = override }
                    .disabled(!validShift(override))
                ForEach(model.preferences.schedule.holidays.sorted(), id: \.self) { day in
                    dateRow(day, model.t("Ngày nghỉ", "Holiday")) { model.preferences.schedule.holidays.remove(day) }
                }
                ForEach(model.preferences.schedule.leave.sorted(), id: \.self) { day in
                    dateRow(day, model.t("Nghỉ phép", "Leave")) { model.preferences.schedule.leave.remove(day) }
                }
                ForEach(model.preferences.schedule.overrides.keys.sorted(), id: \.self) { day in
                    let shift = model.preferences.schedule.overrides[day]
                    dateRow(day, shift.map { "\(minuteTitle($0.start))–\(minuteTitle($0.end))\($0.overnight ? " +1" : "")" } ?? "") {
                        model.preferences.schedule.overrides.removeValue(forKey: day)
                    }
                }
            }
        }
    }

    private var selectedDay: WorkDay { WorkDay(date, in: model.preferences.schedule.calendar) }

    private func dateRow(_ day: WorkDay, _ type: String, remove: @escaping () -> Void) -> some View {
        HStack {
            Text(day.rawValue).monospacedDigit()
            Text(type).foregroundStyle(.secondary)
            Spacer()
            Button(model.t("Xóa", "Remove"), role: .destructive, action: remove)
        }
    }

    private func shiftFields(_ shift: Binding<ShiftOverride>) -> some View {
        Group {
            minutePicker(model.t("Bắt đầu", "Start"), selection: shift.start)
            minutePicker(model.t("Kết thúc", "End"), selection: shift.end)
            Toggle(model.t("Ca kết thúc vào ngày hôm sau", "Shift ends the next day"), isOn: shift.overnight)
        }
    }

    private func validShift(_ shift: ShiftOverride) -> Bool {
        shift.overnight ? shift.end <= shift.start : shift.end > shift.start
    }

    private func minuteTitle(_ minute: Int) -> String {
        String(format: "%02d:%02d", minute / 60, minute % 60)
    }



    private func reminderTime(_ kind: AttendanceReminderKind) -> some View {
        let input = kind == .checkIn ? $model.preferences.reminders.checkInMinute : $model.preferences.reminders.checkOutMinute
        let inherited = kind == .checkIn ? model.preferences.schedule.shift.start : model.preferences.schedule.shift.end
        return VStack(alignment: .leading) {
            Toggle(kind == .checkIn ? model.t("Giờ VÀO riêng", "Custom check-in time") : model.t("Giờ RA riêng", "Custom checkout time"),
                   isOn: Binding(get: { input.wrappedValue != nil },
                                 set: { input.wrappedValue = $0 ? inherited : nil }))
            if input.wrappedValue != nil {
                minutePicker(model.t("Giờ nhắc", "Reminder time"),
                             selection: Binding(get: { input.wrappedValue ?? inherited }, set: { input.wrappedValue = $0 }))
            }
        }
    }

    private var reminders: some View {
        Group {
            Section(model.t("Nhắc chấm công", "Attendance reminders")) {
                Toggle(model.t("Bật lời nhắc", "Enable reminders"), isOn: $model.preferences.reminders.enabled)
                    .onChange(of: model.preferences.reminders.enabled) { _, enabled in
                        if enabled { Task { await model.requestNotifications() } }
                    }
                Group {
                    Toggle(model.t("Nhắc giờ VÀO", "Check-in reminder"),
                           isOn: Binding(get: { model.preferences.reminders.checkInEnabled != false },
                                         set: { model.preferences.reminders.checkInEnabled = $0 }))
                    reminderTime(.checkIn)
                    Toggle(model.t("Nhắc giờ RA", "Checkout reminder"),
                           isOn: Binding(get: { model.preferences.reminders.atEndEnabled != false },
                                         set: { model.preferences.reminders.atEndEnabled = $0 }))
                    reminderTime(.checkOut)
                    Toggle(model.t("Nhắc ra sớm", "Early checkout reminder"),
                           isOn: Binding(get: { model.preferences.reminders.earlyEnabled == true },
                                         set: { model.preferences.reminders.earlyEnabled = $0 }))
                    if model.preferences.reminders.earlyEnabled == true {
                        Stepper(model.t("Nhắc trước \(model.preferences.schedule.reminderLead) phút",
                                        "\(model.preferences.schedule.reminderLead) min early"),
                                value: $model.preferences.schedule.reminderLead, in: 5...120, step: 5)
                    }
                    Picker(model.t("Kiểu nhắc", "Reminder style"),
                           selection: Binding(get: { model.preferences.reminders.effectivePresentation },
                                              set: { model.preferences.reminders.presentation = $0 })) {
                        Text(model.t("Thông báo", "Notification")).tag(AttendanceAlertMode.notification)
                        Text(model.t("Thông báo và bảng nhắc", "Notification and panel")).tag(AttendanceAlertMode.panel)
                        Text(model.t("Bảng nhắc có lặp lại", "Repeating panel")).tag(AttendanceAlertMode.persistent)
                    }
                    if model.preferences.reminders.effectivePresentation == .persistent {
                        Stepper(model.t("Lặp lại mỗi \(model.preferences.reminders.repeatMinutes ?? 5) phút",
                                        "Repeat every \(model.preferences.reminders.repeatMinutes ?? 5) min"),
                                value: Binding(get: { model.preferences.reminders.repeatMinutes ?? 5 },
                                               set: { model.preferences.reminders.repeatMinutes = $0 }), in: 1...60)
                    }
                    Stepper(model.t("Hoãn \(model.preferences.reminders.interval) phút",
                                    "Snooze \(model.preferences.reminders.interval) min"),
                            value: $model.preferences.reminders.interval, in: 5...120, step: 5)
                }
                .disabled(!model.preferences.reminders.enabled)
                LabeledContent(model.t("Múi giờ", "Time zone"), value: model.preferences.schedule.calendar.timeZone.identifier)
                LabeledContent(model.t("Nhắc VÀO tiếp theo", "Next check-in reminder"), value: model.reminderPreview(.checkIn))
                LabeledContent(model.t("Nhắc RA tiếp theo", "Next checkout reminder"), value: model.reminderPreview(.checkOut))
                Button(model.t("Thử bảng nhắc ngay", "Preview reminder panel"), action: testReminder)
            }
            Section(model.t("Giờ yên lặng", "Quiet hours")) {
                Toggle(model.t("Bật giờ yên lặng", "Enable quiet hours"), isOn: $model.preferences.reminders.quietEnabled)
                .disabled(!model.preferences.reminders.enabled)
                if model.preferences.reminders.quietEnabled {
                    Group {
                        minutePicker(model.t("Từ", "From"), selection: $model.preferences.reminders.quietStart)
                        minutePicker(model.t("Đến", "Until"), selection: $model.preferences.reminders.quietEnd)
                    }
                    .disabled(!model.preferences.reminders.enabled)
                }
            }
        }
    }

    private var guardPolicy: some View {
        Section("Shutdown Guard") {
            Toggle(model.t("Cảnh báo khi kết thúc phiên", "Warn before ending the session"), isOn: $model.preferences.guardEnabled)
            Text(model.t("Ca còn mở có dữ liệu mới có thể được cảnh báo trước hoặc sau giờ tan ca. Khi macOS gửi yêu cầu phù hợp, bạn có thể tiếp tục ngay hoặc đợi 12 giây.",
                         "A fresh open shift can trigger a warning before or after shift end. For recognized requests, continue immediately or wait 12 seconds."))
                .foregroundStyle(.secondary)
            LabeledContent(model.t("Kiểm chứng tắt máy", "Shutdown verification"),
                           value: model.t("Chưa xác minh trên thiết bị này", "Unverified on this Mac"))
            Button(model.t("Xem trước cảnh báo và cấp ngoại lệ…", "Preview warning and grant override…"), action: testGuard)
        }
    }

    private var integrations: some View {
        Group {
            Section("Base.vn") {
                LabeledContent(model.t("Kết nối", "Connection"), value: model.nativeConnectionTitle)
                LabeledContent(model.t("Đồng bộ gần nhất", "Last updated"), value: model.timestamp(model.lastSync))
                HStack {
                    if model.needsBaseConnection {
                        Button(model.connectionActionTitle, action: model.connectNativeBase)
                            .disabled(!model.nativeIntegrationAvailable || model.nativeDisconnecting)
                    }
                    Button(model.t("Làm mới", "Refresh")) { Task { await model.requestRefresh() } }
                        .disabled(!model.canRequestRefresh)
                    if model.refreshPending || model.nativeLoginOpen {
                        Button(model.t("Hủy", "Cancel"), action: model.cancelNativeRefresh)
                    } else if model.canDisconnectNative {
                        Button(model.t("Ngắt kết nối", "Disconnect")) { Task { await model.disconnectNativeBase() } }
                            .disabled(model.nativeDisconnecting)
                    }
                }
                if let notice = model.refreshNotice ?? model.refreshAvailabilityMessage {
                    Text(notice).font(.footnote).foregroundStyle(.secondary)
                }
            }
            Section(model.t("Dữ liệu cục bộ", "Local data")) {
                Button(model.t("Đặt lại dữ liệu…", "Reset local data…"), role: .destructive) { resetConfirmation = true }
            }
            Section {
                DisclosureGroup(model.t("Chi tiết kỹ thuật", "Technical details")) {
                    LabeledContent("WebKit", value: model.nativeStage.rawValue)
                    if let id = model.currentRequestID {
                        Text(id.uuidString).monospaced().font(.caption).textSelection(.enabled)
                    }
                }
            }
        }
    }
}

private func minutePicker(_ title: String, selection: Binding<Int>) -> some View {
    let calendar = Calendar(identifier: .gregorian)
    let baseline = Date(timeIntervalSinceReferenceDate: 0)
    return DatePicker(title, selection: Binding(
        get: { baseline.addingTimeInterval(Double(selection.wrappedValue) * 60) },
        set: { date in
            let time = date.timeIntervalSinceReferenceDate
            selection.wrappedValue = Int((time.truncatingRemainder(dividingBy: 86_400) + 86_400)
                .truncatingRemainder(dividingBy: 86_400)) / 60
        }), displayedComponents: .hourAndMinute)
        .environment(\.calendar, calendar)
        .environment(\.timeZone, .gmt)
}

private struct OnboardingService {
    let provider: ProviderID
    let name: String
    let vietnameseSummary: String
    let englishSummary: String

    static let supported = [
        OnboardingService(provider: .baseVN, name: "Base.vn",
                          vietnameseSummary: "Đồng bộ giờ vào, giờ ra và lịch sử chấm công.",
                          englishSummary: "Sync check-in, checkout, and attendance history.")
    ]
}

struct OnboardingView: View {
    @ObservedObject var model: Model
    let finished: () -> Void
    @State private var selection: ProviderID?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if model.onboardingRoute == .setup {
                    OnboardingSchedule(model: model, finished: finished)
                } else {
                    welcome
                }
            }
            .frame(maxWidth: 490, alignment: .leading)
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .environment(\.locale, Locale(identifier: model.preferences.language == .vi ? "vi_VN" : "en_US"))
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label(model.t("Chào mừng đến ClockOut Guard", "Welcome to ClockOut Guard"), systemImage: "clock")
                .font(.largeTitle.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("onboarding-welcome")
            Text(model.t("Chọn dịch vụ chấm công bạn muốn kết nối.", "Choose your attendance service."))
                .font(.title3).foregroundStyle(.secondary)

            ForEach(OnboardingService.supported, id: \.provider) { service in
                Button {
                    selection = service.provider
                } label: {
                    HStack(alignment: .top, spacing: 14) {
                        Image(systemName: selection == service.provider ? "largecircle.fill.circle" : "circle")
                            .foregroundStyle(Color.accentColor)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(service.name).font(.headline)
                            Text(model.t(service.vietnameseSummary, service.englishSummary)).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 12)
                        Text(model.t("Đang hỗ trợ", "Supported")).font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(16)
                    .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == service.provider ? .isSelected : [])
                .accessibilityIdentifier("onboarding-provider")
            }

            Text(model.t("Bạn sẽ đăng nhập trực tiếp trên trang Base.vn.", "You’ll sign in directly on the Base.vn website."))
                .font(.callout).foregroundStyle(.secondary)
            if model.refreshPending {
                ProgressView(model.t("Đang xác minh và lưu lịch chấm công…", "Verifying and saving attendance…"))
            } else if let notice = model.nativeStageNotice {
                Text(notice).font(.callout)
            }
            if !model.nativeIntegrationAvailable {
                Text(model.t("Kho dữ liệu cục bộ chưa khả dụng.", "Local attendance storage is unavailable."))
            }
            HStack {
                Spacer()
                if model.nativeLoginOpen {
                    Button(model.t("Hủy đăng nhập", "Cancel sign-in"), action: model.cancelNativeRefresh)
                }
                Button(model.nativeLoginOpen ? model.t("Mở cửa sổ đăng nhập", "Show sign-in")
                       : model.t("Tiếp tục", "Continue")) {
                    model.connectNativeBase()
                }
                .accessibilityIdentifier("onboarding-continue")
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(selection == nil || !model.nativeIntegrationAvailable)
            }
        }
    }
}

private struct OnboardingSchedule: View {
    @ObservedObject var model: Model
    let finished: () -> Void
    @State private var shift: ShiftOverride
    @State private var weekdays: Set<Int>

    init(model: Model, finished: @escaping () -> Void) {
        self.model = model
        self.finished = finished
        _shift = State(initialValue: model.preferences.schedule.shift)
        _weekdays = State(initialValue: model.preferences.schedule.weekdays)
    }

    private var valid: Bool {
        !weekdays.isEmpty && (shift.overnight ? shift.end <= shift.start : shift.end > shift.start)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(model.t("Đã kết nối Base.vn", "Base.vn connected"), systemImage: "checkmark.circle.fill")
                .font(.largeTitle.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("onboarding-schedule")
            Text(model.t("Chọn lịch làm việc và cách nhận lời nhắc.", "Choose your work hours and how you receive reminders."))
                .foregroundStyle(.secondary)
            minutePicker(model.t("Giờ bắt đầu", "Shift starts"), selection: $shift.start)
            minutePicker(model.t("Giờ kết thúc", "Shift ends"), selection: $shift.end)
            Toggle(model.t("Ca qua đêm", "Overnight shift"), isOn: $shift.overnight)
            HStack {
                ForEach([2, 3, 4, 5, 6, 7, 1], id: \.self) { day in
                    let labels = model.preferences.language == .vi ? ["CN", "T2", "T3", "T4", "T5", "T6", "T7"]
                        : ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
                    Toggle(labels[day - 1], isOn: Binding(get: { weekdays.contains(day) }, set: { enabled in
                        if enabled { weekdays.insert(day) } else { weekdays.remove(day) }
                    }))
                    .toggleStyle(.button)
                }
            }
            let repeatMinutes = model.preferences.reminders.repeatMinutes ?? 5
            let snooze = model.preferences.reminders.interval
            Text(model.t("Lặp mỗi \(repeatMinutes) phút khi bật chế độ nhắc lặp. Hoãn \(snooze) phút.",
                         "Repeats every \(repeatMinutes) min in repeating mode. Snooze for \(snooze) min."))
                .font(.callout).foregroundStyle(.secondary)
            Divider()
            HStack {
                Text(model.t("Thông báo", "Notifications"))
                Spacer()
                switch model.notificationStatus {
                case .authorized, .provisional: Text(model.t("Đã bật", "Enabled")).foregroundStyle(.secondary)
                case .denied:
                    Button(model.t("Mở cài đặt thông báo", "Open notification settings"), action: model.openNotificationSettings)
                default:
                    Button(model.t("Cấp quyền", "Allow notifications")) { Task { await model.requestNotifications() } }
                }
            }
            Toggle(model.t("Mở khi đăng nhập macOS", "Launch at login"),
                   isOn: Binding(get: { model.loginRegistration.registered }, set: model.setLogin))
            if model.loginFailed || model.loginStatus == .requiresApproval {
                Button(model.t("Kiểm tra mục đăng nhập macOS", "Review macOS Login Items")) {
                    SMAppService.openSystemSettingsLoginItems()
                }
            }
            HStack {
                Spacer()
                Button(model.t("Hoàn tất", "Finish")) {
                    if model.finishOnboarding(shift: shift, weekdays: weekdays) { finished() }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!valid)
            }
        }
    }
}
