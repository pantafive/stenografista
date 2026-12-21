import BrowserBridgeKit
import Darwin
import Foundation

// MARK: - App side

public final class BrowserBridgeServer: @unchecked Sendable {
    private let socketPath: String
    public let store: CallTimelineStore
    private let verifyPeer: Bool
    private let lock = NSLock()
    private var listenFD: Int32 = -1
    private var peers: [Int32: [String: Any]] = [:]
    public var onConnectionChange: (@Sendable (Bool) -> Void)?

    public init(store: CallTimelineStore, socketPath: String = BrowserBridge.socketPath, verifyPeer: Bool = true) {
        self.store = store
        self.socketPath = socketPath
        self.verifyPeer = verifyPeer
    }

    public var isConnected: Bool {
        lock.lock()
        defer { lock.unlock() }
        return peers.values.contains { $0["type"] as? String == "hello" }
    }

    public var isListening: Bool {
        lock.lock()
        defer { lock.unlock() }
        return listenFD >= 0
    }

    public var connectedExtensions: [String: String] {
        lock.lock()
        defer { lock.unlock() }
        var versions: [String: String] = [:]
        for peer in peers.values {
            guard let browser = peer["browser"] as? String else { continue }
            let version = peer["extensionVersion"] as? String ?? ""
            versions[browser] = max(versions[browser] ?? "", version)
        }
        return versions
    }

    @discardableResult
    public func start() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard listenFD < 0 else { return true }
        guard var addr = BrowserBridge.socketAddress(socketPath) else {
            Log.info("Browser bridge socket path is too long: \(socketPath.utf8.count) bytes", tag: "CallIdentity")
            return false
        }
        try? FileManager.default.createDirectory(atPath: URL(fileURLWithPath: socketPath).deletingLastPathComponent().path,
                                                 withIntermediateDirectories: true)
        if let live = BrowserBridge.connectSocket(socketPath) {
            close(live)
            Log.info("Browser bridge socket is held by another copy of the app", tag: "CallIdentity")
            return false
        }
        unlink(socketPath)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, chmod(socketPath, 0o600) == 0, listen(fd, 8) == 0 else {
            Log.info("Browser bridge socket failed: errno \(errno)", tag: "CallIdentity")
            close(fd)
            return false
        }
        listenFD = fd
        Thread.detachNewThread { [weak self] in self?.acceptLoop(fd) }
        Log.info("Browser bridge listening", tag: "CallIdentity")
        return true
    }

    public func stop() {
        lock.lock()
        let fd = listenFD
        listenFD = -1
        let open = Array(peers.keys)
        lock.unlock()
        if fd >= 0 {
            close(fd)
            if BrowserBridge.connectSocket(socketPath).map({ close($0) }) == nil { unlink(socketPath) }
        }
        for peer in open { shutdown(peer, SHUT_RDWR) }
    }

    private func acceptLoop(_ fd: Int32) {
        while true {
            let client = accept(fd, nil, nil)
            if client < 0 {
                if errno == EINTR { continue }
                return
            }
            BrowserBridge.noSigPipe(client)
            Thread.detachNewThread { [weak self] in self?.serve(client) }
        }
    }

    private func serve(_ fd: Int32) {
        defer { close(fd) }
        guard !verifyPeer || BrowserBridge.peerIsTrusted(fd) else {
            Log.info("Browser bridge rejected an untrusted process (pid \(BrowserBridge.peerPID(fd) ?? -1))", tag: "CallIdentity")
            return
        }
        lock.lock()
        peers[fd] = [:]
        lock.unlock()
        let reader = BrowserBridge.LineReader(fd: fd)
        BrowserBridge.forEachMessage(from: reader.next) { line in
            guard let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return }
            handle(message, fd: fd)
        }
        lock.lock()
        let was = peers.removeValue(forKey: fd)
        lock.unlock()
        if was?["type"] as? String == "hello" {
            Log.info("Browser bridge disconnected (\(was?["browser"] as? String ?? "browser"))", tag: "CallIdentity")
            onConnectionChange?(isConnected)
        }
    }

    private func handle(_ message: [String: Any], fd: Int32) {
        switch message["type"] as? String {
        case "hello":
            lock.lock()
            let first = peers[fd]?["type"] == nil
            peers[fd] = message
            lock.unlock()
            if first {
                let browser = message["browser"] as? String ?? "browser"
                let version = message["extensionVersion"] as? String ?? "?"
                Log.info("Browser bridge connected (\(browser), extension \(version))", tag: "CallIdentity")
                onConnectionChange?(true)
            }
            reply(fd)
        case "status":
            let browser = (peerInfo(fd)?["browser"] as? String) ?? "browser"
            store.ingest(message, from: browser)
        case "ping":
            reply(fd)
        default:
            break
        }
    }

    private func peerInfo(_ fd: Int32) -> [String: Any]? {
        lock.lock()
        defer { lock.unlock() }
        return peers[fd]
    }

    private func reply(_ fd: Int32) {
        let state: [String: Any] = ["type": "app", "version": appVersion, "recording": store.isRecording]
        if let data = BrowserBridge.line(state) { BrowserBridge.writeAll(fd, data) }
    }
}
