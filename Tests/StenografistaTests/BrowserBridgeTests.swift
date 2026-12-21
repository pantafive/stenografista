@testable import BrowserBridgeKit
import Darwin
import Foundation
@testable import Stenografista
import Testing

@Test func bridgeRecognisesBrowserLaunches() {
    let manifest = "/Users/x/Library/Application Support/Mozilla/NativeMessagingHosts/com.stenografista.speakers.json"
    #expect(BrowserBridge.isHostInvocation(["app", manifest, "speakers@stenografista.com"]))
    #expect(BrowserBridge.isHostInvocation(["app", "chrome-extension://abcdefghijklmnop/"]))
    #expect(!BrowserBridge.isHostInvocation(["app"]))
    #expect(!BrowserBridge.isHostInvocation(["app", manifest, "other@example.com"]))
    #expect(!BrowserBridge.isHostInvocation(["app", "--call-names", "x.m4a"]))
}

@Test func bridgeFramesRoundTripThroughAPipe() {
    var fds: [Int32] = [0, 0]
    #expect(pipe(&fds) == 0)
    defer { close(fds[0]); close(fds[1]) }
    let message = Data(#"{"type":"hello","name":"Анна"}"#.utf8)
    #expect(BrowserBridge.writeAll(fds[1], BrowserBridge.frame(message)))
    #expect(BrowserBridge.readFrame(fds[0]) == message)
}

@Test func bridgeManifestPointsAtTheHelperAndDisappearsWithoutIt() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: home) }
    let helper = home + "/Stenografista.app/Contents/MacOS/" + BrowserBridge.helperName
    try FileManager.default.createDirectory(
        atPath: URL(fileURLWithPath: helper).deletingLastPathComponent().path, withIntermediateDirectories: true
    )
    #expect(FileManager.default.createFile(atPath: helper, contents: Data(), attributes: [.posixPermissions: 0o755]))
    let support = home + "/Library/Application Support/"
    try FileManager.default.createDirectory(atPath: support + "Google/Chrome", withIntermediateDirectories: true)
    try BrowserBridge.installHostManifests(hostPath: helper, home: home)
    let chrome = support + "Google/Chrome/NativeMessagingHosts/com.stenografista.speakers.json"
    let chromeData = try #require(FileManager.default.contents(atPath: chrome))
    let chromeJSON = try #require(try JSONSerialization.jsonObject(with: chromeData) as? [String: Any])
    #expect(chromeJSON["allowed_origins"] as? [String] == BrowserBridge.chromeExtensionIDs.map { "chrome-extension://\($0)/" })
    #expect(chromeJSON["path"] as? String == helper)
    #expect(!FileManager.default.fileExists(atPath: support + "Chromium"))
    let path = home + "/Library/Application Support/Mozilla/NativeMessagingHosts/com.stenografista.speakers.json"
    let data = try #require(FileManager.default.contents(atPath: path))
    let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(json["type"] as? String == "stdio")
    #expect(json["allowed_extensions"] as? [String] == ["speakers@stenografista.com"])
    #expect(json["path"] as? String == helper)

    try FileManager.default.removeItem(atPath: helper)
    try BrowserBridge.installHostManifests(hostPath: helper, home: home)
    #expect(!FileManager.default.fileExists(atPath: path))
    #expect(!FileManager.default.fileExists(atPath: chrome))
}

@Test func bridgeTrustsOnlyProcessesFromTheSameAppBundle() {
    #expect(BrowserBridge.bundleRoot(of: "/Applications/Stenografista.app/Contents/MacOS/stenografista-browser-host")
        == "/Applications/Stenografista.app")
    #expect(BrowserBridge.bundleRoot(of: "/usr/local/bin/stenografista") == nil)
}

@Test func bridgeHostNoticesAReplacedExecutable() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("host-\(UUID().uuidString)").path
    defer { try? FileManager.default.removeItem(atPath: path) }
    try Data("old".utf8).write(to: URL(fileURLWithPath: path))
    let before = BrowserBridgeHost.inode(of: path)
    try Data("new".utf8).write(to: URL(fileURLWithPath: path), options: .atomic)
    #expect(before != nil)
    #expect(BrowserBridgeHost.inode(of: path) != before)
}

@Test func bridgeServerLeavesAListeningSocketToItsOwner() throws {
    let socketPath = FileManager.default.temporaryDirectory.appendingPathComponent("b\(UUID().uuidString.prefix(8)).sock").path
    let owner = BrowserBridgeServer(store: CallTimelineStore(), socketPath: socketPath)
    #expect(owner.start())
    defer { owner.stop() }
    let second = BrowserBridgeServer(store: CallTimelineStore(), socketPath: socketPath)
    #expect(!second.start())
    #expect(owner.isListening)
    #expect(!second.isListening)
    second.stop()
    let fd = try #require(BrowserBridge.connectSocket(socketPath))
    close(fd)
}

