import AppKit
import CoreGraphics
import Foundation
import UniformTypeIdentifiers

@main
struct SessionUXSmoke {
    @MainActor static func main() async {
        guard CommandLine.arguments.count == 4, ["bundle", "background", "quit", "warning", "restart-warning", "menu", "relaunch", "visual", "onboarding"].contains(CommandLine.arguments[3]) else {
            print("Usage: session-ux APP_BUNDLE ISOLATED_HOME bundle|background|quit|warning|restart-warning|menu|relaunch|visual|onboarding")
            exit(2)
        }
        do { try await run() }
        catch {
            print("Session UX smoke failed: \(error)")
            exit(1)
        }
    }

    @MainActor private static func run() async throws {
        let bundle = URL(fileURLWithPath: CommandLine.arguments[1])
        let home = CommandLine.arguments[2]
        let mode = CommandLine.arguments[3]
        if mode == "bundle" {
            try validateBundle(bundle)
            print("Bundle validated at \(bundle.path)")
            return
        }
        guard let identifier = Bundle(url: bundle)?.bundleIdentifier,
              identifier.hasPrefix("vn.clockoutguard.probe."),
              NSRunningApplication.runningApplications(withBundleIdentifier: identifier).isEmpty
        else { throw Failure("Use a signed probe that is not already running") }
        if ["background", "visual", "onboarding"].contains(mode) { try validateBundle(bundle) }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = mode == "visual" || mode == "onboarding"
        config.createsNewApplicationInstance = true
        config.environment = ["CFFIXED_USER_HOME": home]
        if !["background", "relaunch", "visual", "onboarding"].contains(mode) { config.arguments = ["--termination-probe", "--headless-probe"] }
        if mode == "warning" { config.arguments.append("--simulate-session-warning") }
        if mode == "restart-warning" { config.arguments.append("--simulate-session-restart") }
        let directory = URL(fileURLWithPath: home, isDirectory: true)
        let report = directory.appendingPathComponent(["visual", "onboarding"].contains(mode) ? "visual-ux.json" : "menu-ux.json")
        try? FileManager.default.removeItem(at: report)
        if mode == "menu" { config.arguments += ["--menu-ux-probe", report.path] }
        if mode == "background" { config.arguments = ["--background"] }
        if ["visual", "onboarding"].contains(mode) { config.arguments += ["--visual-ux-probe", home] }
        if mode == "onboarding" { config.arguments.append("--onboarding-ux-probe") }
        var app = try await NSWorkspace.shared.openApplication(at: bundle, configuration: config)
        defer { if !app.isTerminated { app.forceTerminate() } }
        for _ in 0..<50 where !app.isFinishedLaunching && !app.isTerminated {
            try await Task.sleep(for: .milliseconds(150))
        }
        guard app.isFinishedLaunching && !app.isTerminated else { throw Failure("App did not stay running") }
        if mode == "background" {
            try await Task.sleep(for: .milliseconds(600))
            let rows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
            let windows = rows.filter { $0["kCGWindowOwnerPID"] as? pid_t == app.processIdentifier && $0["kCGWindowLayer"] as? Int == 0 }
            guard windows.isEmpty else { throw Failure("Background launch opened a window on first start") }
            guard app.activationPolicy == .accessory else { throw Failure("Fresh profile is not menu-bar only") }
            let copy = Process()
            copy.executableURL = bundle.appendingPathComponent("Contents/MacOS/ClockOutGuard")
            copy.environment = ProcessInfo.processInfo.environment.merging(["CFFIXED_USER_HOME": home]) { _, probe in probe }
            try copy.run()
            defer { if copy.isRunning { copy.terminate() } }
            for _ in 0..<25 where copy.isRunning { try await Task.sleep(for: .milliseconds(100)) }
            guard !copy.isRunning else { throw Failure("Duplicate running instance") }
            print("background launch: accessory mode, zero visible windows; duplicate exited; pid=\(app.processIdentifier)")
            try String(app.processIdentifier).write(toFile: home + "/app-pid", atomically: true, encoding: .utf8)
            try await Task.sleep(for: .seconds(12))
        }
        if mode == "visual" { _ = app.activate(options: [.activateAllWindows]) }
        if ["menu", "visual", "onboarding"].contains(mode) {
            for _ in 0..<70 where !FileManager.default.fileExists(atPath: report.path) && !app.isTerminated {
                try await Task.sleep(for: .milliseconds(200))
            }
            guard !app.isTerminated else { throw Failure("Closing Settings terminated the app") }
            let checks = try JSONDecoder().decode([String: Bool].self, from: Data(contentsOf: report))
            let failed = checks.filter { !$0.value }.keys.sorted()
            guard !checks.isEmpty, failed.isEmpty else { throw Failure("Failed menu checks: \(failed)") }
            try validateVector(bundle: bundle)
            print("\(mode): \(checks.filter(\.value).keys.sorted().joined(separator: ", "))")
            if ["visual", "onboarding"].contains(mode) {
                let screenshot = directory.appendingPathComponent(mode == "onboarding" ? "onboarding-welcome.png" : "reminder-preview.png")
                guard let bitmap = NSBitmapImageRep(data: try Data(contentsOf: screenshot)),
                      bitmap.pixelsWide >= 300, bitmap.pixelsHigh >= 220 else {
                    throw Failure("App window did not render")
                }
                print("Rendered app window: \(screenshot.path)")
            }
        }
        if mode == "relaunch" {
            let oldID = app.processIdentifier
            app.forceTerminate()
            for _ in 0..<40 where !app.isTerminated { try await Task.sleep(for: .milliseconds(150)) }
            guard app.isTerminated else { throw Failure("Could not stop the isolated fixture process") }
            app = try await NSWorkspace.shared.openApplication(at: bundle, configuration: config)
            for _ in 0..<40 where !app.isFinishedLaunching && !app.isTerminated {
                try await Task.sleep(for: .milliseconds(150))
            }
            guard app.isFinishedLaunching, !app.isTerminated, app.processIdentifier != oldID
            else { throw Failure("Relaunch did not reclaim the instance lock") }
            print("relaunch: recovered the instance lock after forced process death")
        }
        let started = Date()
        guard app.terminate() else { throw Failure("AppKit did not accept quit request") }
        for _ in 0..<85 where !app.isTerminated {
            try await Task.sleep(for: .milliseconds(200))
        }
        let elapsed = Date().timeIntervalSince(started)
        guard app.isTerminated else { throw Failure("App did not exit by deadline") }
        let warned = mode == "warning" || mode == "restart-warning"
        guard warned ? (11...16).contains(elapsed) : elapsed < 8 else {
            throw Failure("Unexpected termination delay \(elapsed)")
        }
        print("\(mode): AppKit quit finished in \(String(format: "%.1f", elapsed)) seconds")
    }

