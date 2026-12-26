import XCTest
@testable import Headroom

final class AntigravityProviderTests: XCTestCase {

    private let sampleJSON = """
    {
      "response": {
        "groups": [
          {
            "displayName": "Gemini Models",
            "description": "Models within this group: Gemini Flash, Gemini Pro",
            "buckets": [
              {
                "bucketId": "gemini-weekly",
                "displayName": "Weekly Limit Remaining",
                "window": "weekly",
                "remainingFraction": 0.85,
                "resetTime": "2026-11-08T16:00:00Z"
              },
              {
                "bucketId": "gemini-5h",
                "displayName": "Five Hour Limit Remaining",
                "window": "5h",
                "remainingFraction": 0.70,
                "resetTime": "2026-11-01T21:00:00Z"
              }
            ]
          }
        ]
      }
    }
    """.data(using: .utf8)!

    func testParseQuotaSummaryValidData() {
        let readings = AntigravityProvider.parseQuotaSummary(data: sampleJSON)
        XCTAssertNotNil(readings)
        guard let readings else { return }

        // Short window: remaining 70% -> used 30%
        guard let short = readings[.short] else {
            XCTFail("Missing .short reading")
            return
        }
        XCTAssertEqual(short.percentUsed!, 30.0, accuracy: 0.01)
        XCTAssertEqual(short.percentRemaining!, 70.0, accuracy: 0.01)
        XCTAssertTrue(short.isExact)
        XCTAssertNotNil(short.resetsAt)

        // Long window: remaining 85% -> used 15%
        guard let long = readings[.long] else {
            XCTFail("Missing .long reading")
            return
        }
        XCTAssertEqual(long.percentUsed!, 15.0, accuracy: 0.01)
        XCTAssertEqual(long.percentRemaining!, 85.0, accuracy: 0.01)
        XCTAssertTrue(long.isExact)
        XCTAssertNotNil(long.resetsAt)
    }

    func testParseQuotaSummaryWithFractionalSeconds() {
        let json = """
        {
          "response": {
            "groups": [
              {
                "displayName": "Gemini Models",
                "buckets": [
                  {
                    "bucketId": "gemini-5h",
                    "remainingFraction": 0.95,
                    "resetTime": "2026-11-01T21:00:00.123Z"
                  }
                ]
              }
            ]
          }
        }
        """.data(using: .utf8)!

        let readings = AntigravityProvider.parseQuotaSummary(data: json)
        XCTAssertNotNil(readings)
        XCTAssertNotNil(readings?[.short]?.resetsAt)
    }

    func testParseQuotaSummaryEmptyOrMissingGroups() {
        let emptyJSON = "{}".data(using: .utf8)!
        XCTAssertNil(AntigravityProvider.parseQuotaSummary(data: emptyJSON))

        let noBucketsJSON = """
        {
          "response": {
            "groups": []
          }
        }
        """.data(using: .utf8)!
        XCTAssertNil(AntigravityProvider.parseQuotaSummary(data: noBucketsJSON))
    }

    func testSnapshotWithCustomProbe() throws {
        let provider = AntigravityProvider()
        let resetDate = Date(timeIntervalSince1970: 1700000000)
        let sourceDate = Date(timeIntervalSince1970: 1699999000)

        provider.customProbe = {
            ([
                .short: .authoritative(percent: 10.0, resetsAt: resetDate),
                .long: .authoritative(percent: 25.0, resetsAt: resetDate)
            ], sourceDate)
        }

        let snap = try provider.snapshot()
        XCTAssertEqual(snap.provider, .antigravity)
        XCTAssertEqual(snap.planLabel, "Antigravity")
        XCTAssertEqual(snap.sourceDate, sourceDate)
        XCTAssertEqual(snap.readings[.short]?.percentRemaining, 90.0)
        XCTAssertEqual(snap.readings[.long]?.percentRemaining, 75.0)
    }

    func testSnapshotWhenNotInstalled() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let provider = AntigravityProvider()
        provider.customHome = tempDir
        provider.customInstall = AntigravityProvider.Install.none

