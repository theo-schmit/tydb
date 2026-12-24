import XCTest

/// The app's half of "flagged by <name>": only tyDB's own https main frame gets the saved name.
final class FlagNameBridgeTests: XCTestCase {
    override func setUp() { SharerName.save("Zed Tester") }
    override func tearDown() { SharerName.save(nil) }

    private func reply(_ main: Bool = true, _ scheme: String = "https", host: String) -> String? {
        FlagNameBridge.reply(isMainFrame: main, scheme: scheme, host: host)
    }

    func testOwnHostsInMainFrameGetName() {
        for host in ["memes.marcomiralles.com", "tyepicdb.com", "www.tyepicdb.com", "TyEpicDB.com"] {
            XCTAssertEqual(reply(host: host), "Zed Tester", host)
        }
    }

    func testSubframeGetsNil() { XCTAssertNil(reply(false, host: "tyepicdb.com")) }

    func testHttpGetsNil() { XCTAssertNil(reply(true, "http", host: "tyepicdb.com")) }

    func testForeignAndLookalikeHostsGetNil() {
        for host in ["evil.io", "tyepicdb.com.evil.io", "notmemes.marcomiralles.com", "nottyepicdb.com",
                     "a.tyepicdb.com", "marcomiralles.com", "media.marcomiralles.com", ""] {
            XCTAssertNil(reply(host: host), host)
        }
    }

    func testNoSavedNameGetsNil() {
        SharerName.save(nil)
        XCTAssertNil(reply(host: "tyepicdb.com"))
    }

    func testNameReadAtCallTime() {
        XCTAssertEqual(reply(host: "tyepicdb.com"), "Zed Tester")
        SharerName.save("  Ada\nLovelace  ")
        XCTAssertEqual(reply(host: "tyepicdb.com"), "Ada Lovelace")
        SharerName.save(nil)
        XCTAssertNil(reply(host: "tyepicdb.com"))
    }
}