@Test func bridgeServerTracksConnectionAndIngestsStatus() throws {
    let socketPath = FileManager.default.temporaryDirectory.appendingPathComponent("b\(UUID().uuidString.prefix(8)).sock").path
    let server = BrowserBridgeServer(store: CallTimelineStore(), socketPath: socketPath)
    #expect(server.start())
    defer { server.stop() }
    let fd = try #require(BrowserBridge.connectSocket(socketPath))
    let hello: [String: Any] = ["type": "hello", "protocol": 1, "browser": "firefox", "extensionVersion": "0.2.0"]
    let status: [String: Any] = ["type": "status", "protocol": 1, "tabId": 1, "frameId": 0, "payload": ["service": "meet"]]
    #expect(BrowserBridge.writeAll(fd, try #require(BrowserBridge.line(hello))))
    let reply = try #require(BrowserBridge.LineReader(fd: fd).next())
    let state = try #require(try JSONSerialization.jsonObject(with: reply) as? [String: Any])
    #expect(state["type"] as? String == "app")
    #expect(server.isConnected)
    #expect(server.connectedExtensions == ["firefox": "0.2.0"])
    #expect(BrowserBridge.writeAll(fd, try #require(BrowserBridge.line(status))))
    for _ in 0..<50 where server.store.lastContact == nil { usleep(20_000) }
    #expect(server.store.lastContact?.service == "meet")
    close(fd)
    for _ in 0..<50 where server.isConnected { usleep(20_000) }
    #expect(!server.isConnected)
}

@Test func bridgeServerReleasesTheObjectsOfAMessageBeforeTheNextOne() throws {
    final class Probe: @unchecked Sendable {
        weak var object: NSObject?
        var uses = 0
    }
    let probe = Probe()
    let socketPath = FileManager.default.temporaryDirectory.appendingPathComponent("b\(UUID().uuidString.prefix(8)).sock").path
    let server = BrowserBridgeServer(store: CallTimelineStore(), socketPath: socketPath)
    server.onConnectionChange = { _ in
        let object = NSObject()
        probe.object = object
        probe.uses += 1
        _ = Unmanaged.passRetained(object).autorelease()
    }
    #expect(server.start())
    defer { server.stop() }
    let fd = try #require(BrowserBridge.connectSocket(socketPath))
    defer { close(fd) }
    let reader = BrowserBridge.LineReader(fd: fd)
    for type in ["hello", "ping"] {
        #expect(BrowserBridge.writeAll(fd, try #require(BrowserBridge.line(["type": type]))))
        _ = try #require(reader.next())
    }
    #expect(probe.uses == 1)
    #expect(probe.object == nil)
}

@Test func extensionHintOffersTheCallBrowserUntilItsExtensionIsSeenOrDismissed() throws {
    let suite = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { try? FileManager.default.removeItem(atPath: suite + ".plist") }
    let family: (String) -> BrowserExtensionOffer.Browser? = { id in
        id == "org.mozilla.firefox" ? .firefox : BrowserBridge.isChromium(bundleID: id) ? .chrome : nil
    }
    let offer = { (app: String?, fromCall: Bool) in
        BrowserExtensionOffer.hintBrowser(sourceBundleID: app, speakersFromCall: fromCall, defaults: defaults, family: family)
    }
    #expect(offer("org.mozilla.firefox", false) == .firefox)
    #expect(offer("com.google.Chrome", false) == .chrome)
    #expect(offer("com.google.Chrome.helper", false) == .chrome)
    #expect(offer("us.zoom.xos", false) == nil)
    #expect(offer(nil, false) == nil)
    #expect(offer("org.mozilla.firefox", true) == nil)
    defaults.set(true, forKey: "browserExtensionSeen")
    #expect(offer("org.mozilla.firefox", false) == nil)
    #expect(offer("com.microsoft.edgemac", false) == .chrome)
    BrowserExtensionOffer.markSeen(.chrome, defaults: defaults)
    #expect(offer("com.google.Chrome", false) == nil)
    defaults.removePersistentDomain(forName: suite)
    BrowserExtensionOffer.dismissHint(defaults)
    #expect(offer("com.google.Chrome", false) == nil)
}

@Test func callHintNeedsOneBrowserOnTheMicAndNoLiveExtensionForIt() throws {
    let suite = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { try? FileManager.default.removeItem(atPath: suite + ".plist") }
    let family: (String) -> BrowserExtensionOffer.Browser? = { id in
        id == "org.mozilla.firefox" ? .firefox : BrowserBridge.isChromium(bundleID: id) ? .chrome : nil
    }
    let start = Date(timeIntervalSince1970: 1_000)
    let call = { (holders: [String]) in
        BrowserExtensionOffer.callHint(
            families: TapScope.families(of: holders, excluding: []), since: start, family: family
        )
    }
    let chrome = try #require(call(["com.google.Chrome.helper"]))
    #expect(chrome.browser == .chrome)
    #expect(chrome.bundleID == "com.google.Chrome")
    #expect(call(["org.mozilla.firefox"])?.browser == .firefox)
    #expect(call(["us.zoom.xos"]) == nil)
    #expect(call([]) == nil)
    #expect(call(["com.google.Chrome.helper", "us.zoom.xos"]) == nil)
    #expect(call(["com.google.Chrome.helper", "com.microsoft.edgemac"]) == nil)

    let live = { (connected: [String], listening: Bool) in
        BrowserExtensionOffer.liveHint(chrome, connected: connected, bridgeListening: listening, defaults: defaults)
    }
    #expect(live([], true) == chrome)
    #expect(live(["firefox"], true) == chrome)
    #expect(live(["chrome"], true) == nil)
    #expect(live([], false) == nil)
    #expect(BrowserExtensionOffer.liveHint(nil, connected: [String](), bridgeListening: true, defaults: defaults) == nil)

    #expect(!chrome.isDue(at: start.addingTimeInterval(BrowserExtensionOffer.reconnectGrace - 1)))
    #expect(chrome.isDue(at: start.addingTimeInterval(BrowserExtensionOffer.reconnectGrace)))

    BrowserExtensionOffer.dismissHint(defaults)
    #expect(live([], true) == nil)
}
