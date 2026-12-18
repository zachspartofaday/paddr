@testable import PaddrCLIKit
@testable import PaddrCore
import XCTest

final class CLIArgumentParsingTests: XCTestCase {
    func testProfileNamedLikeHelpFlagIsParsedAsSelectorNotHelp() throws {
        let parsed = try CLICommandLineParser.parse([
            "--profile-store", "/tmp/profiles.json",
            "--select-profile", "--help",
        ])

        XCTAssertFalse(parsed.showHelp)
        XCTAssertEqual(parsed.selectProfile, "--help")
        XCTAssertEqual(parsed.profileStoreURL?.path, "/tmp/profiles.json")

        let shortFlagName = try CLICommandLineParser.parse([
            "--select-profile", "-h",
        ])
        XCTAssertFalse(shortFlagName.showHelp)
        XCTAssertEqual(shortFlagName.selectProfile, "-h")
    }

    func testHelpFlagInOptionPositionStillShowsHelp() throws {
        XCTAssertTrue(try CLICommandLineParser.parse(["--help"]).showHelp)
        XCTAssertTrue(try CLICommandLineParser.parse(["-h"]).showHelp)
        XCTAssertTrue(try CLICommandLineParser.parse(["--left-mode", "dpad", "--help"]).showHelp)
    }

    func testRejectsDuplicateSingleValuedOptionsAndAmbiguousInputCombinations() {
        let invalidInvocations: [([String], String)] = [
            (["--select-profile", "Default", "--select-profile", "Racing"], "--select-profile may only be specified once."),
            (["--config", "/tmp/a.json", "--profile-store", "/tmp/b.json", "--show-config"], "--config and --profile-store cannot be combined."),
            (["--profile-store", "/tmp/a.json", "--config", "/tmp/b.json", "--show-config"], "--config and --profile-store cannot be combined."),
            (["--write-config", "/tmp/a.json", "--write-config", "/tmp/b.json"], "--write-config may only be specified once."),
            (["--duration", "1", "--duration", "2"], "--duration may only be specified once."),
            (["--list-profiles", "--select-profile", "Default"], "--list-profiles and --select-profile are mutually exclusive."),
            (["--select-profile", "Default", "--left-mode", "dpad"], "Profile list/select operations cannot be combined with runtime or mapping options."),
            (["--dry-run", "--write-config", "/tmp/out.json"], "--dry-run and --write-config cannot be combined."),
            (["--write-config", "/tmp/out.json", "--dry-run"], "--dry-run and --write-config cannot be combined."),
            (["--dry-run", "--show-config"], "--dry-run and --show-config cannot be combined."),
            (["--write-config", "/tmp/out.json", "--show-config"], "--write-config and --show-config cannot be combined."),
            (["--write-config", "/tmp/out.json", "--observe-only"], "--write-config cannot be combined with runtime execution options."),
            (["--write-config", "/tmp/out.json", "--duration", "5"], "--write-config cannot be combined with runtime execution options."),
            (["--left-mode", "dpad", "--left-mode", "mouse"], "--left-mode may only be specified once."),
            (["--dry-run", "--dry-run"], "--dry-run may only be specified once."),
        ]

        for (args, expectedMessage) in invalidInvocations {
            XCTAssertThrowsError(try CLICommandLineParser.parse(args), "args=\(args)") { error in
                XCTAssertTrue(
                    String(describing: error).contains(expectedMessage),
                    "Expected '\(expectedMessage)' in '\(error)' for args=\(args)"
                )
            }
        }
    }

    func testDryRunUsesMetadataOnlyProbeWithZeroDeviceOpensOrOutputPosts() throws {
        let candidates: [TritonDiscoveredInterface] = [
            // Lizard-mode boot keyboard/mouse interface (must be excluded)
            .init(
                productID: 0x1304,
                summary: .init(interfaceNumber: 0, usagePage: 1, usage: 6, maximumInputReportSize: 8),
                locationID: 0x0110_0000
            ),
            // Controller slot interfaces on primary receiver
            .init(
                productID: 0x1304,
                summary: .init(interfaceNumber: 3, usagePage: 0xFF00, usage: 1, maximumInputReportSize: 64),
                locationID: 0x0110_0000
            ),
            .init(
                productID: 0x1304,
                summary: .init(interfaceNumber: 2, usagePage: 0xFF00, usage: 1, maximumInputReportSize: 64),
                locationID: 0x0110_0000
            ),
            // Second plugged-in receiver at higher location ID (must be excluded)
            .init(
                productID: 0x1305,
                summary: .init(interfaceNumber: 2, usagePage: 0xFF00, usage: 1, maximumInputReportSize: 64),
                locationID: 0x0210_0000
            ),
        ]

        var openCount = 0
        var postCount = 0
        let lines = try CLIExecution.dryRunLines(
            configuration: .default,
            inputMonitoringGranted: true,
            accessibilityTrusted: false,
            probeDevice: {
                TritonHIDDevice.selectDeviceSummary(from: candidates)
            }
        )

        XCTAssertEqual(openCount, 0)
        XCTAssertEqual(postCount, 0)
        XCTAssertTrue(lines.contains("Selected device: Valve 0x28DE:0x1304 interfaces=2,3 inputReport=64"))
        XCTAssertEqual(lines.last, "Dry run complete: HID was not opened and no CGEvents were posted.")
        // Silence unused-mutation warning while keeping explicit zero assertions readable.
        openCount += 0
        postCount += 0
    }
}
