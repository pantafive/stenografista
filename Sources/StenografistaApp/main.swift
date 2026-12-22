import AppKit
import AVFoundation
import BrowserBridgeKit
import Foundation
import Stenografista

if BrowserBridge.isHostInvocation(CommandLine.arguments) {
    BrowserBridgeHost().run()
}

#if DEBUG
if CommandLine.arguments.dropFirst().first == "--render-shots" {
    guard CommandLine.arguments.count == 5, ["dark", "light"].contains(CommandLine.arguments[4]) else {
        fputs("Usage: --render-shots <demo directory> <output directory> dark|light\n", stderr)
        exit(2)
    }
    let application = NSApplication.shared
    application.setActivationPolicy(.prohibited)
    Task { @MainActor in
        do {
            try await WebsiteShots.render(demo: CommandLine.arguments[2], output: CommandLine.arguments[3],
                                         appearance: CommandLine.arguments[4] == "light" ? .aqua : .darkAqua)
            exit(0)
        } catch {
            fputs("Screenshot generation failed: \(error)\n", stderr)
            exit(1)
        }
    }
    application.run()
}
if CommandLine.arguments.dropFirst().first == "--time-tabs", CommandLine.arguments.count == 3 {
    let application = NSApplication.shared
    application.setActivationPolicy(.prohibited)
    Task { @MainActor in
        do {
            print(try await TabSwitchTiming.run(library: CommandLine.arguments[2]))
            exit(0)
        } catch {
            fputs("Timing failed: \(error)\n", stderr)
            exit(1)
        }
    }
    application.run()
}
#endif

if CommandLine.arguments.dropFirst().first == "--call-names", CommandLine.arguments.count == 4,
   CommandLine.arguments[3] == "--apply" {
    guard let result = CallIdentityMatcher.apply(mergedPath: CommandLine.arguments[2]) else {
        fputs("Nothing applied: needs transcript, metadata and _call.json beside the recording, " +
              "and labels not already taken from the call timeline\n", stderr)
        exit(1)
    }
    print("applied: \(result.names.count) of \(result.labels.count) labels named, clock shift \(Int(result.shiftMs)) ms")
    exit(0)
}

if CommandLine.arguments.dropFirst().first == "--call-names", (3...4).contains(CommandLine.arguments.count) {
    let mergedPath = CommandLine.arguments[2]
    let callPath = CommandLine.arguments.count == 4 ? CommandLine.arguments[3] : CallIdentityMatcher.callFilePath(for: mergedPath)
    let call: CallTimeline? = {
        guard let data = FileManager.default.contents(atPath: callPath),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if root["calls"] != nil { return CallTimeline.load(fromCallFile: callPath) }
        return CallTimeline.fromStatus(root["timeline"] != nil ? root : ["timeline": root])
    }()
    guard let call,
          let meta = RecordingMetadataStore.load(from: PathUtils.metaPath(for: mergedPath)),
          let transcript = try? SRTParser.parse(contentsOf: PathUtils.transcriptPath(for: mergedPath)) else {
        fputs("Usage: --call-names <recording _merged.m4a path> [call timeline json]; needs transcript, metadata and a timeline\n", stderr)
        exit(2)
    }
    let result = CallIdentityMatcher.match(transcript: transcript.segments, call: call, recordingStart: meta.createdAt)
    print("clock shift: \(Int(result.shiftMs)) ms")
    for m in result.labels {
        let who = m.speaker.map { CallTimeline.displayName(ofSpeaker: $0) ?? $0 } ?? "-"
        let verdict = m.name != nil ? "named" : "unnamed"
        let numbers = String(format: "%5.0f s", m.talkMs / 1000)
        let shares = String(format: "%.0f%% (next %.0f%%)", m.share * 100, m.runnerUpShare * 100)
        print("\(m.label) \(numbers) -> \(who) \(shares) \(verdict)")
    }
    exit(0)
}

if CommandLine.arguments.dropFirst().first == "--write-mcpb-files" {
    guard CommandLine.arguments.count == 3 else {
        fputs("Usage: --write-mcpb-files <directory>\n", stderr)
        exit(2)
    }
    do {
        try ClaudeDesktopExtension.writePackageFiles(to: CommandLine.arguments[2])
        exit(0)
    } catch {
        fputs("Writing the Claude Desktop extension files failed: \(error)\n", stderr)
        exit(1)
    }
}

Log.configure(file: Log.appLogPath)

CrashReporter.install()

DiagnosticReporter.shared.cleanOldReports()

DataMigrator.migrateIfNeeded()

var config = ConfigStore.loadSaved()

