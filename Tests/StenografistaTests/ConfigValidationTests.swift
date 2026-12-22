import Foundation
@testable import Stenografista
import Testing

private func clearValidationDefaults() {
    let d = UserDefaults.standard
    for key in [
        "gracePeriodSeconds", "consentTimeoutSeconds", "debounceSeconds",
        "autoCleanAudioDays"
    ] {
        d.removeObject(forKey: key)
    }
}

// MARK: - ConfigStore Boundary Validation Tests (serialized with the persistence tests — shared UserDefaults)

extension ConfigPersistenceTests {
    // MARK: gracePeriodSeconds (0...120)

    @Test func gracePeriodNegativeClampedToZero() {
        defer { clearValidationDefaults() }
        UserDefaults.standard.set(-5.0, forKey: "gracePeriodSeconds")
        let config = ConfigStore.loadSaved()
        #expect(config.gracePeriodSeconds == 0)
    }

    @Test func gracePeriodAboveMaxClampedTo120() {
        defer { clearValidationDefaults() }
        UserDefaults.standard.set(999.0, forKey: "gracePeriodSeconds")
        let config = ConfigStore.loadSaved()
        #expect(config.gracePeriodSeconds == 120)
    }

    @Test func gracePeriodValidPassesThrough() {
        defer { clearValidationDefaults() }
        UserDefaults.standard.set(5.0, forKey: "gracePeriodSeconds")
        let config = ConfigStore.loadSaved()
        #expect(config.gracePeriodSeconds == 5.0)
    }

    @Test func gracePeriodZeroIsValid() {
        defer { clearValidationDefaults() }
        UserDefaults.standard.set(0.0, forKey: "gracePeriodSeconds")
        let config = ConfigStore.loadSaved()
        #expect(config.gracePeriodSeconds == 0.0)
    }

    @Test func gracePeriodMaxBoundaryIsValid() {
        defer { clearValidationDefaults() }
        UserDefaults.standard.set(120.0, forKey: "gracePeriodSeconds")
        let config = ConfigStore.loadSaved()
        #expect(config.gracePeriodSeconds == 120.0)
    }

    // MARK: consentTimeoutSeconds (1...300)

    @Test func consentTimeoutZeroClampedToOne() {
        defer { clearValidationDefaults() }
        UserDefaults.standard.set(0.0, forKey: "consentTimeoutSeconds")
        let config = ConfigStore.loadSaved()
        #expect(config.consentTimeoutSeconds == 1)
    }

    @Test func consentTimeoutNegativeClampedToOne() {
        defer { clearValidationDefaults() }
        UserDefaults.standard.set(-30.0, forKey: "consentTimeoutSeconds")
        let config = ConfigStore.loadSaved()
        #expect(config.consentTimeoutSeconds == 1)
    }

    @Test func consentTimeoutAboveMaxClampedTo300() {
        defer { clearValidationDefaults() }
        UserDefaults.standard.set(3600.0, forKey: "consentTimeoutSeconds")
        let config = ConfigStore.loadSaved()
        #expect(config.consentTimeoutSeconds == 300)
    }

    @Test func consentTimeoutValidPassesThrough() {
        defer { clearValidationDefaults() }
        UserDefaults.standard.set(30.0, forKey: "consentTimeoutSeconds")
        let config = ConfigStore.loadSaved()
        #expect(config.consentTimeoutSeconds == 30.0)
    }

    @Test func consentTimeoutMinBoundaryIsValid() {
        defer { clearValidationDefaults() }
        UserDefaults.standard.set(1.0, forKey: "consentTimeoutSeconds")
        let config = ConfigStore.loadSaved()
        #expect(config.consentTimeoutSeconds == 1.0)
    }

    @Test func consentTimeoutMaxBoundaryIsValid() {
        defer { clearValidationDefaults() }
        UserDefaults.standard.set(300.0, forKey: "consentTimeoutSeconds")
        let config = ConfigStore.loadSaved()
        #expect(config.consentTimeoutSeconds == 300.0)
    }

    // MARK: debounceSeconds (0...10)

    @Test func debounceNegativeClampedToZero() {
        defer { clearValidationDefaults() }
        UserDefaults.standard.set(-1.0, forKey: "debounceSeconds")
        let config = ConfigStore.loadSaved()
        #expect(config.debounceSeconds == 0)
    }

    @Test func debounceAboveMaxClampedTo10() {
        defer { clearValidationDefaults() }
        UserDefaults.standard.set(100.0, forKey: "debounceSeconds")
        let config = ConfigStore.loadSaved()
        #expect(config.debounceSeconds == 10)
    }

    @Test func debounceValidPassesThrough() {
        defer { clearValidationDefaults() }
        UserDefaults.standard.set(0.5, forKey: "debounceSeconds")
        let config = ConfigStore.loadSaved()
        #expect(config.debounceSeconds == 0.5)
    }

    @Test func debounceZeroIsValid() {
        defer { clearValidationDefaults() }
        UserDefaults.standard.set(0.0, forKey: "debounceSeconds")
        let config = ConfigStore.loadSaved()
        #expect(config.debounceSeconds == 0.0)
    }

    // MARK: autoCleanAudioDays (-1, 0, or positive)

    @Test func autoCleanAudioDaysNegativeTwoClampedToZero() {
        defer { clearValidationDefaults() }
        UserDefaults.standard.set(-2, forKey: "autoCleanAudioDays")
        let config = ConfigStore.loadSaved()
        #expect(config.autoCleanAudioDays == 0)
    }

    @Test func autoCleanAudioDaysLargeNegativeClampedToZero() {
        defer { clearValidationDefaults() }
        UserDefaults.standard.set(-100, forKey: "autoCleanAudioDays")
        let config = ConfigStore.loadSaved()
        #expect(config.autoCleanAudioDays == 0)
    }

    @Test func autoCleanAudioDaysMinusOneIsValid() {
        defer { clearValidationDefaults() }
        UserDefaults.standard.set(-1, forKey: "autoCleanAudioDays")
        let config = ConfigStore.loadSaved()
        #expect(config.autoCleanAudioDays == -1)
    }

    @Test func autoCleanAudioDaysZeroIsValid() {
        defer { clearValidationDefaults() }
        UserDefaults.standard.set(0, forKey: "autoCleanAudioDays")
        let config = ConfigStore.loadSaved()
        #expect(config.autoCleanAudioDays == 0)
    }

    @Test func autoCleanAudioDaysPositivePassesThrough() {
        defer { clearValidationDefaults() }
        UserDefaults.standard.set(30, forKey: "autoCleanAudioDays")
        let config = ConfigStore.loadSaved()
        #expect(config.autoCleanAudioDays == 30)
    }

    // MARK: Default values are already in valid range

    @Test func defaultConfigValuesAreWithinValidRanges() {
        let config = Config()
        #expect(config.gracePeriodSeconds >= 0 && config.gracePeriodSeconds <= 120)
        #expect(config.consentTimeoutSeconds >= 1 && config.consentTimeoutSeconds <= 300)
        #expect(config.debounceSeconds >= 0 && config.debounceSeconds <= 10)
        #expect(config.autoCleanAudioDays == -1 || config.autoCleanAudioDays == 0 || config.autoCleanAudioDays > 0)
    }
}
