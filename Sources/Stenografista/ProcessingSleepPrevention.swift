import Foundation
import IOKit.pwr_mgt

final class ProcessingSleepPrevention {
    static let reason = "Stenografista processing queue"
    private var assertion: IOPMAssertionID?

    func update(enabled: Bool, hasPendingWork: Bool) {
        guard enabled, hasPendingWork else {
            release()
            return
        }
        guard assertion == nil else { return }
        var identifier: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            Self.reason as CFString,
            &identifier
        )
        if result == kIOReturnSuccess {
            assertion = identifier
        } else {
            Log.info("Could not prevent idle sleep: \(result)", tag: "Power")
        }
    }

    private func release() {
        guard let assertion else { return }
        IOPMAssertionRelease(assertion)
        self.assertion = nil
    }

    deinit {
        release()
    }
}