if let idx = CommandLine.arguments.firstIndex(of: "--transcribe"),
   idx + 1 < CommandLine.arguments.count {
    let m4aPath = CommandLine.arguments[idx + 1]

    guard FileManager.default.fileExists(atPath: m4aPath) else {
        fputs("Error: file not found: \(m4aPath)\n", stderr)
        exit(1)
    }

    var outputDir: String?
    if let outIdx = CommandLine.arguments.firstIndex(of: "--output"),
       outIdx + 1 < CommandLine.arguments.count {
        let dir = CommandLine.arguments[outIdx + 1]
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        outputDir = dir
    }

    var saveWordsPath: String?
    if let swIdx = CommandLine.arguments.firstIndex(of: "--save-words"),
       swIdx + 1 < CommandLine.arguments.count {
        saveWordsPath = CommandLine.arguments[swIdx + 1]
    }

    var loadWordsPath: String?
    if let lwIdx = CommandLine.arguments.firstIndex(of: "--load-words"),
       lwIdx + 1 < CommandLine.arguments.count {
        loadWordsPath = CommandLine.arguments[lwIdx + 1]
    }

    fputs("Stenografista \(appVersion) — transcribe-only mode\n", stderr)
    fputs("  M4A: \(m4aPath)\n", stderr)
    if loadWordsPath != nil {
        fputs("  Mode: load-words (skipping STT)\n", stderr)
    } else {
        fputs("  STT: \(config.sttModel.rawValue), language: \(config.sttLanguage ?? "auto")\n", stderr)
        if let path = saveWordsPath {
            fputs("  Save words: \(path)\n", stderr)
        }
    }

    let transcriber = PostRecordingPipeline.makeTranscriber(config: config)

    func copyOutputFiles(m4aPath: String, to dir: String) {
        let basename = URL(fileURLWithPath: m4aPath).lastPathComponent
            .replacingOccurrences(of: "_merged.m4a", with: "")
        let fm = FileManager.default
        for suffix in ["transcript.srt", "attribution_debug.json", "reconstruction_debug.json"] {
            let stripped = suffix.replacingOccurrences(of: ".srt", with: "").replacingOccurrences(of: ".json", with: "")
            let ext = suffix.hasSuffix(".srt") ? "srt" : "json"
            let src = PathUtils.derivedPath(from: m4aPath, suffix: stripped, ext: ext)
            let dst = "\(dir)/\(basename)_\(suffix)"
            try? fm.removeItem(atPath: dst)
            try? fm.copyItem(atPath: src, toPath: dst)
        }
    }

    let semaphore = DispatchSemaphore(value: 0)
    var transcribeError: Error?

    Task.detached(priority: .userInitiated) {
        do {
            let result = try await runTranscription(
                transcriber: transcriber, m4aPath: m4aPath,
                loadWordsPath: loadWordsPath, saveWordsPath: saveWordsPath
            )
            if let dir = outputDir { copyOutputFiles(m4aPath: m4aPath, to: dir) }
            printTranscriptionResult(result)
        } catch {
            fputs("Transcription failed: \(error)\n", stderr)
            transcribeError = error
        }
        semaphore.signal()
    }

    semaphore.wait()
    exit(transcribeError != nil ? 1 : 0)
}

private func runTranscription(
    transcriber: Transcriber, m4aPath: String,
    loadWordsPath: String?, saveWordsPath: String?
) async throws -> TranscriptionResult {
    if let loadPath = loadWordsPath {
        guard let data = FileManager.default.contents(atPath: loadPath) else {
            throw NSError(
                domain: "Stenografista", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "load-words file not found: \(loadPath)"]
            )
        }
        let pipelineResult = try JSONDecoder().decode(PipelineResult.self, from: data)
        fputs("  Loaded \(pipelineResult.labeledWords.count) labeled words from \(loadPath)\n", stderr)
        return try transcriber.postProcess(pipelineResult, mergedPath: m4aPath)
    }

    transcriber.startLoadingModels()

    if let savePath = saveWordsPath {
        let pipelineResult = try await transcriber.runPipeline(m4aPath)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        let data = try encoder.encode(pipelineResult)
        try data.write(to: URL(fileURLWithPath: savePath), options: .atomic)
        fputs("  Saved \(pipelineResult.labeledWords.count) labeled words to \(savePath)\n", stderr)
        return try transcriber.postProcess(pipelineResult, mergedPath: m4aPath)
    }

    return try await transcriber.transcribe(m4aPath)
}

private func printTranscriptionResult(_ result: TranscriptionResult) {
    fputs("Transcription complete: \(result.segments.count) segments, \(result.speakers.count) speakers\n", stderr)
    for speaker in result.speakers {
        let count = result.segments.filter { $0.speaker == speaker }.count
        fputs("  \(speaker): \(count) segments\n", stderr)
    }
}

if SingleInstance.handOverToRunningCopy() {
    exit(0)
}

