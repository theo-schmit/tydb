import Foundation
import XCTest
@testable import tyDB

final class UpdatePromptTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() {
        suiteName = "update-prompt-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() {
        UserDefaults().removePersistentDomain(forName: suiteName)
    }

    // MARK: - BuildNumber comparison

    func testBuildNumberComparisonOlderEqualNewerAndMalformed() {
        let older = BuildNumber("20261227.161935")
        let equalA = BuildNumber("20261227.193540")
        let equalB = BuildNumber("20261227.193540")
        let newer = BuildNumber("20261227.201500")
        let nextDay = BuildNumber("20261228.000100")

        XCTAssertNotNil(older)
        XCTAssertNotNil(equalA)
        XCTAssertNotNil(newer)
        XCTAssertLessThan(older!, equalA!)
        XCTAssertEqual(equalA!, equalB!)
        XCTAssertLessThan(equalA!, newer!)
        XCTAssertLessThan(newer!, nextDay!)

        // Numeric segment comparison (not lexicographical): .9 < .10
        XCTAssertLessThan(BuildNumber("20261227.9")!, BuildNumber("20261227.10")!)

        // Malformed values are rejected safely
        XCTAssertNil(BuildNumber(nil))
        XCTAssertNil(BuildNumber(""))
        XCTAssertNil(BuildNumber("   "))
        XCTAssertNil(BuildNumber("abc"))
        XCTAssertNil(BuildNumber("20261227."))
        XCTAssertNil(BuildNumber(".193540"))
        XCTAssertNil(BuildNumber("20261227.19a540"))
    }

    // MARK: - Policy evaluation (dismiss suppression & min-build blocking)

    func testPolicyNeverPromptsWhenCurrentIsEqualNewerOrMalformed() {
        XCTAssertEqual(
            UpdatePolicy.evaluate(currentBuild: "20261227.193540", latestBuild: "20261227.193540", minBuild: nil, dismissedBuild: nil),
            .none
        )
        XCTAssertEqual(
            UpdatePolicy.evaluate(currentBuild: "20261227.201500", latestBuild: "20261227.193540", minBuild: nil, dismissedBuild: nil),
            .none
        )
        XCTAssertEqual(
            UpdatePolicy.evaluate(currentBuild: "bad", latestBuild: "20261227.193540", minBuild: nil, dismissedBuild: nil),
            .none
        )
        XCTAssertEqual(
            UpdatePolicy.evaluate(currentBuild: "20261227.161935", latestBuild: nil, minBuild: nil, dismissedBuild: nil),
            .none
        )
    }

    func testOptionalPromptAndDismissSuppressionUntilNewerBuildShips() {
        XCTAssertEqual(
            UpdatePolicy.evaluate(currentBuild: "20261227.161935", latestBuild: "20261227.193540", minBuild: nil, dismissedBuild: nil),
            .optional(latestBuild: "20261227.193540")
        )
        // Dismissed for 193540 -> suppressed
        XCTAssertEqual(
            UpdatePolicy.evaluate(currentBuild: "20261227.161935", latestBuild: "20261227.193540", minBuild: nil, dismissedBuild: "20261227.193540"),
            .none
        )
        // Newer build 201500 ships -> prompts again
        XCTAssertEqual(
            UpdatePolicy.evaluate(currentBuild: "20261227.161935", latestBuild: "20261227.201500", minBuild: nil, dismissedBuild: "20261227.193540"),
            .optional(latestBuild: "20261227.201500")
        )
    }

    func testMinBuildForcesNonDismissibleRequiredPrompt() {
        // Below minBuild -> required even if previously dismissed
        XCTAssertEqual(
            UpdatePolicy.evaluate(
                currentBuild: "20261227.144706",
                latestBuild: "20261227.201500",
                minBuild: "20261227.161935",
                dismissedBuild: "20261227.201500"
            ),
            .required(latestBuild: "20261227.201500")
        )
        // Equal to minBuild but below latest -> optional (not required)
        XCTAssertEqual(
            UpdatePolicy.evaluate(
                currentBuild: "20261227.161935",
                latestBuild: "20261227.201500",
                minBuild: "20261227.161935",
                dismissedBuild: nil
            ),
            .optional(latestBuild: "20261227.201500")
        )
    }

    // MARK: - UpdateManager network, dismiss, and throttling

    private final class MockState: @unchecked Sendable {
        private let lock = NSLock()
        private var _serverLatest = "20261227.201500"
        private var _serverMin: String? = nil
        private var _shouldFail = false
        private var _hits = 0

        var serverLatest: String { get { lock.withLock { _serverLatest } } set { lock.withLock { _serverLatest = newValue } } }
        var serverMin: String? { get { lock.withLock { _serverMin } } set { lock.withLock { _serverMin = newValue } } }
        var shouldFail: Bool { get { lock.withLock { _shouldFail } } set { lock.withLock { _shouldFail = newValue } } }
        var hits: Int { lock.withLock { _hits } }

        func respond(to req: URLRequest) throws -> (HTTPURLResponse, Data) {
            let (fail, latest, min) = lock.withLock { () -> (Bool, String, String?) in
                _hits += 1
                return (_shouldFail, _serverLatest, _serverMin)
            }
            if fail { throw URLError(.notConnectedToInternet) }
            var obj: [String: Any] = ["build": "t123", "iosLatestBuild": latest]
            if let min { obj["iosMinBuild"] = min }
            let data = try JSONSerialization.data(withJSONObject: obj)
            return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
        }
    }

    @MainActor
    func testUpdateManagerFetchesDismissesAndThrottles() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: config)

        var clock = Date(timeIntervalSince1970: 1_798_430_000)
        let mock = MockState()

        MockURLProtocol.store.reset { req, _ in
            try mock.respond(to: req)
        }

        let manager = UpdateManager(
            session: session,
            defaults: defaults,
            currentBuildProvider: { "20261227.193540" },
            nowProvider: { clock },
            throttleInterval: 600,
            endpointURL: URL(string: "https://tyepicdb.com/api/version?format=json")!,
            skipInTestHost: false
        )

        // Network error never shows prompt
        mock.shouldFail = true
        await manager.checkIfNeeded(force: true)
        XCTAssertEqual(manager.prompt, .none)

        // Online: detects newer build
        mock.shouldFail = false
        await manager.checkIfNeeded(force: true)
        XCTAssertEqual(manager.prompt, .optional(latestBuild: "20261227.201500"))
        XCTAssertEqual(mock.hits, 2)

        // Throttled check within 10 minutes does not hit network
        clock = clock.addingTimeInterval(120)
        await manager.checkIfNeeded()
        XCTAssertEqual(mock.hits, 2)

        // Dismiss suppresses prompt for 201500
        manager.dismiss()
        XCTAssertEqual(manager.prompt, .none)
        XCTAssertEqual(manager.dismissedBuild, "20261227.201500")

        // Past throttle window, still suppressed for 201500
        clock = clock.addingTimeInterval(700)
        await manager.checkIfNeeded()
        XCTAssertEqual(mock.hits, 3)
        XCTAssertEqual(manager.prompt, .none)

        // When minBuild is raised above current, prompt becomes required and dismiss() cannot clear it
        mock.serverLatest = "20261227.210000"
        mock.serverMin = "20261227.201500"
        clock = clock.addingTimeInterval(700)
        await manager.checkIfNeeded()
        XCTAssertEqual(manager.prompt, .required(latestBuild: "20261227.210000"))
        manager.dismiss()
        XCTAssertEqual(manager.prompt, .required(latestBuild: "20261227.210000"))
    }
}
