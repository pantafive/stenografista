import Foundation

public enum DataMigrator {
    public static let defaultOutputDirectory =
        "~/Library/Application Support/Stenografista/Recordings"

    private static let oldDefaultOutputDirectory = "~/Documents/Stenografista"

    // MARK: - v1 migrations (MeetRecorder → Stenografista)

    private static let v1Migrations: [(old: String, new: String)] = [
        ("~/Documents/MeetRecorder", oldDefaultOutputDirectory),
        ("~/Library/Logs/MeetRecorder", "~/Library/Logs/Stenografista"),
        ("~/Library/Application Support/MeetRecorder",
         "~/Library/Application Support/Stenografista")
    ]

    public static func migrateIfNeeded() {
        let fm = FileManager.default
        for migration in v1Migrations {
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            let oldPath = migration.old.hasPrefix("~/") ? home + migration.old.dropFirst(1) : migration.old
            let newPath = migration.new.hasPrefix("~/") ? home + migration.new.dropFirst(1) : migration.new

            guard fm.fileExists(atPath: oldPath) else { continue }
            guard !fm.fileExists(atPath: newPath) else {
                Log.info(
                    "Skipping migration: \(migration.old) -> \(migration.new)"
                    + " (destination exists)",
                    tag: "Migration"
                )
                continue
            }

            do {
                try fm.moveItem(atPath: oldPath, toPath: newPath)
                Log.info(
                    "Migrated \(migration.old) -> \(migration.new)",
                    tag: "Migration"
                )
            } catch {
                Log.info(
                    "Failed to migrate \(migration.old) -> \(migration.new): "
                    + "\(error.localizedDescription)",
                    tag: "Migration"
                )
            }
        }

        migrateOutputDirectorySetting()
    }

    // MARK: - Debug files saved by default before the switch covered them

    private static let defaultDebugFilesHandledKey = "didHandleDefaultDebugFiles"

    public static func removeDefaultDebugFiles(config: Config, defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: defaultDebugFilesHandledKey) else { return }
        do {
            if !config.saveDebugFiles {
                let library = URL(fileURLWithPath: config.resolvedOutputDirectory)
                let debugFiles = try FileManager.default.contentsOfDirectory(atPath: library.path).filter { name in
                    PathUtils.transcriptDebugSuffixes.contains { name.hasSuffix("_\($0).json") }
                }
                for name in debugFiles {
                    try FileManager.default.removeItem(at: library.appendingPathComponent(name))
                }
                Log.info("Removed \(debugFiles.count) transcript debug file(s)", tag: "Migration")
            }
            defaults.set(true, forKey: defaultDebugFilesHandledKey)
        } catch {
            Log.info("Failed to remove transcript debug files: \(error.localizedDescription)", tag: "Migration")
        }
    }

    private static func migrateOutputDirectorySetting() {
        let defaults = UserDefaults.standard
        guard let saved = defaults.string(forKey: "outputDirectory") else { return }
        if saved == oldDefaultOutputDirectory {
            defaults.set(defaultOutputDirectory, forKey: "outputDirectory")
            Log.info(
                "Migrated outputDirectory setting: \(oldDefaultOutputDirectory)"
                + " -> \(defaultOutputDirectory)",
                tag: "Migration"
            )
        }
    }
}
