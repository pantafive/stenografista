import Foundation
@testable import Stenografista
import Testing

@Test func aReplyMatchesOnlyItsOwnRequest() {
    let request = UUID().uuidString
    #expect(SingleInstance.isReply(object: request, to: request))
    #expect(!SingleInstance.isReply(object: UUID().uuidString, to: request))
    #expect(!SingleInstance.isReply(object: nil, to: request))
    #expect(!SingleInstance.isReply(object: 42, to: request))
}

@Test func waitingStopsOnAReplyOrAtTheDeadline() {
    let start = Date()
    let deadline = start.addingTimeInterval(SingleInstance.timeout)
    #expect(SingleInstance.keepWaiting(replied: false, now: start, deadline: deadline))
    #expect(!SingleInstance.keepWaiting(replied: true, now: start, deadline: deadline))
    #expect(!SingleInstance.keepWaiting(replied: false, now: deadline, deadline: deadline))
}

@Test func onlyABundledAppWithAnotherCopyRunningAsks() {
    #expect(SingleInstance.shouldAsk(bundleID: "com.pantafive.stenografista", otherInstances: 1))
    #expect(!SingleInstance.shouldAsk(bundleID: "com.pantafive.stenografista", otherInstances: 0))
    #expect(!SingleInstance.shouldAsk(bundleID: nil, otherInstances: 1))
}

@Test func requestAndReplyNamesAreDistinct() {
    let id = "com.pantafive.stenografista"
    #expect(SingleInstance.requestName(id) != SingleInstance.replyName(id))
}

@Test func testRunsNeverTakePartInTheHandshake() {
    #expect(SingleInstance.appBundleID == nil)
    #expect(SingleInstance.answerRequests { /* no-op */ } == nil)
    #expect(!SingleInstance.handOverToRunningCopy())
}
