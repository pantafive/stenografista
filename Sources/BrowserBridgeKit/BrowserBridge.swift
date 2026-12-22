import Darwin
import Foundation
import Security

public enum BrowserBridge {
    public static let hostName = "com.stenografista.speakers"
    public static let firefoxExtensionID = "speakers@stenografista.com"
    public static let chromeExtensionIDs = ["pjpppaamamnpllpjlnligfhakaicdbnh"]
    static let chromiumBrowsers: [(bundleID: String, profileRoot: String)] = [
        ("com.google.Chrome", "Google/Chrome"), ("com.google.Chrome.beta", "Google/Chrome Beta"),
        ("com.google.Chrome.dev", "Google/Chrome Dev"), ("com.google.Chrome.canary", "Google/Chrome Canary"),
        ("org.chromium.Chromium", "Chromium"), ("com.brave.Browser", "BraveSoftware/Brave-Browser"),
        ("com.microsoft.edgemac", "Microsoft Edge"), ("com.vivaldi.Vivaldi", "Vivaldi"),
        ("company.thebrowser.Browser", "Arc/User Data")
    ]
    public static let socketPath = NSHomeDirectory() + "/Library/Application Support/Stenografista/browser-bridge.sock"
    public static let helperName = "stenografista-browser-host"
    public static let maxFrameBytes = 64 << 20

    public static func isChromium(bundleID: String) -> Bool {
        chromiumBrowsers.contains { $0.bundleID.caseInsensitiveCompare(bundleID) == .orderedSame }
    }

    public static func isHostInvocation(_ args: [String]) -> Bool {
        guard args.count >= 2 else { return false }
        if args[1].hasPrefix("chrome-extension://") { return true }
        return args.count >= 3 && args[1].hasSuffix("/\(hostName).json") && args[2] == firefoxExtensionID
    }

    // MARK: - Native messaging framing

    public static func frame(_ json: Data) -> Data {
        var length = UInt32(json.count).littleEndian
        return Data(bytes: &length, count: 4) + json
    }

