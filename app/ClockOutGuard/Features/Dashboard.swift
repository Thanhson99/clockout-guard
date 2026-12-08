import AppKit
import GuardCore
import SwiftUI

@MainActor
struct DashboardStatus {
    let title: String
    let symbol: String
    let tone: PopoverTone

    init(model: Model) {
        if model.loading {
            (title, symbol, tone) = (model.t("Đang tải", "Loading"), "clock.arrow.circlepath", .secondary)
            return
        }
        if model.showsCachedRecord {
            (title, symbol, tone) = (model.t("Giờ chấm công đã lưu", "Saved attendance"), "clock", .warning)
        } else if !model.connected {
            (title, symbol, tone) = (model.nativeConnectionTitle, "info.circle", .secondary)
        } else {
            title = model.statusTitle(model.result.status)
            (symbol, tone) = switch model.result.status {
            case .completed: ("checkmark.circle.fill", .success)
            case .working: ("clock.fill", .working)
            case .missingCheckout: ("exclamationmark.triangle.fill", .warning)
            case .noCheckIn: ("clock", .secondary)
            case .dayOff: ("moon.circle.fill", .secondary)
            case .unknown: ("questionmark.circle", .secondary)
            }
        }
    }
}

struct DashboardActions {
    let settings: () -> Void
    let history: () -> Void
    let quit: () -> Void
}

struct Dashboard: View {
    static let width: CGFloat = 360