        XCTAssertFalse(provider.isInstalled())
        let snap = try provider.snapshot()
        XCTAssertEqual(snap.readings[.short]?.percentRemaining, nil)
        if case .unavailable(let reason) = snap.readings[.short]! {
            XCTAssertEqual(reason, "not installed")
        } else {
            XCTFail("Expected .unavailable reading")
        }
    }

    func testWatchRootsIncludesConversationsOrInstalledURL() {
        let provider = AntigravityProvider()
        let roots = provider.watchRoots()
        if provider.isInstalled() {
            XCTAssertFalse(roots.isEmpty)
        }
    }

    // MARK: - CLI (`agy usage --json`) Tests

    func testParseCLIUsageValidSnakeCaseJSON() {
        let cliJSON = """
        {
          "command": {
            "data": {
              "groups": [
                {
                  "name": "Third-Party Models",
                  "buckets": [
                    {
                      "id": "third-party-5h",
                      "remaining_fraction": 0.20,
                      "reset_time": "2026-12-26T22:00:00Z"
                    }
                  ]
                },
                {
                  "display_name": "Gemini Models",
                  "buckets": [
                    {
                      "id": "gemini-5h",
                      "display_name": "5-Hour Limit",
                      "remaining_fraction": 0.65,
                      "reset_time": "2026-12-26T21:00:00Z"
                    },
                    {
                      "id": "gemini-weekly",
                      "display_name": "Weekly Limit",
                      "remaining_fraction": 0.90,
                      "reset_time": "2027-01-02T16:00:00Z"
                    }
                  ]
                }
              ]
            }
          }
        }
        """.data(using: .utf8)!

        let readings = AntigravityProvider.parseCLIUsage(data: cliJSON)
        XCTAssertNotNil(readings)
        guard let readings else { return }

        XCTAssertEqual(readings[.short]?.percentRemaining ?? -1, 65.0, accuracy: 0.01)
        XCTAssertEqual(readings[.short]?.percentUsed ?? -1, 35.0, accuracy: 0.01)
        XCTAssertTrue(readings[.short]?.isExact ?? false)
        XCTAssertNotNil(readings[.short]?.resetsAt)

        XCTAssertEqual(readings[.long]?.percentRemaining ?? -1, 90.0, accuracy: 0.01)
        XCTAssertEqual(readings[.long]?.percentUsed ?? -1, 10.0, accuracy: 0.01)
        XCTAssertTrue(readings[.long]?.isExact ?? false)
        XCTAssertNotNil(readings[.long]?.resetsAt)
    }

    func testParseCLIUsageTreatsEpochSentinelAsNilResetTime() {
        let cliJSON = """
        {
          "command": {
            "data": {
              "groups": [
                {
                  "display_name": "Gemini Models",
                  "buckets": [
                    {
                      "id": "gemini-weekly",
                      "remaining_fraction": 1.0,
                      "reset_time": "1970-01-01T00:00:00Z"
                    }
                  ]
                }
              ]
            }
          }
        }
        """.data(using: .utf8)!

        let readings = AntigravityProvider.parseCLIUsage(data: cliJSON)
        XCTAssertNotNil(readings)
        XCTAssertEqual(readings?[.long]?.percentRemaining ?? -1, 100.0, accuracy: 0.01)
        XCTAssertNil(readings?[.long]?.resetsAt)
    }

    func testParseCLIUsageEmptyOrMalformed() {
        XCTAssertNil(AntigravityProvider.parseCLIUsage(data: Data("{}".utf8)))
        XCTAssertNil(AntigravityProvider.parseCLIUsage(data: Data("not json".utf8)))
        XCTAssertNil(AntigravityProvider.parseCLIUsage(data: Data(#"{"command":{"data":{"groups":[]}}}"#.utf8)))
    }

    func testSnapshotUsesCustomCLIProbe() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let cliJSON = """
        {
          "command": {
            "data": {
              "groups": [
                {
                  "display_name": "Gemini Models",
                  "buckets": [
                    {
                      "id": "gemini-5h",
                      "remaining_fraction": 0.40,
                      "reset_time": "2026-12-26T21:00:00Z"
                    }
                  ]
                }
              ]
            }
          }
        }
        """.data(using: .utf8)!

        let provider = AntigravityProvider()
        provider.customHome = tempDir
        provider.customInstall = .installed(tempDir)
        provider.customCLIProbe = { cliJSON }

        let snap = try provider.snapshot()
        XCTAssertEqual(snap.provider, .antigravity)
        XCTAssertEqual(snap.planLabel, "Antigravity")
        XCTAssertEqual(snap.readings[.short]?.percentRemaining ?? -1, 40.0, accuracy: 0.01)
        XCTAssertTrue(snap.readings[.short]?.isExact ?? false)
    }

    func testSnapshotReportsCLIErrorWhenCustomCLIProbeFails() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let provider = AntigravityProvider()
        provider.customHome = tempDir
        provider.customInstall = .installed(tempDir)
        provider.customCLIProbe = { nil }

        let snap = try provider.snapshot()
        if case .unavailable(let reason) = snap.readings[.short] {
            XCTAssertTrue(reason.contains("agy usage"))
        } else {
            XCTFail("Expected .unavailable reading when customCLIProbe returns nil")
        }
    }

    func testWatchRootsIncludesAntigravityCLIDir() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let cliDir = tempDir.appendingPathComponent(".gemini/antigravity-cli", isDirectory: true)
        try FileManager.default.createDirectory(at: cliDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let provider = AntigravityProvider()
        provider.customHome = tempDir
        provider.customInstall = .installed(cliDir)

        let roots = provider.watchRoots()
        XCTAssertTrue(roots.contains(cliDir))
    }
}
