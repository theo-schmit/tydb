import XCTest

final class TyDBSiteTests: XCTestCase {
    func testOldAndNewAddressesAreBothOwn() {
        for raw in ["https://memes.marcomiralles.com/v/1", "https://tyepicdb.com/v/1", "https://www.tyepicdb.com/?view=scrolling"] {
            XCTAssertTrue(TyDBSite.isOwn(url: URL(string: raw)), raw)
            XCTAssertTrue(ShareQueue.isTyDBLink(raw), raw)
        }
        for raw in ["https://media.marcomiralles.com/1/a.mp4", "https://nottyepicdb.com/", "https://tyepicdb.com.evil.io/", "https://x.com/a/status/1"] {
            XCTAssertFalse(TyDBSite.isOwn(url: URL(string: raw)), raw)
        }
        XCTAssertEqual(TyDBSite.url("/api/widget").absoluteString, "https://memes.marcomiralles.com/api/widget")
    }

    func testPostKeepsMethodOnlyForOwnHosts() {
        let d = KeepMethodOnOwnRedirect()
        var post = URLRequest(url: URL(string: "https://memes.marcomiralles.com/api/feedback")!)
        post.httpMethod = "POST"; post.httpBody = Data("{}".utf8)
        let own = d.redirect(original: post, proposed: URLRequest(url: URL(string: "https://tyepicdb.com/api/feedback")!))
        XCTAssertEqual(own.httpMethod, "POST"); XCTAssertEqual(own.httpBody, Data("{}".utf8))
        XCTAssertEqual(own.url?.host, "tyepicdb.com")
        let foreign = d.redirect(original: post, proposed: URLRequest(url: URL(string: "https://evil.example/x")!))
        XCTAssertNil(foreign.httpBody, "a body must never follow a redirect off tyDB's hosts")
    }

    /// Against a real local redirect server (Tests/redirect_server.py on 127.0.0.1:8765): a 302 turns a plain
    /// URLSession POST into a GET, while the tyDB session keeps POST + body; GET (widget) follows either way.
    func testRealRedirectServer() async throws {
        let base = "http://127.0.0.1:8765"
        do { _ = try await URLSession.shared.data(from: URL(string: base + "/new/ping")!) } catch {
            throw XCTSkip("redirect server not reachable: \(error)")
        }
        func post(_ session: URLSession) async throws -> [String: String] {
            var r = URLRequest(url: URL(string: base + "/old/api/feedback")!)
            r.httpMethod = "POST"; r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = Data(#"{"comment":"hi"}"#.utf8)
            let (data, _) = try await session.data(for: r)
            return try JSONDecoder().decode([String: String].self, from: data)
        }
        let plain = try await post(URLSession(configuration: .ephemeral))
        XCTAssertEqual(plain["method"], "GET", "documents the problem the tyDB session fixes")
        let kept = try await post(URLSession(configuration: .ephemeral,
                                             delegate: KeepMethodOnOwnRedirect(allows: { $0.host == "localhost" }), delegateQueue: nil))
        XCTAssertEqual(kept["method"], "POST"); XCTAssertEqual(kept["body"], #"{"comment":"hi"}"#)
        XCTAssertEqual(kept["path"], "/new/api/feedback"); XCTAssertEqual(kept["type"], "application/json")
        let (data, _) = try await URLSession.shared.data(from: URL(string: base + "/old/api/widget?count=1")!)
        let get = try JSONDecoder().decode([String: String].self, from: data)
        XCTAssertEqual(get["method"], "GET"); XCTAssertEqual(get["path"], "/new/api/widget?count=1")
    }
}
