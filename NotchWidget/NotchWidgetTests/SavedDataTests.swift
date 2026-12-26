import XCTest
@testable import Notcheee

/// An update must be able to read what older versions saved; losing user data is the worst regression.
final class SavedDataTests: XCTestCase {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    func testReminderFromBeforeAlarmsExisted() throws {
        let r = try decode(Reminder.self, #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","title":"Old","due":700000000}"#)
        XCTAssertEqual(r.title, "Old")
        XCTAssertTrue(r.alarm)
        XCTAssertNil(r.repeatRule)
    }

    func testLayoutSkipsRemovedWidgets() throws {
        let json = #"""
        [{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","kind":"cpu","size":"small"},
         {"id":"6F9619FF-8B86-D011-B42D-00C04FC964FE","kind":"clock","size":"small"}]
        """#
        XCTAssertEqual(WidgetLayout.decode(Data(json.utf8))?.map(\.kind), [.clock])
    }

    func testCorruptLayoutFallsBack() {
        XCTAssertNil(WidgetLayout.decode(Data("not json".utf8)))
        XCTAssertNil(WidgetLayout.decode(nil))
    }

    func testPreferencesFromOlderAndNewerVersions() throws {
        XCTAssertEqual(try decode(NotchPrefs.self, "{}"), NotchPrefs())
        XCTAssertEqual(try decode(NotchPrefs.self, #"{"hotKey":"fromTheFuture","bannerMode":"?"}"#), NotchPrefs())
        XCTAssertEqual(try decode(LockPrefs.self, "{}"), LockPrefs())
        let lock = try decode(LockPrefs.self, #"{"enabled":true,"widgets":["clock","fromTheFuture"],"cardStyle":"?"}"#)
        XCTAssertTrue(lock.enabled)
        XCTAssertEqual(lock.widgets, [.clock])
        XCTAssertEqual(lock.cardStyle, .glass)
    }

    func testLockScreenWidgetsAreOffByDefault() {
        XCTAssertFalse(LockPrefs().enabled)   // they use private macOS calls
    }

    func testRoundTrips() throws {
        var lock = LockPrefs()
        lock.positions = ["clock": CGPoint(x: 0.25, y: 0.5)]
        lock.setSize(.clock, .large)
        XCTAssertEqual(try JSONDecoder().decode(LockPrefs.self, from: JSONEncoder().encode(lock)), lock)
        let layout = WidgetLayout.pinned(WidgetLayout.defaults)
        XCTAssertEqual(WidgetLayout.decode(try JSONEncoder().encode(layout)), layout)
    }
}