    public static func readFrame(_ fd: Int32) -> Data? {
        guard let head = readExactly(fd, 4) else { return nil }
        let length = head.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) }
        guard length <= maxFrameBytes else { return nil }
        return length == 0 ? Data() : readExactly(fd, length)
    }

    public static func readExactly(_ fd: Int32, _ count: Int) -> Data? {
        var out = Data(count: count)
        var got = 0
        while got < count {
            let n = out.withUnsafeMutableBytes { read(fd, $0.baseAddress?.advanced(by: got), count - got) }
            if n <= 0 { return nil }
            got += n
        }
        return out
    }

    @discardableResult
    public static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { buf in
            var sent = 0
            while sent < buf.count {
                let n = write(fd, buf.baseAddress?.advanced(by: sent), buf.count - sent)
                if n <= 0 { return false }
                sent += n
            }
            return true
        }
    }

    /// For threads without a run loop: nothing else releases the temporary objects of a message.
    public static func forEachMessage(from next: () -> Data?, _ handle: (Data) -> Void) {
        while let message = next() {
            autoreleasepool { handle(message) }
        }
    }

    // MARK: - Line framing on the app socket

    public final class LineReader {
        private let fd: Int32
        private var buffer = Data()

        public init(fd: Int32) { self.fd = fd }

        public func next() -> Data? {
            while true {
                if let nl = buffer.firstIndex(of: 0x0A) {
                    let line = buffer[buffer.startIndex..<nl]
                    buffer.removeSubrange(buffer.startIndex...nl)
                    return Data(line)
                }
                guard buffer.count < maxFrameBytes else { return nil }
                var chunk = [UInt8](repeating: 0, count: 65_536)
                let n = read(fd, &chunk, chunk.count)
                if n <= 0 { return nil }
                buffer.append(contentsOf: chunk[0..<n])
            }
        }
    }

    public static func line(_ object: [String: Any]) -> Data? {
        (try? JSONSerialization.data(withJSONObject: object)).map { $0 + Data([0x0A]) }
    }

    // MARK: - Peer identity

    public static func peerPID(_ fd: Int32) -> pid_t? {
        var pid: pid_t = 0
        var len = socklen_t(MemoryLayout<pid_t>.size)
        return getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &len) == 0 ? pid : nil
    }

    static func staticCode(of code: SecCode) -> SecStaticCode? {
        var staticCode: SecStaticCode?
        return SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess ? staticCode : nil
    }

    static func executablePath(pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return URL(fileURLWithPath: String(cString: buffer)).resolvingSymlinksInPath().path
    }

    static func teamID(of code: SecStaticCode) -> String? {
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess
        else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }

    public static func bundleRoot(of path: String) -> String? {
        guard let range = path.range(of: ".app/Contents/MacOS/") else { return nil }
        return String(path[..<range.lowerBound]) + ".app"
    }

    public static func peerIsTrusted(_ fd: Int32) -> Bool {
        guard let pid = peerPID(fd), let ownPath = executablePath(pid: getpid()),
              let peerPath = executablePath(pid: pid) else { return false }
        var selfCode: SecCode?
        var peerCode: SecCode?
        let attributes = [kSecGuestAttributePid: Int(pid)] as CFDictionary
        guard SecCodeCopySelf([], &selfCode) == errSecSuccess, let selfCode, let own = staticCode(of: selfCode),
              SecCodeCopyGuestWithAttributes(nil, attributes, [], &peerCode) == errSecSuccess, let peerCode else { return false }
        let sameBundle = bundleRoot(of: ownPath).map { $0 == bundleRoot(of: peerPath) } ?? false
        guard peerPath == ownPath || sameBundle else { return false }
        var requirement: SecRequirement?
        if let team = teamID(of: own) {
            let text = "anchor apple generic and certificate leaf[subject.OU] = \"\(team)\"" as CFString
            guard SecRequirementCreateWithString(text, [], &requirement) == errSecSuccess else { return false }
        }
        return SecCodeCheckValidity(peerCode, [], requirement) == errSecSuccess
    }

    // MARK: - Unix socket

    public static func socketAddress(_ path: String) -> sockaddr_un? {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, b) in bytes.enumerated() { raw[i] = b }
        }
        return addr
    }

    public static func noSigPipe(_ fd: Int32) {
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    public static func connectSocket(_ path: String) -> Int32? {
        guard var addr = socketAddress(path) else { return nil }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard ok == 0 else { close(fd); return nil }
        noSigPipe(fd)
        return fd
    }

    // MARK: - Manifest

    public static func firefoxManifest(executablePath: String) -> [String: Any] {
        ["name": hostName, "description": "Stenografista", "path": executablePath, "type": "stdio",
         "allowed_extensions": [firefoxExtensionID]]
    }

    public static func chromeManifest(executablePath: String) -> [String: Any] {
        ["name": hostName, "description": "Stenografista", "path": executablePath, "type": "stdio",
         "allowed_origins": chromeExtensionIDs.map { "chrome-extension://\($0)/" }]
    }

    public static func installHostManifests(hostPath: String?, home: String = NSHomeDirectory()) throws {
        let support = home + "/Library/Application Support/"
        let file = "/NativeMessagingHosts/\(hostName).json"
        let firefox = support + "Mozilla" + file
        let chromium = chromiumBrowsers.map { support + $0.profileRoot }.filter { FileManager.default.fileExists(atPath: $0) }
        var failures: [Error] = []
        func attempt(_ action: () throws -> Void) {
            do { try action() } catch { failures.append(error) }
        }
        if let hostPath, FileManager.default.isExecutableFile(atPath: hostPath) {
            attempt { try writeManifest(firefoxManifest(executablePath: hostPath), to: firefox) }
            for root in chromium {
                attempt { try writeManifest(chromeManifest(executablePath: hostPath), to: root + file) }
            }
        } else {
            for path in [firefox] + chromium.map({ $0 + file }) where FileManager.default.fileExists(atPath: path) {
                attempt { try FileManager.default.removeItem(atPath: path) }
            }
        }
        if let first = failures.first { throw first }
    }

    static func writeManifest(_ manifest: [String: Any], to path: String) throws {
        try FileManager.default.createDirectory(atPath: URL(fileURLWithPath: path).deletingLastPathComponent().path,
                                                withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: manifest,
                                              options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        if FileManager.default.contents(atPath: path) != data { try data.write(to: URL(fileURLWithPath: path), options: .atomic) }
    }
}

// MARK: - Relay launched by the browser

public final class BrowserBridgeHost: @unchecked Sendable {
    private let socketPath: String
    private let input: Int32
    private let output: Int32
    private let lock = NSLock()
    private let appWriteLock = NSLock()
    private var appFD: Int32 = -1
    private var hello: Data?
    private var lastStatus: Data?
    private let executable = BrowserBridge.executablePath(pid: getpid())
    private let executableInode: UInt64?

    public init(socketPath: String = BrowserBridge.socketPath, input: Int32 = STDIN_FILENO, output: Int32 = STDOUT_FILENO) {
        self.socketPath = socketPath
        self.input = input
        self.output = output
        executableInode = executable.flatMap(Self.inode(of:))
    }

    static func inode(of path: String) -> UInt64? {
        var info = stat()
        return stat(path, &info) == 0 ? UInt64(info.st_ino) : nil
    }

    var executableWasReplaced: Bool {
        guard let executable, let executableInode else { return false }
        return Self.inode(of: executable) != executableInode
    }

    public func run() -> Never {
        signal(SIGPIPE, SIG_IGN)
        Thread.detachNewThread { [self] in connectLoop() }
        BrowserBridge.forEachMessage(from: { BrowserBridge.readFrame(input) }, forward)
        exit(0)
    }

    private func forward(_ message: Data) {
        let type = (try? JSONSerialization.jsonObject(with: message) as? [String: Any])?["type"] as? String
        appWriteLock.lock()
        defer { appWriteLock.unlock() }
        lock.lock()
        if type == "hello" { hello = message }
        if type == "status" { lastStatus = message }
        let fd = appFD
        lock.unlock()
        if fd >= 0 { BrowserBridge.writeAll(fd, message + Data([0x0A])) }
    }

    private func toBrowser(_ object: [String: Any]) {
        guard let json = try? JSONSerialization.data(withJSONObject: object) else { return }
        lock.lock()
        defer { lock.unlock() }
        BrowserBridge.writeAll(output, BrowserBridge.frame(json))
    }

    private func connectLoop() {
        var downReported = false
        while true {
            if executableWasReplaced { exit(0) }
            if let fd = BrowserBridge.connectSocket(socketPath) {
                if BrowserBridge.peerIsTrusted(fd) {
                    session(fd)
                    toBrowser(["type": "app", "connected": false, "reason": "closed"])
                } else {
                    close(fd)
                    if !downReported { toBrowser(["type": "app", "connected": false, "reason": "untrusted"]) }
                }
                downReported = true
            } else if !downReported {
                toBrowser(["type": "app", "connected": false, "reason": "not running"])
                downReported = true
            }
            Thread.sleep(forTimeInterval: 2)
        }
    }

    private func session(_ fd: Int32) {
        appWriteLock.lock()
        lock.lock()
        appFD = fd
        let replay = [hello, lastStatus].compactMap { $0 }
        lock.unlock()
        for message in replay { BrowserBridge.writeAll(fd, message + Data([0x0A])) }
        appWriteLock.unlock()
        let reader = BrowserBridge.LineReader(fd: fd)
        BrowserBridge.forEachMessage(from: reader.next) { line in
            guard var object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return }
            object["connected"] = true
            toBrowser(object)
        }
        lock.lock()
        appFD = -1
        lock.unlock()
        close(fd)
    }
}