if let idx = CommandLine.arguments.firstIndex(of: "--workdir"),
   idx + 1 < CommandLine.arguments.count {
    let workdir = CommandLine.arguments[idx + 1]
    config.workdirOverride = workdir

    let registryPath = config.resolvedOutputDirectory + "/speaker_registry.json"
    if let data = FileManager.default.contents(atPath: registryPath),
       let entries = try? JSONDecoder().decode([WorkdirSpeakerEntry].self, from: data),
       let host = entries.first(where: { $0.isHost }), let label = host.label {
        config.hostName = label
    }
}

private struct WorkdirSpeakerEntry: Decodable {
    let isHost: Bool
    let label: String?
}

let outputPath = config.resolvedOutputDirectory
let fileManager = FileManager.default
if !fileManager.fileExists(atPath: outputPath) {
    do {
        try fileManager.createDirectory(atPath: outputPath, withIntermediateDirectories: true)
    } catch {
        fputs("Error: cannot create output directory '\(outputPath)': \(error.localizedDescription)\n", stderr)
        exit(1)
    }
}

if config.workdirOverride == nil {
    DataMigrator.removeDefaultDebugFiles(config: config)
}

fputs("Stenografista \(appVersion) starting\n", stderr)
fputs("  Output directory: \(outputPath)\n", stderr)
fputs("  Sample rate: \(config.sampleRate) Hz\n", stderr)
fputs("  Channels: \(config.channels)\n", stderr)
fputs("  Bit depth: \(config.bitsPerSample)\n", stderr)
fputs("  Grace period: \(config.gracePeriodSeconds)s\n", stderr)
fputs("  Debounce: \(config.debounceSeconds)s\n", stderr)
fputs("  Transcription: enabled\n", stderr)
fputs("  STT model: \(config.sttModel.rawValue) (\(config.sttModel.engine))\n", stderr)
fputs("  Language: \(config.sttLanguage ?? "auto")\n", stderr)
fputs("  Summarization: enabled (local LLM)\n", stderr)
fputs("  Summary model: \(config.summaryModel)\n", stderr)
fputs("  Summary prompt: \(config.summaryPrompt.rawValue)\n", stderr)

let nsApp = NSApplication.shared
nsApp.setActivationPolicy(.regular)

let app = App(config: config)

let statusBarController = StatusBarController(app: app)
_ = statusBarController

let singleInstanceObserver = SingleInstance.answerRequests { statusBarController.showHomeWindow() }

AVCaptureDevice.requestAccess(for: .audio) { _ in /* no-op */ }
CoreAudioTapCapture.requestPermission()

do {
    try app.start()
} catch {
    fputs("Error: failed to start: \(error.localizedDescription)\n", stderr)
    exit(1)
}

app.runFirstSystemAudioTestIfNeeded()

fputs("Waiting for microphone activation...\n", stderr)

class AppTerminationDelegate: NSObject, NSApplicationDelegate {
    private var openedFiles = false

    func applicationDidFinishLaunching(_: Notification) {
        let event = NSAppleEventManager.shared().currentAppleEvent
        let launchedAtLogin = event?.eventID == kAEOpenApplication
            && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        if !launchedAtLogin, !openedFiles {
            statusBarController.showHomeWindow()
        }
    }

    func application(_: NSApplication, open urls: [URL]) {
        openedFiles = statusBarController.importOpenedFiles(urls) || openedFiles
    }

    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool {
        false
    }

    func applicationShouldTerminate(_: NSApplication) -> NSApplication.TerminateReply {
        if statusBarController.isQuitting {
            return .terminateNow
        }

        if app.autoUpdater?.isRelaunchingToInstall == true {
            DispatchQueue.main.async { statusBarController.quitToInstallUpdate() }
            return .terminateCancel
        }

        DispatchQueue.main.async { statusBarController.requestQuit() }
        return .terminateCancel
    }

    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows {
            statusBarController.showHomeWindow()
        }
        return true
    }

    func applicationDockMenu(_: NSApplication) -> NSMenu? {
        statusBarController.makeDockMenu()
    }

    func applicationWillTerminate(_: Notification) {
        app.stop(waitForTranscription: false)
        CrashReporter.cleanupOnNormalExit()
    }
}

let terminationDelegate = AppTerminationDelegate()
nsApp.delegate = terminationDelegate

signal(SIGINT, SIG_IGN)
signal(SIGTERM, SIG_IGN)

let sigintSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
let sigtermSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())

for (source, name) in [(sigintSource, "SIGINT"), (sigtermSource, "SIGTERM")] as [(DispatchSourceSignal, String)] {
    source.setEventHandler {
        fputs("\nReceived \(name), stopping...\n", stderr)
        app.stopAndWait()
        fputs("Shutdown complete.\n", stderr)
        exit(0)
    }
    source.resume()
}

withExtendedLifetime((terminationDelegate, singleInstanceObserver)) {
    nsApp.run()
}
