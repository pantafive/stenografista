import Foundation
import IOKit.pwr_mgt
@testable import Stenografista
import Testing

@Suite(.serialized)
struct ProcessingSleepPreventionTests {
    private func assertionCount() throws -> Int {
        var assertions: Unmanaged<CFDictionary>?
        let result = IOPMCopyAssertionsByProcess(&assertions)
        #expect(result == kIOReturnSuccess)
        let dictionary = try #require(assertions?.takeRetainedValue() as? [Int: [[String: Any]]])
        let entries = dictionary[Int(ProcessInfo.processInfo.processIdentifier)] ?? []
        return entries.filter { ($0[kIOPMAssertionNameKey] as? String) == ProcessingSleepPrevention.reason }.count
    }

    @Test func holdsOneSystemAssertionUntilDisabledOrQueueDrained() throws {
        let baseline = try assertionCount()
        let prevention = ProcessingSleepPrevention()
        prevention.update(enabled: true, hasPendingWork: false)
        #expect(try assertionCount() == baseline)
        prevention.update(enabled: true, hasPendingWork: true)
        prevention.update(enabled: true, hasPendingWork: true)
        #expect(try assertionCount() == baseline + 1)
        prevention.update(enabled: false, hasPendingWork: true)
        #expect(try assertionCount() == baseline)
        prevention.update(enabled: true, hasPendingWork: true)
        #expect(try assertionCount() == baseline + 1)
        prevention.update(enabled: true, hasPendingWork: false)
        #expect(try assertionCount() == baseline)
    }

    @Test func destructionReleasesSystemAssertion() throws {
        let baseline = try assertionCount()
        do {
            let prevention = ProcessingSleepPrevention()
            prevention.update(enabled: true, hasPendingWork: true)
            #expect(try assertionCount() == baseline + 1)
        }
        #expect(try assertionCount() == baseline)
    }
}
