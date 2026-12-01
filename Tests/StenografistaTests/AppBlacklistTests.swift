import Foundation
@testable import Stenografista
import Testing

@Suite("AppBlacklist", .serialized)
struct AppBlacklistTests {
    init() {
        UserDefaults.standard.removeObject(forKey: "excludedAppBundleIDs")
        UserDefaults.standard.synchronize()
    }

    @Test func addAndCheckBlacklist() {
        let blacklist = AppBlacklist()
        #expect(!blacklist.isBlacklisted(bundleID: "com.spotify.client"))

        blacklist.add(bundleID: "com.spotify.client", name: "Spotify")
        #expect(blacklist.isBlacklisted(bundleID: "com.spotify.client"))
        #expect(!blacklist.isBlacklisted(bundleID: "com.apple.Music"))
    }

    @Test func removeFromBlacklist() {
        let blacklist = AppBlacklist()
        blacklist.add(bundleID: "com.spotify.client", name: "Spotify")
        #expect(blacklist.isBlacklisted(bundleID: "com.spotify.client"))

        blacklist.remove(bundleID: "com.spotify.client")
        #expect(!blacklist.isBlacklisted(bundleID: "com.spotify.client"))
    }

    @Test func allEntriesSortedByName() {
        let blacklist = AppBlacklist()
        blacklist.add(bundleID: "com.spotify.client", name: "Spotify")
        blacklist.add(bundleID: "com.apple.Music", name: "Apple Music")
        blacklist.add(bundleID: "com.tidal.desktop", name: "TIDAL")

        let entries = blacklist.allEntries()
        #expect(entries.count == 3)
        #expect(entries[0].name == "Apple Music")
        #expect(entries[1].name == "Spotify")
        #expect(entries[2].name == "TIDAL")
    }

    @Test func blacklistedBundleIDs() {
        let blacklist = AppBlacklist()
        blacklist.add(bundleID: "com.spotify.client", name: "Spotify")
        blacklist.add(bundleID: "com.apple.Music", name: "Apple Music")

        let ids = blacklist.blacklistedBundleIDs
        #expect(ids.contains("com.spotify.client"))
        #expect(ids.contains("com.apple.Music"))
        #expect(ids.count == 2)
    }

    @Test func persistenceViaUserDefaults() {
        let blacklist1 = AppBlacklist()
        blacklist1.add(bundleID: "com.spotify.client", name: "Spotify")

        let blacklist2 = AppBlacklist()
        #expect(blacklist2.isBlacklisted(bundleID: "com.spotify.client"))
        #expect(blacklist2.allEntries().count == 1)
    }

    @Test func isEmpty() {
        let blacklist = AppBlacklist()
        #expect(blacklist.isEmpty)

        blacklist.add(bundleID: "com.spotify.client", name: "Spotify")
        #expect(!blacklist.isEmpty)

        blacklist.remove(bundleID: "com.spotify.client")
        #expect(blacklist.isEmpty)
    }

    @Test func removeNonExistentEntryIsNoOp() {
        let blacklist = AppBlacklist()
        blacklist.remove(bundleID: "com.nonexistent.app")
        #expect(blacklist.isEmpty)
    }

    @Test func addDuplicateUpdatesName() {
        let blacklist = AppBlacklist()
        blacklist.add(bundleID: "com.spotify.client", name: "Spotify")
        blacklist.add(bundleID: "com.spotify.client", name: "Spotify Premium")

        let entries = blacklist.allEntries()
        #expect(entries.count == 1)
        #expect(entries[0].name == "Spotify Premium")
    }
}