    private static func validateBundle(_ url: URL) throws {
        guard let bundle = Bundle(url: url), bundle.object(forInfoDictionaryKey: "LSUIElement") as? Bool == true,
              bundle.object(forInfoDictionaryKey: "LSMultipleInstancesProhibited") as? Bool == true,
              let executable = bundle.executableURL, FileManager.default.isExecutableFile(atPath: executable.path),
              let name = bundle.object(forInfoDictionaryKey: "CFBundleIconFile") as? String, name == "AppIcon.icns",
              let iconPath = bundle.url(forResource: "AppIcon", withExtension: "icns"),
              let icon = NSImage(contentsOf: iconPath) else { throw Failure("Agent metadata, executable or app icon missing") }
        let sizes = Set(icon.representations.map(\.pixelsWide))
        guard sizes.contains(16), sizes.contains(32), sizes.contains(1024)
        else { throw Failure("Application icon is missing raster representations") }
        let resolved = NSWorkspace.shared.icon(forFile: url.path)
        guard resolved.isValid, resolved.tiffRepresentation != NSWorkspace.shared.icon(for: .applicationBundle).tiffRepresentation
        else { throw Failure("Workspace resolved the generic application icon") }
    }

    private static func validateVector(bundle: URL) throws {
        let url = bundle.appendingPathComponent("Contents/Resources/StatusMark.pdf")
        guard let pdf = CGPDFDocument(url as CFURL), let page = pdf.page(at: 1)
        else { throw Failure("Missing PDF menu mark") }
        for scale in [1, 2] {
            let size = 18 * scale
            var bytes = [UInt8](repeating: 0, count: size * size * 4)
            try bytes.withUnsafeMutableBytes { buffer in
                guard let context = CGContext(data: buffer.baseAddress, width: size, height: size, bitsPerComponent: 8,
                                              bytesPerRow: size * 4, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                else { throw Failure("Could not render menu mark") }
                context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
                context.drawPDFPage(page)
            }
            let ink = (0..<(size * size)).filter { bytes[$0 * 4 + 3] > 30 }
            guard ink.count > 35 * scale * scale,
                  ink.allSatisfy({ (1..<(size - 1)).contains($0 % size) && (1..<(size - 1)).contains($0 / size) })
            else { throw Failure("Blank or clipped menu mark at \(scale)x") }
        }
    }

    private struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ message: String) { description = message }
    }
}