    @ObservedObject var model: Model
    let actions: DashboardActions
    var paletteOverride: PopoverPalette?
    var onHeightChange: ((CGFloat) -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var palette: PopoverPalette {
        let dark = switch model.preferences.appearance {
        case .system: colorScheme == .dark
        case .light: false
        case .dark: true
        }
        return paletteOverride ?? PopoverPalette(dark: dark, increased: contrast == .increased)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 9) {
                header
                attendance
                VStack(spacing: 6) {
                    detail(model.t("Tan ca dự kiến", "Expected end"), model.scheduleClock(model.expectedShiftEnd))
                    detail(model.t("Nhắc VÀO tiếp theo", "Next check-in"), model.reminderPreview(.checkIn))
                    detail(model.t("Nhắc RA tiếp theo", "Next checkout"), model.reminderPreview(.checkOut))
                    if !model.showsCachedRecord {
                        detail(model.t("Xác minh gần nhất", "Last verified"), model.timestamp(model.result.record?.verifiedAt))
                    }
                    detail("Base.vn", model.nativeConnectionTitle)
                }
                .font(.callout)

                if model.showsCachedRecord { staleWarning }
                refreshFeedback
                primaryActions
                reminder
                Button(action: actions.history) {
                    HStack {
                        Label(model.t("Thiếu giờ RA tháng này", "Missing checkouts this month"),
                              systemImage: "clock.arrow.circlepath")
                        Spacer()
                        Text(model.currentMonthMissing.formatted()).monospacedDigit()
                        Image(systemName: "chevron.right").font(.caption)
                    }
                }
                .buttonStyle(PopoverButtonStyle(role: .quiet, palette: palette))
                .accessibilityValue(model.currentMonthMissing.formatted())

                Rectangle().fill(palette.divider.color).frame(height: 1).accessibilityHidden(true)
                HStack(spacing: 8) {
                    Button(model.t("Cài đặt", "Settings"), systemImage: "gearshape", action: actions.settings)
                        .accessibilityIdentifier("popover-settings")
                    Button(model.t("Thoát", "Quit"), systemImage: "power", action: actions.quit)
                        .accessibilityLabel(model.t("Thoát ClockOut Guard", "Quit ClockOut Guard"))
                }
                .buttonStyle(PopoverButtonStyle(role: .quiet, palette: palette))
            }
            .padding(16)
            .background {
                GeometryReader { geometry in
                    Color.clear.preference(key: DashboardHeight.self, value: geometry.size.height)
                }
            }
        }
        .onPreferenceChange(DashboardHeight.self) { onHeightChange?($0) }
        .frame(width: Self.width)
        .frame(idealHeight: 350, maxHeight: 520)
        .background(palette.background.color.ignoresSafeArea())
        .foregroundStyle(palette.primary.color)
        .environment(\.locale, Locale(identifier: model.preferences.language == .vi ? "vi_VN" : "en_US"))
        .alert(model.t("Không thể ghi dữ liệu", "Could not write local data"), isPresented: $model.storageError) {
            Button("OK", role: .cancel) {}
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("ClockOut Guard").font(.headline).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 10)
            Text(model.dashboardDate).font(.callout).foregroundStyle(palette.tertiary.color)
        }
    }

    private var attendance: some View {
        let display = DashboardStatus(model: model)
        let card = RoundedRectangle(cornerRadius: 10)
        return VStack(alignment: .leading, spacing: 10) {
            Label(display.title, systemImage: display.symbol)
                .font(.callout.weight(.semibold))
                .foregroundStyle(palette.foreground(display.tone).color)
                .accessibilityIdentifier("attendance-status")
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 14) {
                    time(model.t("Vào", "In"), model.result.record?.checkIn)
                    Rectangle().fill(palette.divider.color).frame(width: 1).accessibilityHidden(true)
                    time(model.t("Ra", "Out"), model.result.record?.checkOut)
                }
                .fixedSize(horizontal: false, vertical: true)
                Text(model.t("Ngày công \(model.result.day.rawValue)", "Workday \(model.result.day.rawValue)"))
                    .font(.callout).foregroundStyle(palette.tertiary.color)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(card.fill(palette.card.color))
        .overlay(card.strokeBorder(palette.divider.color))
    }

    private var staleWarning: some View {
        let shape = RoundedRectangle(cornerRadius: 8)
        return HStack(alignment: .top, spacing: 9) {
            Image(systemName: "clock.badge.exclamationmark").accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(model.t("Dữ liệu chưa được cập nhật", "Attendance is out of date")).fontWeight(.semibold)
                let last = model.timestamp(model.result.record?.verifiedAt)
                Text(model.t("Lần xác minh gần nhất \(last). Hãy làm mới để kiểm tra giờ chấm công mới nhất.",
                             "Last verified \(last). Refresh to check the latest attendance."))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.callout)
        .foregroundStyle(palette.warning.color)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(palette.warningSurface.color))
        .overlay(shape.strokeBorder(palette.warningBorder.color))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var refreshFeedback: some View {
        if model.refreshPending {
            HStack(spacing: 7) {
                if reduceMotion {
                    Image(systemName: "arrow.clockwise").accessibilityHidden(true)
                } else {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                }
                Text(model.t("Đang đồng bộ từ Base.vn…", "Refreshing from Base.vn…"))
                Spacer()
                Button(model.t("Hủy", "Cancel"), action: model.cancelNativeRefresh)
                    .buttonStyle(PopoverButtonStyle(role: .quiet, palette: palette))
                    .fixedSize(horizontal: true, vertical: false)
            }
            .font(.callout).foregroundStyle(palette.secondary.color)
            .accessibilityIdentifier("refresh-progress")
        } else if let message = model.refreshNotice ?? model.refreshAvailabilityMessage {
            let tone: PopoverTone = switch model.nativeStage {
            case .success: .success
            case .failed, .timeout: .error
            default: .secondary
            }
            Label(message, systemImage: model.nativeStage == .success ? "checkmark.circle" : "info.circle")
                .font(.callout).foregroundStyle(palette.foreground(tone).color)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var primaryActions: some View {
        HStack(spacing: 8) {
            Button(model.connectionActionTitle, systemImage: model.needsBaseConnection ? "person.crop.circle.badge.plus" : "arrow.up.right.square") {
                if model.needsBaseConnection { model.connectNativeBase() } else { model.openBase() }
            }
            .buttonStyle(PopoverButtonStyle(role: .primary, palette: palette))
            Button(model.t("Làm mới", "Refresh"), systemImage: "arrow.clockwise") {
                Task { await model.requestRefresh() }
            }
            .buttonStyle(PopoverButtonStyle(role: .secondary, palette: palette))
            .disabled(!model.canRequestRefresh)
            .accessibilityIdentifier("popover-refresh")
            .accessibilityHint(model.refreshAvailabilityMessage
                               ?? model.t("Đọc lại lịch chấm công từ Base.vn.", "Reread attendance from Base.vn."))
        }
    }

    @ViewBuilder private var reminder: some View {
        if model.hasPersistentReminder {
            Button(model.t("Mở lời nhắc", "Show Reminder"), systemImage: "bell") {
                model.revealPersistentReminder()
            }
            .buttonStyle(PopoverButtonStyle(role: .quiet, palette: palette))
        }

    }

    private func time(_ title: String, _ date: Date?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.callout).foregroundStyle(palette.secondary.color)
            Text(model.clock(date))
                .font(.title2.weight(.semibold).monospacedDigit())
                .foregroundStyle(palette.primary.color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(date == nil ? model.t("Chưa có", "Unavailable") : model.clock(date))
    }

    private func detail(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).foregroundStyle(palette.secondary.color)
            Spacer(minLength: 8)
            Text(value).monospacedDigit().multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
    }
}

