import CrashHandler
import Foundation

public enum CrashReporter {
    private static var crashFd: Int32 = -1
    private static var crashReportPath: String?

    public static func install() {
        let reporter = DiagnosticReporter.shared

        if let result = reporter.prepareCrashReportFd() {
            crashFd = result.fd
            crashReportPath = result.path
            crash_handler_install(result.fd)
            Log.info("Crash handler installed (fd=\(result.fd), path=\(result.path))", tag: "CrashReporter")
        } else {
            Log.info("Failed to prepare crash report fd — signal handler not installed", tag: "CrashReporter")
        }

        NSSetUncaughtExceptionHandler { exception in
            Self.handleUncaughtException(exception)
        }
    }

    private static let breadcrumbLock = NSLock()
    private static var baseState = "state=unknown"
    private static var operationDetail: String?

    public static func updateAppState(_ state: String) {
        breadcrumbLock.lock()
        baseState = state
        let combined = composedBreadcrumb()
        breadcrumbLock.unlock()
        writeBreadcrumb(combined)
    }

    public static func updateOperation(_ detail: String?) {
        breadcrumbLock.lock()
        operationDetail = detail
        let combined = composedBreadcrumb()
        breadcrumbLock.unlock()
        writeBreadcrumb(combined)
    }

    private static func composedBreadcrumb() -> String {
        if let detail = operationDetail, !detail.isEmpty {
            return baseState + " | " + detail
        }
        return baseState
    }

    private static func writeBreadcrumb(_ s: String) {
        s.withCString { crash_handler_set_app_state($0) }
    }

    public static func cleanupOnNormalExit() {
        if crashFd >= 0 {
            close(crashFd)
            crashFd = -1
        }
        if let path = crashReportPath {
            let fm = FileManager.default
            if let attrs = try? fm.attributesOfItem(atPath: path),
               let size = attrs[.size] as? UInt64, size == 0 {
                try? fm.removeItem(atPath: path)
            }
            crashReportPath = nil
        }
    }

    private static func handleUncaughtException(_ exception: NSException) {
        let reporter = DiagnosticReporter.shared
        let now = Date()
        let filename = DiagnosticReporter.reportFilename(date: now, type: "crash")
        let path = URL(fileURLWithPath: reporter.reportsDirectory).appendingPathComponent(filename).path

        var report = ""
        report += "=== CRASH REPORT ===\n"
        report += "Timestamp: \(ISO8601DateFormatter().string(from: now))\n"
        report += "Type: Uncaught NSException\n"
        report += "Status: CRASHED\n"
        report += "\n"

        report += "--- Exception ---\n"
        report += "Name: \(exception.name.rawValue)\n"
        report += "Reason: \(exception.reason ?? "unknown")\n"
        report += "\n"

        let symbols = exception.callStackSymbols
        if !symbols.isEmpty {
            report += "--- Stack Trace ---\n"
            for symbol in symbols {
                report += "\(symbol)\n"
            }
            report += "\n"
        }

        report += "--- System State ---\n"
        report += "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)\n"
        report += "Hardware: \(DiagnosticReporter.hardwareModel())\n"
        report += "RAM: \(DiagnosticReporter.totalRAM())\n"
        report += "Disk free: \(DiagnosticReporter.diskFreeSpace())\n"
        report += "App version: \(appVersion) (\(buildInfo))\n"

        try? report.write(toFile: path, atomically: false, encoding: .utf8)

        let symlinkPath = URL(fileURLWithPath: reporter.reportsDirectory).appendingPathComponent("latest").path
        let fm = FileManager.default
        try? fm.removeItem(atPath: symlinkPath)
        try? fm.createSymbolicLink(atPath: symlinkPath, withDestinationPath: filename)

        Log.info("Crash report written: \(filename)", tag: "CrashReporter")
    }
}
