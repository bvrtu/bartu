import Foundation
import Testing
@testable import BartuKit

@Suite("Keyed archive table (no private UID types)")
struct KeyedArchiveTableTests {
    @Test func resolvesReferencesThroughTheXMLForm() throws {
        let data = try NSKeyedArchiver.archivedData(withRootObject: ["title": "Hello", "count": 3] as NSDictionary,
                                                    requiringSecureCoding: false)
        let table = try #require(KeyedArchiveTable(data: data))
        // Somewhere in $objects is the dictionary whose values are references.
        let dictionary = try #require(table.objects.compactMap { $0 as? [String: Any] }.first { $0["NS.keys"] != nil })
        let keys = try #require(dictionary["NS.keys"] as? [Any]).compactMap(table.string)
        let values = try #require(dictionary["NS.objects"] as? [Any]).map(table.resolve)
        #expect(Set(keys) == ["title", "count"])
        #expect(values.contains { $0 as? String == "Hello" })
    }

    @Test func referencesAreOnlySingleKeyUIDDictionaries() {
        #expect(KeyedArchiveTable.referenceIndex(["CF$UID": 4]) == 4)
        #expect(KeyedArchiveTable.referenceIndex(["CF$UID": 4, "other": 1]) == nil)
        #expect(KeyedArchiveTable.referenceIndex("CF$UID") == nil)
    }

    @Test func garbageAndOutOfRangeYieldNothing() throws {
        #expect(KeyedArchiveTable(data: Data("not a plist".utf8)) == nil)
        let plain = try PropertyListSerialization.data(fromPropertyList: ["a": 1], format: .binary, options: 0)
        #expect(KeyedArchiveTable(data: plain) == nil) // no $objects: not an archive
        let data = try NSKeyedArchiver.archivedData(withRootObject: "x" as NSString, requiringSecureCoding: false)
        let table = try #require(KeyedArchiveTable(data: data))
        #expect(table.resolve(["CF$UID": 9999]) == nil)
    }

    @Test func xmlPlistTypes() throws {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let source: [String: Any] = ["s": "text", "i": 42, "r": 1.5, "t": true, "f": false, "d": date, "b": Data([1, 2]), "a": [1, "two"]]
        let xml = try PropertyListSerialization.data(fromPropertyList: source, format: .xml, options: 0)
        let parsed = try #require(PlistXML.parse(xml) as? [String: Any])
        #expect(parsed["s"] as? String == "text")
        #expect(parsed["i"] as? Int == 42)
        #expect(parsed["r"] as? Double == 1.5)
        #expect(parsed["t"] as? Bool == true && parsed["f"] as? Bool == false)
        #expect(parsed["d"] as? Date == date)
        #expect(parsed["b"] as? Data == Data([1, 2]))
        #expect((parsed["a"] as? [Any])?.count == 2)
    }
}

@Suite("OS internal adapters")
struct OSInternalAdapterTests {
    @Test func unverifiedMajorsAreReportedNotHidden() {
        let builds = [OSInternals.macOS27]
        #expect(OSInternals.running(builds, on: OperatingSystemVersion(majorVersion: 27, minorVersion: 1, patchVersion: 0)) == .working)
        #expect(OSInternals.running(builds, on: OperatingSystemVersion(majorVersion: 28, minorVersion: 0, patchVersion: 0))
                == .untestedOS("macOS 28.0"))
        #expect(OSInternals.macOS27.description == "macOS 27.0 (26A428)")
    }

    @MainActor @Test func mediaProviderStates() {
        let module = NowPlayingModule(engine: ActivityEngine(scheduler: ManualScheduler()))
        #expect(MediaRemoteProvider(module: module, enabled: false).state() == .off)
        // Test runner bundle: no adapter bundled → says so, doesn't pretend.
        if case .unavailable = MediaRemoteProvider(module: module, enabled: true).state() {} else {
            Issue.record("expected unavailable without the adapter")
        }
    }

    @MainActor @Test func notificationCenterAdapterReflectsTheSource() {
        let source = AccessibilityNotificationSource(resolver: ApplicationIconResolver(), snapshotter: AXSnapshotter())
        #expect(NotificationCenterAdapter(source: source).state() == .off)
    }
}