private enum DashboardHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct HistoryView: View {
    private enum Scope: Hashable { case current, previous, choose, all }
    @ObservedObject var model: Model
    @State private var scope = Scope.current
    @State private var selectedMonth: String?
    @State private var status: MonthlyAttendanceHistory.Status?

    private var previousMonth: String {
        let calendar = model.preferences.schedule.calendar
        let first = calendar.dateInterval(of: .month, for: Date())?.start ?? Date()
        return model.historyMonth(for: calendar.date(byAdding: .month, value: -1, to: first) ?? first)
    }

    private var month: String? {
        switch scope {
        case .current: model.currentHistoryMonth
        case .previous: previousMonth
        case .choose: selectedMonth ?? model.currentHistoryMonth
        case .all: nil
        }
    }

    private var months: [String] {
        Set([model.currentHistoryMonth, previousMonth] +
            model.monthlyHistory.entries.keys.map { String($0.rawValue.prefix(7)) }).sorted(by: >)
    }

    private func monthTitle(_ month: String) -> String {
        let parts = month.split(separator: "-")
        return parts.count == 2 ? "\(parts[1])/\(parts[0])" : month
    }

    var body: some View {
        List {
            Section {
                Picker(model.t("Phạm vi", "Range"), selection: $scope) {
                    Text(model.t("Tháng này", "This month")).tag(Scope.current)
                    Text(model.t("Tháng trước", "Last month")).tag(Scope.previous)
                    Text(model.t("Chọn tháng", "Choose month")).tag(Scope.choose)
                    Text(model.t("Tất cả", "All time")).tag(Scope.all)
                }
                .pickerStyle(.segmented)
                if scope == .choose {
                    Picker(model.t("Tháng/năm", "Month/year"),
                           selection: Binding(get: { selectedMonth ?? model.currentHistoryMonth },
                                              set: { selectedMonth = $0 })) {
                        ForEach(months, id: \.self) { Text(monthTitle($0)).tag($0) }
                    }
                }
                Picker(model.t("Trạng thái", "Status"), selection: $status) {
                    Text(model.t("Tất cả", "All")).tag(nil as MonthlyAttendanceHistory.Status?)
                    Text(model.t("Thiếu giờ RA", "Missing checkout")).tag(Optional(MonthlyAttendanceHistory.Status.unresolved))
                    Text(model.t("Đã có giờ RA", "Checkout recorded")).tag(Optional(MonthlyAttendanceHistory.Status.resolved))
                }
            }
            Section(model.t("Lịch sử chấm công", "Attendance history")) {
                let days = model.monthlyHistory.days(month: month, status: status)
                if days.isEmpty {
                    Text(model.t("Không có bản ghi trong phạm vi này.", "No records in this range."))
                        .foregroundStyle(.secondary)
                }
                ForEach(days, id: \.self) { day in
                    if let entry = model.monthlyHistory.entries[day] {
                        let resolved = entry.status == .resolved
                        LabeledContent {
                            VStack(alignment: .trailing) {
                                Text(resolved ? model.t("Đã có giờ RA", "Checkout recorded") : model.t("Thiếu giờ RA", "Missing checkout"))
                                Text(entry.source == .legacy ? model.t("Dữ liệu đã nhập", "Imported data") : "Base.vn")
                                    .foregroundStyle(.secondary)
                            }
                        } label: {
                            Label(day.rawValue, systemImage: resolved ? "checkmark.circle" : "exclamationmark.circle")
                        }
                    }
                }
            }
            Section(model.t("Ngoại lệ đã dùng", "Exceptions used")) {
                let events = model.exceptions.filter { event in
                    month == nil || String(event.day.rawValue.prefix(7)) == month
                }
                if events.isEmpty {
                    Text(model.t("Chưa dùng ngoại lệ.", "No exceptions used.")).foregroundStyle(.secondary)
                }
                ForEach(events) { event in
                    LabeledContent {
                        Text(event.reason.title(in: model))
                    } label: {
                        Text(model.timestamp(event.date))
                        Text(event.day.rawValue).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

extension ExceptionReason {
    @MainActor
    func title(in model: Model) -> String {
        switch self {
        case .urgent: model.t("Cần tắt máy khẩn cấp", "Urgent shutdown")
        case .network: model.t("Không truy cập được Base", "Base is unavailable")
        case .other: model.t("Lý do khác", "Other reason")
        }
    }
}

struct GuardView: View {
    @ObservedObject var model: Model
    let preview: Bool
    var request: SessionEnd = .shutdown
    var decision: (Bool) -> Void = { _ in }
    @State private var reason = ExceptionReason.other

    private var continueTitle: String {
        switch request {
        case .restart: model.t("Tiếp tục khởi động lại", "Continue Restart")
        case .logout: model.t("Tiếp tục đăng xuất", "Continue Log Out")
        default: model.t("Tiếp tục tắt máy", "Continue Shut Down")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(preview ? model.t("Xem trước cảnh báo", "Warning preview")
                  : model.t("Ca còn mở", "Open shift"), systemImage: "shield.lefthalf.filled")
                .font(.title2.weight(.semibold))
                .foregroundStyle(.orange)
            Text(preview
                 ? model.t("Cảnh báo khi macOS báo kết thúc phiên và ca hiện tại có giờ vào đã xác minh nhưng chưa có giờ ra.",
                           "A recognized macOS session-end request can show a warning for the current shift with a verified check-in and no checkout.")
                 : model.t("Ca hiện tại chưa có giờ RA. Yêu cầu sẽ tiếp tục sau tối đa 12 giây.",
                           "The current shift has no checkout. The request continues after at most 12 seconds."))
            if preview {
                Picker(model.t("Lý do", "Reason"), selection: $reason) {
                    ForEach(ExceptionReason.allCases, id: \.self) { Text($0.title(in: model)).tag($0) }
                }
                Button(model.t("Cho phép yêu cầu tiếp theo", "Allow next session-end request")) {
                    model.armException(reason: reason)
                }
                if let valid = model.exceptionUntil {
                    Text(model.t("Ngoại lệ có hiệu lực một lần đến \(model.clock(valid)).",
                                 "The one-use override is valid until \(model.clock(valid))."))
                        .foregroundStyle(.secondary)
                }
            }
            HStack {
                Button(model.t("Mở Base.vn", "Open Base.vn")) {
                    if !preview { decision(false) }
                    model.openBase()
                }
                if !preview {
                    Button(model.t("Tiếp tục làm việc", "Keep Working")) { decision(false) }
                    Spacer()
                    Button(continueTitle) { decision(true) }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(20)
    }
}


/// Arrange controls by their ideal widths before proposing column widths.
private struct ReminderActionLayout: Layout {
    let spacing: CGFloat = 8

    private func columns(width: CGFloat, sizes: [CGSize]) -> Int {
        guard sizes.count > 1, let widest = sizes.map(\.width).max() else { return 1 }
        return width >= (widest * 2 + spacing).rounded(.up) ? 2 : 1
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let width = proposal.width ?? 2 * (sizes.map(\.width).max() ?? 0) + spacing
        let count = columns(width: width, sizes: sizes)
        let rows = (sizes.count + count - 1) / count
        let height = sizes.map(\.height).max() ?? 0
        return CGSize(width: width, height: CGFloat(rows) * height + CGFloat(max(0, rows - 1)) * spacing)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let count = columns(width: bounds.width, sizes: sizes)
        let width = (bounds.width - CGFloat(count - 1) * spacing) / CGFloat(count)
        let height = sizes.map(\.height).max() ?? 0
        for (index, view) in subviews.enumerated() {
            view.place(at: CGPoint(x: bounds.minX + CGFloat(index % count) * (width + spacing),
                                   y: bounds.minY + CGFloat(index / count) * (height + spacing)),
                       anchor: .topLeading, proposal: ProposedViewSize(width: width, height: height))
        }
    }
}

enum ReminderPreviewCase: CaseIterable {
    case checkIn, checkOut, offline

    var state: ReminderPanelState {
        switch self {
        case .checkIn: .missing(.checkIn)
        case .checkOut: .missing(.checkOut)
        case .offline: .unavailable(.offline)
        }
    }
}

@MainActor
final class ReminderPreviewSelection: ObservableObject {
    @Published var scenario: ReminderPreviewCase = .checkOut
}

struct CheckoutReminderPanel: View {
    @ObservedObject var model: Model
    @ObservedObject var selection: ReminderPreviewSelection
    let preview: Bool
    let onHeight: (CGFloat) -> Void
    let dismissPreview: () -> Void
    @State private var confirmationFor: String?
    @Environment(\.dynamicTypeSize) private var textSize

    private var scale: CGFloat {
        switch textSize {
        case .xLarge: 1.12
        case .xxLarge: 1.24
        case .xxxLarge: 1.35
        case .accessibility1: 1.46
        case .accessibility2: 1.6
        case .accessibility3: 1.75
        case .accessibility4: 1.9
        case .accessibility5: 2
        default: 1
        }
    }

    private struct Details {
        let state: ReminderPanelState
        let kind: AttendanceReminderKind
        let target: String
        let checkIn: String
        let checkOut: String
        let lastVerified: String
        let next: String?
        let snoozeMinutes: Int
        var atShiftBoundary = true
        var early = false
        var today = true
    }

    private enum ActionStyle {
        case primary, secondary, quiet
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if preview {
                    previewHeader
                    contents(previewDetails, identifier: nil)
                    ReminderPreviewCloseButton(title: model.t("Đóng bản thử", "Close preview"), dismiss: dismissPreview)
                } else if let reminder = model.activeReminder, let id = model.persistentReminderID {
                    contents(productionDetails(for: reminder), identifier: id)
                }
            }
            .font(.system(size: 13 * scale))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }, action: onHeight)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var previewHeader: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                previewBadge.fixedSize()
                Spacer(minLength: 6)
                scenarioPicker.fixedSize()
            }
            VStack(alignment: .leading, spacing: 6) {
                previewBadge
                scenarioPicker
            }
        }
    }

    private var previewBadge: some View {
        Text(model.t("Bản thử · Dữ liệu mô phỏng", "Preview · Simulated data"))
            .font(.system(size: 11 * scale, weight: .medium)).foregroundStyle(.secondary)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(.primary.opacity(0.06), in: Capsule())
    }

    private var scenarioPicker: some View {
        Picker(model.t("Tình huống", "Scenario"), selection: $selection.scenario) {
            Text(model.t("Thiếu giờ vào", "Missing check-in")).tag(ReminderPreviewCase.checkIn)
            Text(model.t("Thiếu giờ ra", "Missing checkout")).tag(ReminderPreviewCase.checkOut)
            Text(model.t("Mất kết nối", "Offline")).tag(ReminderPreviewCase.offline)
        }
        .labelsHidden().pickerStyle(.menu).controlSize(.small)
    }

    private var noPunch: String { model.t("Chưa có", "None yet") }

    private var previewDetails: Details {
        let checkIn = selection.scenario == .checkIn
        let offline = selection.scenario == .offline
        return Details(state: selection.scenario.state, kind: checkIn ? .checkIn : .checkOut,
                       target: checkIn ? "08:30" : "18:00", checkIn: offline ? "—" : checkIn ? noPunch : "08:12",
                       checkOut: offline ? "—" : noPunch,
                       lastVerified: offline ? "—" : checkIn ? "08:31" : "17:59",
                       next: checkIn ? "08:35" : "18:05", snoozeMinutes: 5)
    }

    private func productionDetails(for plan: AttendanceReminderPlan) -> Details {
        let now = Date()
        let calendar = model.preferences.schedule.calendar
        let key = plan.key
        let boundary = key.kind == .checkIn ? key.shiftStart : key.shiftEnd
        let state = model.reminderPanelState(for: plan, now: now)
        let record = model.reminderPanelRecord(for: key)
        func time(_ value: Date) -> String {
            calendar.isDate(value, inSameDayAs: now) ? model.scheduleClock(value) : model.timestamp(value)
        }
        let checkIn: String
        let checkOut: String
        switch state {
        case .missing(.checkIn):
            checkIn = noPunch
            checkOut = noPunch
        case .missing(.checkOut):
            checkIn = model.scheduleClock(record?.checkIn)
            checkOut = noPunch
        case .unavailable:
            checkIn = "—"
            checkOut = "—"
        }
        let nextPlan = model.reminderPlans[key.kind]
        let next: String? = nextPlan?.at.flatMap { date in
            nextPlan?.key == key && date > now && model.preferences.reminders.effectivePresentation == .persistent
                ? time(date) : nil
        }
        return Details(state: state, kind: key.kind, target: model.scheduleClock(key.scheduled),
                       checkIn: checkIn, checkOut: checkOut, lastVerified: record.map { time($0.verifiedAt) } ?? "—",
                       next: next, snoozeMinutes: model.preferences.reminders.interval, atShiftBoundary: key.scheduled == boundary,
                       early: plan.isEarly || now < boundary, today: calendar.isDate(boundary, inSameDayAs: now))
    }

    private func contents(_ details: Details, identifier: String?) -> some View {
        let copy = details.state.copy(vietnamese: model.preferences.language == .vi,
                                      early: details.early, today: details.today)
        let reconnect = details.state == .unavailable(.reconnect)
        let verifying = details.state == .unavailable(.verifying)
        let unavailable: Bool = if case .unavailable = details.state { true } else { false }
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 10) {
                Group {
                    if verifying { ProgressView().controlSize(.small) }
                    else {
                        Image(systemName: unavailable ? "exclamationmark.circle" : "clock")
                            .font(.system(size: 16 * scale, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                }
                .frame(width: 30 * scale, height: 30 * scale)
                .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 5) {
                    Text(copy.title).font(.system(size: 20 * scale, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    Text(copy.message).foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
            }

            informationCard(details)

            if let identifier, confirmationFor == identifier {
                Text(model.t("Bỏ qua lời nhắc cho ca này? Giờ chấm công trên Base.vn giữ nguyên.",
                             "Skip reminders for this shift? Your attendance on Base.vn stays unchanged."))
                ReminderActionLayout {
                    action(model.t("Bỏ qua ca này", "Skip this shift"), style: .primary) {
                        model.handleReminder(.dismiss, identifier: identifier)
                    }
                    action(model.t("Đã xử lý", "Acknowledge"), style: .secondary) {
                        model.acknowledgeReminder(identifier)
                    }
                    action(model.t("Quay lại", "Go back")) { confirmationFor = nil }
                }
            } else {
                ReminderActionLayout {
                    action(reconnect ? model.t("Kết nối lại", "Reconnect") : model.t("Mở Base.vn", "Open Base.vn"),
                           style: .primary) {
                        guard identifier != nil else { return }
                        if reconnect { model.connectNativeBase() } else { model.openBase() }
                    }
                    action(unavailable ? model.t("Thử lại", "Try again") : model.t("Xác minh lại", "Verify again"),
                           style: .secondary) {
                        guard identifier != nil else { return }
                        Task { await model.requestRefresh() }
                    }
                    .disabled(verifying || (identifier != nil && !model.canRequestRefresh))
                    action(model.t("Hoãn \(details.snoozeMinutes) phút", "Snooze \(details.snoozeMinutes) min")) {
                        if let identifier { model.handleReminder(.snooze, identifier: identifier) }
                    }
                    action(model.t("Bỏ qua lần này", "Skip this time")) { confirmationFor = identifier }
                }
                .disabled(identifier == nil)
                if let next = details.next {
                    Text(model.t("Sẽ nhắc lại lúc \(next)", "Next reminder at \(next)"))
                        .foregroundStyle(.secondary).monospacedDigit()
                }
            }
        }
    }

    private func informationCard(_ details: Details) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
            informationRow(targetLabel(details), details.target)
            informationRow(model.t("Giờ vào", "Check-in"), details.checkIn)
            informationRow(model.t("Giờ ra", "Checkout"), details.checkOut)
            informationRow(model.t("Xác minh gần nhất", "Last verified"), details.lastVerified)
        }
        .padding(12)
        .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
    }

    private func informationRow(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel("\(title), \(value)")
            Text(value).fontWeight(.medium).monospacedDigit().multilineTextAlignment(.trailing)
                .gridColumnAlignment(.trailing)
                .accessibilityHidden(true)
        }
    }

    private func targetLabel(_ details: Details) -> String {
        switch (details.kind, details.atShiftBoundary) {
        case (.checkIn, true): model.t("Giờ làm việc", "Shift start")
        case (.checkOut, true): model.t("Giờ tan ca", "Shift end")
        case (.checkIn, false): model.t("Giờ nhắc vào", "Check-in reminder")
        case (.checkOut, false): model.t("Giờ nhắc ra", "Checkout reminder")
        }
    }

    private func action(_ title: String, style: ActionStyle = .quiet, perform: @escaping () -> Void) -> some View {
        let button = Button(action: perform) {
            Text(title)
                .font(.system(size: 13 * scale, weight: style == .quiet ? .regular : .medium))
                .lineLimit(1)
                .fixedSize()
                .frame(maxWidth: .infinity, minHeight: 30 * scale)
                .padding(.horizontal, 10)
                .contentShape(Rectangle())
        }
        return Group {
            switch style {
            case .primary: button.buttonStyle(.borderedProminent)
            case .secondary: button.buttonStyle(.bordered)
            case .quiet: button.buttonStyle(.borderless)
            }
        }
        .buttonBorderShape(.roundedRectangle(radius: 9))
    }
}

private struct ReminderPreviewCloseButton: NSViewRepresentable {
    let title: String
    let dismiss: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(dismiss: dismiss) }

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(title: title, target: context.coordinator, action: #selector(Coordinator.close))
        button.identifier = NSUserInterfaceItemIdentifier("close-reminder-preview")
        button.bezelStyle = .rounded
        button.controlSize = .large
        button.keyEquivalent = "\r"
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        button.title = title
        context.coordinator.dismiss = dismiss
    }

    @MainActor
    final class Coordinator: NSObject {
        var dismiss: () -> Void
        init(dismiss: @escaping () -> Void) { self.dismiss = dismiss }
        @objc func close() { dismiss() }
    }
}
