import Foundation

public enum DiagnosticExporter {
    public static func exportZip() -> String? {
        let fm = FileManager.default
        let reportsDir = DiagnosticReporter.shared.reportsDirectory
        let desktopDir = NSHomeDirectory() + "/Desktop"

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let timestamp = formatter.string(from: Date())
        let zipName = "Stenografista-diagnostics-\(timestamp).zip"
        let zipPath = URL(fileURLWithPath: desktopDir).appendingPathComponent(zipName).path

        let tmpDir = NSTemporaryDirectory() + "/stenografista-export-\(timestamp)"
        let tmpDirURL = URL(fileURLWithPath: tmpDir)
        try? fm.createDirectory(atPath: tmpDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(atPath: tmpDir) }

        let reportsURL = URL(fileURLWithPath: reportsDir)
        if let contents = try? fm.contentsOfDirectory(
            at: reportsURL,
            includingPropertiesForKeys: [.creationDateKey],
            options: .skipsHiddenFiles
        ) {
            let weekAgo = Date().addingTimeInterval(-7 * 86400)
            for fileURL in contents {
                guard fileURL.pathExtension == "txt" else { continue }
                if let attrs = try? fm.attributesOfItem(atPath: fileURL.path),
                   let date = attrs[.creationDate] as? Date,
                   date > weekAgo {
                    let dest = tmpDirURL.appendingPathComponent(fileURL.lastPathComponent).path
                    try? fm.copyItem(atPath: fileURL.path, toPath: dest)
                }
            }
        }

        let logPath = Log.appLogPath
        if fm.fileExists(atPath: logPath) {
            let dest = tmpDirURL.appendingPathComponent("stenografista.log").path
            try? fm.copyItem(atPath: logPath, toPath: dest)
        }

        var sysInfo = "=== SYSTEM INFO ===\n"
        sysInfo += "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)\n"
        sysInfo += "Hardware: \(DiagnosticReporter.hardwareModel())\n"
        sysInfo += "RAM: \(DiagnosticReporter.totalRAM())\n"
        sysInfo += "Disk free: \(DiagnosticReporter.diskFreeSpace())\n"
        sysInfo += "App version: \(appVersion) (\(buildInfo))\n"
        sysInfo += "Export date: \(ISO8601DateFormatter().string(from: Date()))\n"
        let sysInfoPath = tmpDirURL.appendingPathComponent("system_info.txt").path
        try? sysInfo.write(toFile: sysInfoPath, atomically: true, encoding: .utf8)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", "--keepParent", tmpDir, zipPath]
        do {
            try process.run()
            process.waitUntilExit()
            if process.terminationStatus == 0 {
                Log.info("Diagnostic export created: \(zipPath)", tag: "DiagnosticExporter")
                return zipPath
            }
        } catch {
            Log.info("Diagnostic export failed: \(error)", tag: "DiagnosticExporter")
        }

        return nil
    }
}
