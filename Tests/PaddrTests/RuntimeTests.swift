import CoreGraphics
import Foundation
@testable import PaddrCore
import Synchronization
import XCTest

final class RuntimeTests: XCTestCase {
    func testBothPadsEmitDistinctZoneBindingsAndReleaseIndependently() throws {
        let clock = ManualUptimeClock()
        let output = RecordingOutput()
        let hid = ScriptedHID(clock: clock, steps: [
            .report(neutralReport(), at: 0),
            .report(report(leftTouched: true, rightTouched: true), at: 10),
            .report(report(leftTouched: false, rightTouched: true), at: 20),
            .report(neutralReport(), at: 30),
        ])
        var configuration = PaddrConfiguration.default
        configuration.left.mode = .dpad
        configuration.left.dpadKeys.up = "space"
        configuration.right.mode = .dpad
        configuration.right.dpadKeys.up = "return"

        let result = try run(
            configuration: configuration,
            hid: hid,
            clock: clock,
            output: output,
            events: EventRecorder()
        )

        let space = try KeyCatalog.resolve("space")
        let returnKey = try KeyCatalog.resolve("return")
        XCTAssertEqual(result.summary, TrackpadRunSummary(reportCount: 4, actionCount: 4))
        XCTAssertEqual(output.actions, [
            .key(space, isPressed: true),
            .key(returnKey, isPressed: true),
            .key(space, isPressed: false),
            .key(returnKey, isPressed: false),
        ])
    }

    func testSharedZoneBindingSurvivesCrossingAndOtherPadLiftUntilLastOwnerLifts() throws {
        let clock = ManualUptimeClock()
        let output = RecordingOutput()
        let hid = ScriptedHID(clock: clock, steps: [
            .report(neutralReport(), at: 0),
            .report(report(leftTouched: true, rightTouched: true), at: 10),
            .report(
                report(leftTouched: true, rightTouched: true, leftX: 20_000, leftY: 0),
                at: 20
            ),
            .report(
                report(leftTouched: true, rightTouched: false, leftX: 20_000, leftY: 0),
                at: 30
            ),
            .report(neutralReport(), at: 40),
        ])
        var configuration = PaddrConfiguration.default
        configuration.left.mode = .dpad
        configuration.left.dpadKeys.up = "space"
        configuration.left.dpadKeys.right = "space"
        configuration.right.mode = .dpad
        configuration.right.dpadKeys.up = "space"

        let result = try run(
            configuration: configuration,
            hid: hid,
            clock: clock,
            output: output,
            events: EventRecorder()
        )

        let space = try KeyCatalog.resolve("space")
        XCTAssertEqual(result.summary, TrackpadRunSummary(reportCount: 5, actionCount: 2))
        XCTAssertEqual(output.actions, [
            .key(space, isPressed: true),
            .key(space, isPressed: false),
        ])
    }

    func testSharedMouseButtonStaysHeldUntilBothPadsLift() throws {
        let clock = ManualUptimeClock()
        let output = RecordingOutput()
        let hid = ScriptedHID(clock: clock, steps: [
            .report(neutralReport(), at: 0),
            .report(report(leftTouched: true, rightTouched: true), at: 10),
            .report(report(leftTouched: false, rightTouched: true), at: 20),
            .report(neutralReport(), at: 30),
        ])
        var configuration = PaddrConfiguration.default
        configuration.left.mode = .dpad
        configuration.left.dpadKeys.up = TapBindingCatalog.leftMouseButton
        configuration.right.mode = .dpad
        configuration.right.dpadKeys.up = TapBindingCatalog.leftMouseButton

        let result = try run(
            configuration: configuration,
            hid: hid,
            clock: clock,
            output: output,
            events: EventRecorder()
        )

        XCTAssertEqual(result.summary, TrackpadRunSummary(reportCount: 4, actionCount: 2))
        XCTAssertEqual(output.actions, [
            .mouseButton(.left, isPressed: true),
            .mouseButton(.left, isPressed: false),
        ])
    }

    func testDeviceRemovalWithSharedZoneBindingReleasesOutputOnce() throws {
        let clock = ManualUptimeClock()
        let output = RecordingOutput()
        let hid = ScriptedHID(clock: clock, steps: [
            .report(neutralReport(), at: 0),
            .report(report(leftTouched: true, rightTouched: true), at: 10),
            .remove,
        ])
        var configuration = PaddrConfiguration.default
        configuration.left.mode = .dpad
        configuration.left.dpadKeys.up = "space"
        configuration.right.mode = .dpad
        configuration.right.dpadKeys.up = "space"

        let result = try run(
            configuration: configuration,
            hid: hid,
            clock: clock,
            output: output,
            events: EventRecorder()
        )

        let space = try KeyCatalog.resolve("space")
        XCTAssertEqual(result.termination, .deviceRemoved)
        XCTAssertEqual(output.actions, [
            .key(space, isPressed: true),
            .key(space, isPressed: false),
        ])
    }

    func testReceiverOpenAndSilenceNeverPublishesControllerPresenceOrOutputArmed() throws {
        let clock = ManualUptimeClock()
        let hid = ScriptedHID(clock: clock, steps: [.wake(at: 2_000_000_000), .stop])
        let events = EventRecorder()

        let result = try run(hid: hid, clock: clock, events: events)

        XCTAssertEqual(result.termination, .stopped)
        XCTAssertEqual(result.summary, .init(reportCount: 0, actionCount: 0))
        XCTAssertEqual(events.lifecycleEvents, [.waitingForController("Fake receiver")])
    }

    func testFirstParsedReportConnectsOnceAndOutputArmsOnlyAfterNeutral() throws {
        let clock = ManualUptimeClock()
        let hid = ScriptedHID(clock: clock, steps: [
            .report(heldLeftReport(), at: 0),
            .report(heldLeftReport(), at: 100_000_000),
            .report(neutralReport(), at: 200_000_000),
            .remove,
        ])
        let events = EventRecorder()
        let output = RecordingOutput()

        let result = try run(hid: hid, clock: clock, output: output, events: events)

        XCTAssertEqual(result.summary.reportCount, 3)
        XCTAssertEqual(events.lifecycleEvents, [
            .waitingForController("Fake receiver"),
            .controllerConnected,
            .outputArmed,
        ])
        XCTAssertEqual(output.actions, [])
    }

    func testUnknownAndInvalidReportsDoNotRefreshDeadlineAndLossOccursAtExactlyOneSecond() throws {
        let clock = ManualUptimeClock()
        let hid = ScriptedHID(clock: clock, steps: [
            .report(neutralReport(), at: 10),
            .report(unknownReport(), at: 500_000_000),
            .report([0x42], at: 999_999_999),
            .wake(at: 1_000_000_010),
            .stop,
        ])
        let events = EventRecorder()

        let result = try run(hid: hid, clock: clock, events: events)

        XCTAssertEqual(result.summary.reportCount, 1)
        XCTAssertEqual(events.lifecycleEvents, [
            .waitingForController("Fake receiver"),
            .controllerConnected,
            .outputArmed,
            .controllerLost(.init(reportCount: 1, actionCount: 0)),
        ])
    }

    func testDeadlineDoesNotFireJustBeforeOneSecondAndParsedReportRefreshesIt() throws {
        let clock = ManualUptimeClock()
        let hid = ScriptedHID(clock: clock, steps: [
            .report(neutralReport(), at: 100),
            .wake(at: 1_000_000_098),
            .report(neutralReport(), at: 1_000_000_099),
            .wake(at: 2_000_000_098),
            .wake(at: 2_000_000_099),
            .stop,
        ])
        let events = EventRecorder()

        let result = try run(hid: hid, clock: clock, events: events)

        XCTAssertEqual(result.summary.reportCount, 2)
        XCTAssertEqual(events.lifecycleEvents.filter { if case .controllerLost = $0 { true } else { false } }.count, 1)
        XCTAssertEqual(events.lifecycleEvents.last, .controllerLost(.init(reportCount: 2, actionCount: 0)))
    }

    func testDelayedDrainRejectsExpiredPressBeforeMapping() throws {
        let clock = ManualUptimeClock()
        let timeline = TimelineRecorder()
        let output = RecordingOutput { action in timeline.append(action.description) }
        let events = EventRecorder { event in timeline.append(String(describing: event)) }
        let hid = ScriptedHID(clock: clock, steps: [
            .report(neutralReport(), at: 0),
            .delayedReport(
                heldLeftReport(),
                receivedAt: 10,
                processedAt: 1_000_000_010
            ),
            .wake(at: 1_000_000_010),
            .stop,
        ])
        var configuration = PaddrConfiguration.default
        configuration.left.mode = .dpad
        configuration.left.dpadKeys.up = "space"

        _ = try run(
            configuration: configuration,
            hid: hid,
            clock: clock,
            output: output,
            events: events
        )

        XCTAssertTrue(output.actions.isEmpty)
        XCTAssertTrue(timeline.entries.contains { $0.contains("controllerLost") })
    }

    func testAcceptedReportAfterReceiveGapCleansUpBeforeStartingFreshEpoch() throws {
        let clock = ManualUptimeClock()
        let timeline = TimelineRecorder()
        let output = RecordingOutput { action in timeline.append(action.description) }
        let events = EventRecorder { event in timeline.append(String(describing: event)) }
        let hid = ScriptedHID(clock: clock, steps: [
            .report(neutralReport(), at: 0),
            .report(heldLeftReport(), at: 10),
            .report(heldLeftReport(), at: 1_000_000_011),
            .wake(at: 1_000_000_011),
            .report(neutralReport(), at: 1_100_000_000),
            .report(heldLeftReport(), at: 1_200_000_000),
            .stop,
        ])
        var configuration = PaddrConfiguration.default
        configuration.left.mode = .dpad
        configuration.left.dpadKeys.up = "space"

        _ = try run(
            configuration: configuration,
            hid: hid,
            clock: clock,
            output: output,
            events: events
        )

        let space = try KeyCatalog.resolve("space")
        XCTAssertEqual(output.actions, [
            .key(space, isPressed: true),
            .key(space, isPressed: false),
            .key(space, isPressed: true),
            .key(space, isPressed: false),
        ])
        XCTAssertEqual(events.lifecycleEvents.filter { if case .controllerLost = $0 { true } else { false } }.count, 1)
        XCTAssertTrue(events.lifecycleEvents.contains(.controllerLost(.init(reportCount: 2, actionCount: 1))))
        XCTAssertEqual(events.lifecycleEvents.filter { $0 == .controllerConnected }.count, 2)
        XCTAssertEqual(events.lifecycleEvents.filter { $0 == .outputArmed }.count, 2)

        let entries = timeline.entries
        let releaseIndex = try XCTUnwrap(entries.firstIndex(of: "key space up"))
        let lostIndex = try XCTUnwrap(entries.firstIndex { $0.contains("controllerLost") })
        let reconnectIndex = try XCTUnwrap(
            entries.indices.dropFirst(lostIndex + 1).first { entries[$0].contains("controllerConnected") }
        )
        let rearmIndex = try XCTUnwrap(
            entries.indices.dropFirst(reconnectIndex + 1).first { entries[$0].contains("outputArmed") }
        )
        let freshPressIndex = try XCTUnwrap(
            entries.indices.dropFirst(rearmIndex + 1).first { entries[$0] == "key space down" }
        )
        XCTAssertLessThan(releaseIndex, lostIndex)
        XCTAssertLessThan(lostIndex, reconnectIndex)
        XCTAssertLessThan(reconnectIndex, rearmIndex)
        XCTAssertLessThan(rearmIndex, freshPressIndex)
    }

    func testLossReleasesDistinctKeyAndMouseBeforePublishingLost() throws {
        let clock = ManualUptimeClock()
        let timeline = TimelineRecorder()
        let output = RecordingOutput { action in timeline.append(action.description) }
        let events = EventRecorder { event in timeline.append(String(describing: event)) }
        let hid = ScriptedHID(clock: clock, steps: [
            .report(neutralReport(), at: 0),
            .report(report(leftTouched: true, rightTouched: true), at: 10),
            .wake(at: 1_000_000_010),
            .stop,
        ])
        var configuration = PaddrConfiguration.default
        configuration.left.mode = .dpad
        configuration.left.dpadKeys.up = "space"
        configuration.right.mode = .dpad
        configuration.right.dpadKeys.up = TapBindingCatalog.leftMouseButton

        _ = try run(
            configuration: configuration,
            hid: hid,
            clock: clock,
            output: output,
            events: events
        )

        let space = try KeyCatalog.resolve("space")
        XCTAssertEqual(output.actions, [
            .key(space, isPressed: true),
            .mouseButton(.left, isPressed: true),
            .key(space, isPressed: false),
            .mouseButton(.left, isPressed: false),
        ])
        let entries = timeline.entries
        let lostIndex = try XCTUnwrap(entries.firstIndex { $0.contains("controllerLost") })
        XCTAssertLessThan(try XCTUnwrap(entries.firstIndex(of: "key space up")), lostIndex)
        XCTAssertLessThan(try XCTUnwrap(entries.firstIndex(of: "mouse left up")), lostIndex)
    }

    func testLossReleasesSharedKeyAndMouseOwnershipExactlyOnceAcrossTimeoutRemovalRace() throws {
        let clock = ManualUptimeClock()
        let output = RecordingOutput()
        let events = EventRecorder()
        let hid = ScriptedHID(clock: clock, steps: [
            .report(neutralReport(), at: 0),
            .report(report(leftTouched: true, rightTouched: true), at: 10),
            .wake(at: 1_000_000_010),
            .remove,
        ])
        var configuration = PaddrConfiguration.default
        configuration.left.mode = .dpad
        configuration.left.dpadKeys.up = "space"
        configuration.right.mode = .dpad
        configuration.right.dpadKeys.up = "space"

        let result = try run(
            configuration: configuration,
            hid: hid,
            clock: clock,
            output: output,
            events: events
        )

        let space = try KeyCatalog.resolve("space")
        XCTAssertEqual(result.termination, .deviceRemoved)
        XCTAssertEqual(output.actions, [
            .key(space, isPressed: true),
            .key(space, isPressed: false),
        ])
        XCTAssertEqual(events.lifecycleEvents.filter { if case .controllerLost = $0 { true } else { false } }.count, 1)

        let mouseClock = ManualUptimeClock()
        let mouseOutput = RecordingOutput()
        let mouseHID = ScriptedHID(clock: mouseClock, steps: [
            .report(neutralReport(), at: 0),
            .report(report(leftTouched: true, rightTouched: true), at: 10),
            .wake(at: 1_000_000_010),
            .remove,
        ])
        configuration.left.dpadKeys.up = TapBindingCatalog.leftMouseButton
        configuration.right.dpadKeys.up = TapBindingCatalog.leftMouseButton

        _ = try run(
            configuration: configuration,
            hid: mouseHID,
            clock: mouseClock,
            output: mouseOutput,
            events: EventRecorder()
        )
        XCTAssertEqual(mouseOutput.actions, [
            .mouseButton(.left, isPressed: true),
            .mouseButton(.left, isPressed: false),
        ])
    }

    func testReleaseFailureIsTerminalAndDoesNotPublishControllerLost() throws {
        let clock = ManualUptimeClock()
        let output = FailingReleaseOutput()
        let events = EventRecorder()
        let hid = ScriptedHID(clock: clock, steps: [
            .report(neutralReport(), at: 0),
            .report(heldLeftReport(), at: 10),
            .wake(at: 1_000_000_010),
            .stop,
        ])
        var configuration = PaddrConfiguration.default
        configuration.left.mode = .dpad
        configuration.left.dpadKeys.up = "space"

        XCTAssertThrowsError(
            try run(
                configuration: configuration,
                hid: hid,
                clock: clock,
                output: output,
                events: events
            )
        ) { error in
            XCTAssertTrue(String(describing: error).contains("release held outputs"))
        }
        XCTAssertFalse(events.lifecycleEvents.contains { if case .controllerLost = $0 { true } else { false } })
        XCTAssertEqual(output.releaseAttempts.count, 5)
    }

    func testCleanupAttemptsEveryReleaseAndSurfacesAggregateFailure() throws {
        let clock = ManualUptimeClock()
        let output = FailingReleaseOutput()
        let hid = ScriptedHID(clock: clock, steps: [
            .report(neutralReport(), at: 0),
            .report(report(leftTouched: true, rightTouched: true), at: 10),
            .remove,
        ])
        var configuration = PaddrConfiguration.default
        configuration.left.mode = .dpad
        configuration.left.dpadKeys.up = "space"
        configuration.right.mode = .dpad
        configuration.right.dpadKeys.up = "return"

        XCTAssertThrowsError(
            try run(
                configuration: configuration,
                hid: hid,
                clock: clock,
                output: output,
                events: EventRecorder()
            )
        ) { error in
            let description = String(describing: error)
            XCTAssertTrue(description.contains("release held outputs"))
            XCTAssertTrue(description.contains("key space up"))
            XCTAssertTrue(description.contains("key return up"))
        }

        let space = try KeyCatalog.resolve("space")
        let returnKey = try KeyCatalog.resolve("return")
        XCTAssertEqual(output.releaseAttempts, [
            .key(space, isPressed: false),
            .key(returnKey, isPressed: false),
            .key(returnKey, isPressed: false),
            .key(space, isPressed: false),
            .key(returnKey, isPressed: false),
            .key(space, isPressed: false),
        ])
    }

    func testFailOnceReleaseRetriesBeforePublishingControllerLost() throws {
        let clock = ManualUptimeClock()
        let output = FailOnceReleaseOutput()
        let events = EventRecorder()
        let hid = ScriptedHID(clock: clock, steps: [
            .report(neutralReport(), at: 0),
            .report(heldLeftReport(), at: 10),
            .wake(at: 1_000_000_010),
            .stop,
        ])
        var configuration = PaddrConfiguration.default
        configuration.left.mode = .dpad
        configuration.left.dpadKeys.up = "space"

        let result = try run(
            configuration: configuration,
            hid: hid,
            clock: clock,
            output: output,
            events: events
        )

        let space = try KeyCatalog.resolve("space")
        XCTAssertEqual(result.termination, .stopped)
        XCTAssertEqual(output.attempts, [
            .key(space, isPressed: true),
            .key(space, isPressed: false),
            .key(space, isPressed: false),
        ])
        XCTAssertEqual(output.committed, [
            .key(space, isPressed: true),
            .key(space, isPressed: false),
        ])
        XCTAssertEqual(
            events.lifecycleEvents.filter { if case .controllerLost = $0 { true } else { false } }.count,
            1
        )
    }

    func testFailOnceGateReleaseRetriesBeforePublishingAcknowledgement() throws {
        let clock = ManualUptimeClock()
        let output = FailOnceReleaseOutput()
        let events = EventRecorder()
        let gate = OutputGate(enabled: true)
        let hid = ScriptedHID(clock: clock, steps: [
            .report(neutralReport(), at: 0),
            .report(heldLeftReport(), at: 10),
            .perform { gate.setEnabled(false) },
            .wake(at: 20),
            .stop,
        ])
        var configuration = PaddrConfiguration.default
        configuration.left.mode = .dpad
        configuration.left.dpadKeys.up = "space"

        _ = try run(
            configuration: configuration,
            outputGate: gate,
            hid: hid,
            clock: clock,
            output: output,
            events: events
        )

        XCTAssertEqual(outputReleasedEvents(in: events.lifecycleEvents), [.outputReleased(revision: 1)])
    }

    func testFailOnceDeviceRemovalReleasePreservesDeviceTermination() throws {
        let clock = ManualUptimeClock()
        let output = FailOnceReleaseOutput()
        let hid = ScriptedHID(clock: clock, steps: [
            .report(neutralReport(), at: 0),
            .report(heldLeftReport(), at: 10),
            .remove,
        ])
        var configuration = PaddrConfiguration.default
        configuration.left.mode = .dpad
        configuration.left.dpadKeys.up = "space"

        let result = try run(
            configuration: configuration,
            hid: hid,
            clock: clock,
            output: output,
            events: EventRecorder()
        )

        XCTAssertEqual(result.termination, .deviceRemoved)
    }

    func testFailOnceStopReleasePreservesStoppedTermination() throws {
        let clock = ManualUptimeClock()
        let output = FailOnceReleaseOutput()
        let hid = ScriptedHID(clock: clock, steps: [
            .report(neutralReport(), at: 0),
            .report(heldLeftReport(), at: 10),
            .stop,
        ])
        var configuration = PaddrConfiguration.default
        configuration.left.mode = .dpad
        configuration.left.dpadKeys.up = "space"

        let result = try run(
            configuration: configuration,
            hid: hid,
            clock: clock,
            output: output,
            events: EventRecorder()
        )

        XCTAssertEqual(result.termination, .stopped)
    }

    func testPersistentGateReleaseDoesNotPublishAcknowledgement() throws {
        let clock = ManualUptimeClock()
        let output = FailingReleaseOutput()
        let events = EventRecorder()
        let gate = OutputGate(enabled: true)
        let hid = ScriptedHID(clock: clock, steps: [
            .report(neutralReport(), at: 0),
            .report(heldLeftReport(), at: 10),
            .perform { gate.setEnabled(false) },
            .wake(at: 20),
            .stop,
        ])
        var configuration = PaddrConfiguration.default
        configuration.left.mode = .dpad
        configuration.left.dpadKeys.up = "space"

        XCTAssertThrowsError(try run(
            configuration: configuration,
            outputGate: gate,
            hid: hid,
            clock: clock,
            output: output,
            events: events
        ))

        XCTAssertEqual(outputReleasedEvents(in: events.lifecycleEvents), [])
    }

    func testPartialNormalBatchPublishesNothingAndReleasesSuccessfulPrefix() throws {
        let clock = ManualUptimeClock()
        let output = FailingCallOutput(failingCalls: [2])
        let events = EventRecorder()
        let publishedActions = StringRecorder()
        let token = TrackpadStopToken()
        let hid = ScriptedHID(clock: clock, steps: [
            .report(neutralReport(), at: 0),
            .report(report(leftTouched: true, rightTouched: true), at: 10),
            .stop,
        ])
        var configuration = PaddrConfiguration.default
        configuration.left.mode = .dpad
        configuration.left.dpadKeys.up = "space"
        configuration.right.mode = .dpad
        configuration.right.dpadKeys.up = "return"

        XCTAssertThrowsError(try TrackpadRuntime.run(
            configuration: configuration,
            observeOnly: false,
            stopToken: token,
            dependencies: TrackpadRuntimeDependencies(
                openHID: { hid },
                makeOutput: { output },
                uptimeNanoseconds: { clock.now }
            ),
            onEvent: events.record,
            onAction: publishedActions.append
        ))

        let space = try KeyCatalog.resolve("space")
        let returnKey = try KeyCatalog.resolve("return")
        XCTAssertEqual(output.attempts, [
            .key(space, isPressed: true),
            .key(returnKey, isPressed: true),
            .key(space, isPressed: false),
        ])
        XCTAssertEqual(output.committed, [
            .key(space, isPressed: true),
            .key(space, isPressed: false),
        ])
        XCTAssertEqual(publishedActions.values, [])
        XCTAssertFalse(token.hasPendingOutputs)
    }

    func testObserveOnlyLossResetsEpochWithoutDispatching() throws {
        let clock = ManualUptimeClock()
        let output = RecordingOutput()
        let events = EventRecorder()
        let hid = ScriptedHID(clock: clock, steps: [
            .report(neutralReport(), at: 0),
            .report(heldLeftReport(), at: 10),
            .wake(at: 1_000_000_010),
            .report(heldLeftReport(), at: 1_100_000_000),
            .report(neutralReport(), at: 1_200_000_000),
            .remove,
        ])
        var configuration = PaddrConfiguration.default
        configuration.left.mode = .dpad
        configuration.left.dpadKeys.up = "space"

        _ = try run(
            configuration: configuration,
            observeOnly: true,
            hid: hid,
            clock: clock,
            output: output,
            events: events
        )

        XCTAssertEqual(output.actions, [])
        XCTAssertEqual(events.lifecycleEvents.filter { $0 == .controllerConnected }.count, 2)
        XCTAssertEqual(events.lifecycleEvents.filter { $0 == .outputArmed }.count, 2)
    }

    func testGateDisabledReportsConnectControllerWithoutAnyOutput() throws {
        let clock = ManualUptimeClock()
        let output = RecordingOutput()
        let events = EventRecorder()
        let gate = OutputGate(enabled: false)
        let hid = ScriptedHID(clock: clock, steps: [
            .report(neutralReport(), at: 0),
            .report(heldLeftReport(), at: 10),
            .report(neutralReport(), at: 20),
        ])
        var configuration = PaddrConfiguration.default
        configuration.left.mode = .dpad
        configuration.left.dpadKeys.up = "space"

        let result = try run(
            configuration: configuration,
            outputGate: gate,
            hid: hid,
            clock: clock,
            output: output,
            events: events
        )

        XCTAssertTrue(events.lifecycleEvents.contains(.controllerConnected))
        XCTAssertFalse(events.lifecycleEvents.contains(.outputArmed))
        XCTAssertEqual(outputReleasedEvents(in: events.lifecycleEvents).count, 1)
        XCTAssertEqual(events.lifecycleEvents.first, .waitingForController("Fake receiver"))
        XCTAssertEqual(events.lifecycleEvents.dropFirst().first, .outputReleased(revision: 0))
        XCTAssertEqual(output.actions, [])
        XCTAssertEqual(result.summary, TrackpadRunSummary(reportCount: 3, actionCount: 0))
    }

    func testGateEnableWhileHeldWaitsForFreshNeutralBeforeArming() throws {
        let clock = ManualUptimeClock()
        let output = RecordingOutput()
        let events = EventRecorder()
        let gate = OutputGate(enabled: false)
        let hid = ScriptedHID(clock: clock, steps: [
            .report(heldLeftReport(), at: 0),
            .perform { gate.setEnabled(true) },
            .report(heldLeftReport(), at: 10),
            .report(heldLeftReport(), at: 20),
            .report(neutralReport(), at: 30),
            .report(heldLeftReport(), at: 40),
            .report(neutralReport(), at: 50),
        ])
        var configuration = PaddrConfiguration.default
        configuration.left.mode = .dpad
        configuration.left.dpadKeys.up = "space"

        _ = try run(
            configuration: configuration,
            outputGate: gate,
            hid: hid,
            clock: clock,
            output: output,
            events: events
        )

        let space = try KeyCatalog.resolve("space")
        XCTAssertEqual(output.actions, [
            .key(space, isPressed: true),
            .key(space, isPressed: false),
        ])
        XCTAssertEqual(events.lifecycleEvents.filter { $0 == .outputArmed }.count, 1)
    }

    func testGateDisableReleasesHeldOutputBeforeEmittingOutputReleased() throws {
        let clock = ManualUptimeClock()
        let timeline = TimelineRecorder()
        let output = RecordingOutput { action in
            timeline.append("action:\(action.description)")
        }
        let events = EventRecorder { event in
            switch event {
            case .outputReleased: timeline.append("event:outputReleased")

            case .controllerConnected: timeline.append("event:controllerConnected")
            case .controllerLost: timeline.append("event:controllerLost")
            default: break
            }
        }
        let gate = OutputGate(enabled: true)
        let hid = ScriptedHID(clock: clock, steps: [
            .report(neutralReport(), at: 0),
            .report(heldLeftReport(), at: 10),
            .perform { gate.setEnabled(false) },
            .wake(at: 20),
            .report(neutralReport(), at: 30),
            .report(heldLeftReport(), at: 40),
        ])
        var configuration = PaddrConfiguration.default
        configuration.left.mode = .dpad
        configuration.left.dpadKeys.up = "space"

        let result = try run(
            configuration: configuration,
            outputGate: gate,
            hid: hid,
            clock: clock,
            output: output,
            events: events
        )

        let space = try KeyCatalog.resolve("space")
        XCTAssertEqual(output.actions, [
            .key(space, isPressed: true),
            .key(space, isPressed: false),
        ])
        XCTAssertEqual(timeline.entries, [
            "event:controllerConnected",
            "action:\(TrackpadOutputAction.key(space, isPressed: true).description)",
            "action:\(TrackpadOutputAction.key(space, isPressed: false).description)",
            "event:outputReleased",
        ])
        XCTAssertFalse(events.lifecycleEvents.contains { event in
            if case .controllerLost = event { return true }
            return false
        })
        XCTAssertEqual(events.lifecycleEvents.filter { $0 == .controllerConnected }.count, 1)
        XCTAssertEqual(result.termination, .stopped)
    }

    func testGateReenableAfterDisableArmsOnlyOnFreshNeutral() throws {
        let clock = ManualUptimeClock()
        let output = RecordingOutput()
        let events = EventRecorder()
        let gate = OutputGate(enabled: true)
        let hid = ScriptedHID(clock: clock, steps: [
            .report(neutralReport(), at: 0),
            .report(heldLeftReport(), at: 10),
            .perform { gate.setEnabled(false) },
            .wake(at: 20),
            .perform { gate.setEnabled(true) },
            .report(heldLeftReport(), at: 30),
            .report(neutralReport(), at: 40),
            .report(heldLeftReport(), at: 50),
            .report(neutralReport(), at: 60),
        ])
        var configuration = PaddrConfiguration.default
        configuration.left.mode = .dpad
        configuration.left.dpadKeys.up = "space"

        _ = try run(
            configuration: configuration,
            outputGate: gate,
            hid: hid,
            clock: clock,
            output: output,
            events: events
        )

        let space = try KeyCatalog.resolve("space")
        XCTAssertEqual(output.actions, [
            .key(space, isPressed: true),
            .key(space, isPressed: false),
            .key(space, isPressed: true),
            .key(space, isPressed: false),
        ])
        XCTAssertEqual(events.lifecycleEvents.filter { $0 == .outputArmed }.count, 2)
        XCTAssertEqual(outputReleasedEvents(in: events.lifecycleEvents).count, 1)
    }

    func testGateDisableWithNothingHeldStillEmitsOutputReleasedAndKeepsLiveness() throws {
        let clock = ManualUptimeClock()
        let output = RecordingOutput()
        let events = EventRecorder()
        let gate = OutputGate(enabled: true)
        let hid = ScriptedHID(clock: clock, steps: [
            .report(neutralReport(), at: 0),
            .perform { gate.setEnabled(false) },
            .wake(at: 10),
            .report(neutralReport(), at: 20),
        ])

        _ = try run(
            configuration: .default,
            outputGate: gate,
            hid: hid,
            clock: clock,
            output: output,
            events: events
        )

        XCTAssertEqual(output.actions, [])
        XCTAssertEqual(outputReleasedEvents(in: events.lifecycleEvents).count, 1)
        XCTAssertEqual(events.lifecycleEvents.filter { $0 == .controllerConnected }.count, 1)
    }

    func testControllerLossWhileGateDisabledPublishesLostWithoutOutput() throws {
        let clock = ManualUptimeClock()
        let output = RecordingOutput()
        let events = EventRecorder()
        let gate = OutputGate(enabled: false)
        let hid = ScriptedHID(clock: clock, steps: [
            .report(neutralReport(), at: 0),
            .wake(at: 1_000_000_000),
            .report(neutralReport(), at: 1_500_000_000),
        ])

        _ = try run(
            configuration: .default,
            outputGate: gate,
            hid: hid,
            clock: clock,
            output: output,
            events: events
        )

        XCTAssertEqual(output.actions, [])
        XCTAssertEqual(
            events.lifecycleEvents.filter { event in
                if case .controllerLost = event { return true }
                return false
            }.count,
            1
        )
        XCTAssertEqual(events.lifecycleEvents.filter { $0 == .controllerConnected }.count, 2)
    }

    func testCoalescedEnableDisableStillAcknowledgesTheNewerDisabledRevision() throws {
        let clock = ManualUptimeClock()
        let output = RecordingOutput()
        let events = EventRecorder()
        let gate = OutputGate(enabled: false)
        let hid = ScriptedHID(clock: clock, steps: [
            .report(neutralReport(), at: 0),
            .perform {
                gate.setEnabled(true)
                gate.setEnabled(false)
            },
            .wake(at: 10),
            .report(neutralReport(), at: 20),
        ])

        _ = try run(
            configuration: .default,
            outputGate: gate,
            hid: hid,
            clock: clock,
            output: output,
            events: events
        )

        XCTAssertEqual(output.actions, [])
        XCTAssertTrue(events.lifecycleEvents.contains(.outputReleased(revision: 0)))
        XCTAssertTrue(events.lifecycleEvents.contains(.outputReleased(revision: 2)))
        XCTAssertEqual(outputReleasedEvents(in: events.lifecycleEvents).count, 2)
    }

    func testObserveOnlyStaysHardNoOutputEvenWithGateEnabled() throws {
        let clock = ManualUptimeClock()
        let output = RecordingOutput()
        let hid = ScriptedHID(clock: clock, steps: [
            .report(neutralReport(), at: 0),
            .report(heldLeftReport(), at: 10),
            .report(neutralReport(), at: 20),
        ])
        var configuration = PaddrConfiguration.default
        configuration.left.mode = .dpad
        configuration.left.dpadKeys.up = "space"

        let result = try run(
            configuration: configuration,
            observeOnly: true,
            outputGate: OutputGate(enabled: true),
            hid: hid,
            clock: clock,
            output: output,
            events: EventRecorder()
        )

        XCTAssertEqual(output.actions, [])
        XCTAssertEqual(result.summary.actionCount, 2)
    }

    func testReappearanceRequiresFreshEvidenceAndNeutralBeforeHeldInputCanPressAgain() throws {
        let clock = ManualUptimeClock()
        let output = RecordingOutput()
        let events = EventRecorder()
        let hid = ScriptedHID(clock: clock, steps: [
            .report(neutralReport(), at: 0),
            .report(heldLeftReport(), at: 10),
            .wake(at: 1_000_000_010),
            .report(heldLeftReport(), at: 1_100_000_000),
            .report(neutralReport(), at: 1_200_000_000),
            .report(heldLeftReport(), at: 1_300_000_000),
            .remove,
        ])
        var configuration = PaddrConfiguration.default
        configuration.left.mode = .dpad
        configuration.left.dpadKeys.up = "space"

        _ = try run(
            configuration: configuration,
            hid: hid,
            clock: clock,
            output: output,
            events: events
        )

        let space = try KeyCatalog.resolve("space")
        XCTAssertEqual(output.actions, [
            .key(space, isPressed: true),
            .key(space, isPressed: false),
            .key(space, isPressed: true),
            .key(space, isPressed: false),
        ])
        XCTAssertEqual(events.lifecycleEvents.filter { $0 == .controllerConnected }.count, 2)
        XCTAssertEqual(events.lifecycleEvents.filter { $0 == .outputArmed }.count, 2)
    }

    func testWirelessConnectStatusMarksControllerLiveWithoutStateReports() throws {
        let clock = ManualUptimeClock()
        let hid = ScriptedHID(clock: clock, steps: [
            .report([0x46, 2], at: 10),
            .stop,
        ])
        let events = EventRecorder()
        let output = RecordingOutput()

        let result = try run(hid: hid, clock: clock, output: output, events: events)

        XCTAssertEqual(result.summary.reportCount, 0)
        XCTAssertEqual(events.lifecycleEvents, [
            .waitingForController("Fake receiver"),
            .controllerConnected,
        ])
        XCTAssertEqual(output.actions, [])
    }

    func testWirelessDisconnectReleasesHeldOutputsBeforeControllerLost() throws {
        let clock = ManualUptimeClock()
        let timeline = TimelineRecorder()
        let output = RecordingOutput { action in timeline.append(action.description) }
        let events = EventRecorder { event in timeline.append(String(describing: event)) }
        let hid = ScriptedHID(clock: clock, steps: [
            .report(neutralReport(), at: 0),
            .report(heldLeftReport(), at: 10),
            .report([0x79, 1], at: 20),
            .report(neutralReport(), at: 30),
            .stop,
        ])
        var configuration = PaddrConfiguration.default
        configuration.left.mode = .dpad
        configuration.left.dpadKeys.up = "space"

        _ = try run(
            configuration: configuration,
            hid: hid,
            clock: clock,
            output: output,
            events: events
        )

        let space = try KeyCatalog.resolve("space")
        XCTAssertEqual(output.actions, [
            .key(space, isPressed: true),
            .key(space, isPressed: false),
        ])
        XCTAssertEqual(events.lifecycleEvents.filter { if case .controllerLost = $0 { true } else { false } }.count, 1)
        XCTAssertTrue(events.lifecycleEvents.contains(.controllerLost(.init(reportCount: 2, actionCount: 1))))
        XCTAssertEqual(events.lifecycleEvents.filter { $0 == .controllerConnected }.count, 2)

        let entries = timeline.entries
        let releaseIndex = try XCTUnwrap(entries.firstIndex(of: "key space up"))
        let lostIndex = try XCTUnwrap(entries.firstIndex { $0.contains("controllerLost") })
        XCTAssertLessThan(releaseIndex, lostIndex)
    }

    func testWirelessConnectStatusRefreshesLivenessDeadline() throws {
        let clock = ManualUptimeClock()
        let hid = ScriptedHID(clock: clock, steps: [
            .report(neutralReport(), at: 0),
            .report([0x46, 2], at: 900_000_000),
            .wake(at: 1_899_999_999),
            .wake(at: 1_900_000_000),
            .stop,
        ])
        let events = EventRecorder()

        let result = try run(hid: hid, clock: clock, events: events)

        XCTAssertEqual(result.summary.reportCount, 1)
        XCTAssertEqual(events.lifecycleEvents.filter { $0 == .controllerConnected }.count, 1)
        XCTAssertEqual(events.lifecycleEvents.filter { if case .controllerLost = $0 { true } else { false } }.count, 1)
        XCTAssertEqual(events.lifecycleEvents.last, .controllerLost(.init(reportCount: 1, actionCount: 0)))
    }

    func testWirelessDisconnectWhileNotLiveEmitsNothing() throws {
        let clock = ManualUptimeClock()
        let hid = ScriptedHID(clock: clock, steps: [
            .report([0x46, 1], at: 10),
            .stop,
        ])
        let events = EventRecorder()

        _ = try run(hid: hid, clock: clock, events: events)

        XCTAssertEqual(events.lifecycleEvents, [.waitingForController("Fake receiver")])
    }

    func testWirelessConnectDrainedAfterDeadlineReleasesHeldOutputsFirst() throws {
        let clock = ManualUptimeClock()
        let timeline = TimelineRecorder()
        let output = RecordingOutput { action in timeline.append(action.description) }
        let events = EventRecorder { event in timeline.append(String(describing: event)) }
        let hid = ScriptedHID(clock: clock, steps: [
            .report(neutralReport(), at: 0),
            .report(heldLeftReport(), at: 10),
            .report([0x46, 2], at: 1_000_000_011),
            .stop,
        ])
        var configuration = PaddrConfiguration.default
        configuration.left.mode = .dpad
        configuration.left.dpadKeys.up = "space"

        _ = try run(
            configuration: configuration,
            hid: hid,
            clock: clock,
            output: output,
            events: events
        )

        let space = try KeyCatalog.resolve("space")
        XCTAssertEqual(output.actions, [
            .key(space, isPressed: true),
            .key(space, isPressed: false),
        ])
        XCTAssertEqual(events.lifecycleEvents.filter { if case .controllerLost = $0 { true } else { false } }.count, 1)
        XCTAssertEqual(events.lifecycleEvents.filter { $0 == .controllerConnected }.count, 2)

        let entries = timeline.entries
        let releaseIndex = try XCTUnwrap(entries.firstIndex(of: "key space up"))
        let lostIndex = try XCTUnwrap(entries.firstIndex { $0.contains("controllerLost") })
        XCTAssertLessThan(releaseIndex, lostIndex)
    }

    func testBatteryReportsRequireAnAlreadyActiveSlotAndDoNotAffectOutputState() throws {
        let clock = ManualUptimeClock()
        let output = RecordingOutput()
        let events = EventRecorder()
        let hid = ScriptedHID(clock: clock, steps: [
            .report(batteryReport(chargeState: 1, percentage: 40), at: 0),
            .slotReport(1, [0x46, 2], at: 10),
            .slotReport(0, batteryReport(chargeState: 2, percentage: 60), at: 20),
            .slotReport(1, batteryReport(chargeState: 2, percentage: 82), at: 30),
            .stop,
        ])

        let result = try run(hid: hid, clock: clock, output: output, events: events)

        XCTAssertEqual(result.summary, .init(reportCount: 0, actionCount: 0))
        XCTAssertEqual(events.lifecycleEvents, [
            .waitingForController("Fake receiver"),
            .controllerConnected,
            .batteryUpdated(.init(chargeState: .charging, percentage: 82)),
        ])
        XCTAssertFalse(events.lifecycleEvents.contains(.outputArmed))
        XCTAssertEqual(output.actions, [])
    }

    func testBatteryDoesNotRefreshLivenessAndCannotPublishOrReacquireAtDeadline() throws {
        let clock = ManualUptimeClock()
        let output = RecordingOutput()
        let events = EventRecorder()
        let hid = ScriptedHID(clock: clock, steps: [
            .report([0x46, 2], at: 0),
            .report(batteryReport(chargeState: 1, percentage: 25), at: 999_999_999),
            .report(batteryReport(chargeState: 2, percentage: 50), at: 1_000_000_000),
            .slotReport(1, batteryReport(chargeState: 2, percentage: 60), at: 1_000_000_001),
            .slotReport(1, [0x46, 2], at: 1_100_000_000),
            .slotReport(1, batteryReport(chargeState: 0xFE, percentage: 75), at: 1_100_000_001),
            .stop,
        ])

        let result = try run(hid: hid, clock: clock, output: output, events: events)

        XCTAssertEqual(result.summary, .init(reportCount: 0, actionCount: 0))
        XCTAssertEqual(events.lifecycleEvents, [
            .waitingForController("Fake receiver"),
            .controllerConnected,
            .batteryUpdated(.init(chargeState: .discharging, percentage: 25)),
            .controllerLost(.init(reportCount: 0, actionCount: 0)),
            .controllerConnected,
            .batteryUpdated(.init(chargeState: .unknown(0xFE), percentage: 75)),
        ])
        XCTAssertFalse(events.lifecycleEvents.contains(.outputArmed))
        XCTAssertEqual(output.actions, [])
    }

    func testOtherSlotReportsAndDisconnectsAreIgnoredWhileSlotActive() throws {
        let clock = ManualUptimeClock()
        let hid = ScriptedHID(clock: clock, steps: [
            .report(neutralReport(), at: 0),
            .report(heldLeftReport(), at: 10),
            .slotReport(1, neutralReport(), at: 20),
            .slotReport(1, [0x46, 2], at: 25),
            .slotReport(1, [0x79, 1], at: 30),
            .slotReport(0, [0x79, 1], at: 40),
            .stop,
        ])
        let events = EventRecorder()
        let output = RecordingOutput()
        var configuration = PaddrConfiguration.default
        configuration.left.mode = .dpad
        configuration.left.dpadKeys.up = "space"

        let result = try run(
            configuration: configuration,
            hid: hid,
            clock: clock,
            output: output,
            events: events
        )

        XCTAssertEqual(result.summary.reportCount, 2)
        let space = try KeyCatalog.resolve("space")
        XCTAssertEqual(output.actions, [
            .key(space, isPressed: true),
            .key(space, isPressed: false),
        ])
        XCTAssertEqual(events.lifecycleEvents.filter { $0 == .controllerConnected }.count, 1)
        XCTAssertEqual(events.lifecycleEvents.filter { if case .controllerLost = $0 { true } else { false } }.count, 1)
        XCTAssertEqual(events.lifecycleEvents.last, .controllerLost(.init(reportCount: 2, actionCount: 1)))
    }

    func testControllerAdoptsNewSlotAfterLoss() throws {
        let clock = ManualUptimeClock()
        let hid = ScriptedHID(clock: clock, steps: [
            .slotReport(1, neutralReport(), at: 10),
            .wake(at: 1_100_000_000),
            .slotReport(2, neutralReport(), at: 1_200_000_000),
            .stop,
        ])
        let events = EventRecorder()

        let result = try run(hid: hid, clock: clock, events: events)

        XCTAssertEqual(result.summary.reportCount, 2)
        XCTAssertEqual(events.lifecycleEvents.filter { $0 == .controllerConnected }.count, 2)
        XCTAssertEqual(events.lifecycleEvents.filter { if case .controllerLost = $0 { true } else { false } }.count, 1)
    }

    func testUnpadded46ByteStateReportDrivesControllerConnection() throws {
        let clock = ManualUptimeClock()
        let hid = ScriptedHID(clock: clock, steps: [
            .report(Array(neutralReport().prefix(46)), at: 10),
            .stop,
        ])
        let events = EventRecorder()

        let result = try run(hid: hid, clock: clock, events: events)

        XCTAssertEqual(result.summary.reportCount, 1)
        XCTAssertEqual(events.lifecycleEvents, [
            .waitingForController("Fake receiver"),
            .controllerConnected,
            .outputArmed,
        ])
    }

    func testDurationStopsAtExactMonotonicBoundaryAndReleasesHeldOutput() throws {
        let clock = ManualUptimeClock()
        let output = RecordingOutput()
        let hid = ScriptedHID(clock: clock, steps: [
            .report(neutralReport(), at: 0),
            .report(heldLeftReport(), at: 10),
            .perform { clock.set(20) },
            .report(neutralReport(), at: 20),
        ])
        var configuration = PaddrConfiguration.default
        configuration.left.mode = .dpad
        configuration.left.dpadKeys.up = "space"

        let result = try run(
            configuration: configuration,
            duration: .nanoseconds(20),
            hid: hid,
            clock: clock,
            output: output,
            events: EventRecorder()
        )

        let space = try KeyCatalog.resolve("space")
        XCTAssertEqual(result.termination, .stopped)
        XCTAssertEqual(result.summary.reportCount, 2)
        XCTAssertEqual(output.actions, [
            .key(space, isPressed: true),
            .key(space, isPressed: false),
        ])
    }

    func testDurationAllowsWorkImmediatelyBeforeMonotonicBoundary() throws {
        let clock = ManualUptimeClock()
        let hid = ScriptedHID(clock: clock, steps: [
            .report(neutralReport(), at: 0),
            .perform { clock.set(20) },
            .report(neutralReport(), at: 20),
            .stop,
        ])

        let result = try run(
            duration: .nanoseconds(21),
            hid: hid,
            clock: clock,
            events: EventRecorder()
        )

        XCTAssertEqual(result.termination, .stopped)
        XCTAssertEqual(result.summary.reportCount, 2)
    }

    func testDurationStopsAfterMonotonicBoundary() throws {
        let clock = ManualUptimeClock()
        let hid = ScriptedHID(clock: clock, steps: [
            .report(neutralReport(), at: 0),
            .perform { clock.set(21) },
            .report(neutralReport(), at: 21),
        ])

        let result = try run(
            duration: .nanoseconds(20),
            hid: hid,
            clock: clock,
            events: EventRecorder()
        )

        XCTAssertEqual(result.termination, .stopped)
        XCTAssertEqual(result.summary.reportCount, 1)
    }

    func testDurationValidationRejectsZeroAndNanosecondOverflow() throws {
        XCTAssertThrowsError(try TrackpadRuntime.validatedDurationNanoseconds(.zero))
        XCTAssertThrowsError(
            try TrackpadRuntime.validatedDurationNanoseconds(.seconds(Int64.max))
        )
        XCTAssertEqual(
            try TrackpadRuntime.validatedDurationNanoseconds(.nanoseconds(1)),
            1
        )
    }

    func testPublicStopTokenCanBeReusedAfterADrainedRun() throws {
        let stopToken = TrackpadStopToken()

        for timestamp in [UInt64(10), UInt64(20)] {
            let clock = ManualUptimeClock()
            let hid = ScriptedHID(clock: clock, steps: [
                .report(neutralReport(), at: timestamp),
                .stop,
            ])
            let result = try TrackpadRuntime.run(
                configuration: .default,
                observeOnly: false,
                stopToken: stopToken,
                dependencies: TrackpadRuntimeDependencies(
                    openHID: { hid },
                    makeOutput: { RecordingOutput() },
                    uptimeNanoseconds: { clock.now }
                )
            )

            XCTAssertEqual(result.summary.reportCount, 1)
        }
    }

    func testPublicStopTokenClearsAPriorStopRequestWhenAReuseBegins() throws {
        let stopToken = TrackpadStopToken()
        let firstClock = ManualUptimeClock()
        let firstHID = ScriptedHID(clock: firstClock, steps: [
            .perform { stopToken.requestStop() },
            .report(neutralReport(), at: 10),
        ])
        let firstResult = try TrackpadRuntime.run(
            configuration: .default,
            observeOnly: false,
            stopToken: stopToken,
            dependencies: TrackpadRuntimeDependencies(
                openHID: { firstHID },
                makeOutput: { RecordingOutput() },
                uptimeNanoseconds: { firstClock.now }
            )
        )
        XCTAssertEqual(firstResult.summary.reportCount, 0)

        let secondClock = ManualUptimeClock()
        let secondHID = ScriptedHID(clock: secondClock, steps: [
            .report(neutralReport(), at: 20),
            .stop,
        ])
        let secondResult = try TrackpadRuntime.run(
            configuration: .default,
            observeOnly: false,
            stopToken: stopToken,
            dependencies: TrackpadRuntimeDependencies(
                openHID: { secondHID },
                makeOutput: { RecordingOutput() },
                uptimeNanoseconds: { secondClock.now }
            )
        )

        XCTAssertEqual(secondResult.summary.reportCount, 1)
    }

    func testPublicStopTokenPreservesAStopQueuedBeforeItsFirstRun() throws {
        let stopToken = TrackpadStopToken()
        stopToken.requestStop()
        let clock = ManualUptimeClock()
        let hid = ScriptedHID(clock: clock, steps: [
            .report(neutralReport(), at: 10),
        ])

        let result = try TrackpadRuntime.run(
            configuration: .default,
            observeOnly: false,
            stopToken: stopToken,
            dependencies: TrackpadRuntimeDependencies(
                openHID: { hid },
                makeOutput: { RecordingOutput() },
                uptimeNanoseconds: { clock.now }
            )
        )

        XCTAssertEqual(result.summary.reportCount, 0)
    }

    func testPublicStopTokenPreservesAStopQueuedBetweenRuns() throws {
        let stopToken = TrackpadStopToken()
        let firstClock = ManualUptimeClock()
        let firstHID = ScriptedHID(clock: firstClock, steps: [.stop])
        _ = try TrackpadRuntime.run(
            configuration: .default,
            observeOnly: false,
            stopToken: stopToken,
            dependencies: TrackpadRuntimeDependencies(
                openHID: { firstHID },
                makeOutput: { RecordingOutput() },
                uptimeNanoseconds: { firstClock.now }
            )
        )

        stopToken.requestStop()
        let secondClock = ManualUptimeClock()
        let secondHID = ScriptedHID(clock: secondClock, steps: [
            .report(neutralReport(), at: 20),
        ])
        let secondResult = try TrackpadRuntime.run(
            configuration: .default,
            observeOnly: false,
            stopToken: stopToken,
            dependencies: TrackpadRuntimeDependencies(
                openHID: { secondHID },
                makeOutput: { RecordingOutput() },
                uptimeNanoseconds: { secondClock.now }
            )
        )

        XCTAssertEqual(secondResult.summary.reportCount, 0)
    }

    func testPublicStopTokenReuseRejectsAnUnresolvedPriorLedgerWithoutOpeningHID() throws {
        let stopToken = TrackpadStopToken()
        let firstClock = ManualUptimeClock()
        let firstHID = ScriptedHID(clock: firstClock, steps: [
            .report(neutralReport(), at: 0),
            .report(heldLeftReport(), at: 10),
            .stop,
        ])
        var configuration = PaddrConfiguration.default
        configuration.left.mode = .dpad
        configuration.left.dpadKeys.up = "space"

        XCTAssertThrowsError(try TrackpadRuntime.run(
            configuration: configuration,
            observeOnly: false,
            stopToken: stopToken,
            dependencies: TrackpadRuntimeDependencies(
                openHID: { firstHID },
                makeOutput: { FailingReleaseOutput() },
                uptimeNanoseconds: { firstClock.now }
            )
        ))

        let secondClock = ManualUptimeClock()
        let secondHID = ScriptedHID(clock: secondClock, steps: [.stop])
        let openCount = Mutex(0)
        XCTAssertThrowsError(try TrackpadRuntime.run(
            configuration: .default,
            observeOnly: false,
            stopToken: stopToken,
            dependencies: TrackpadRuntimeDependencies(
                openHID: {
                    openCount.withLock { $0 += 1 }
                    return secondHID
                },
                makeOutput: { RecordingOutput() },
                uptimeNanoseconds: { secondClock.now }
            )
        )) { error in
            XCTAssertTrue(String(describing: error).contains("before reusing the stop token"))
        }
        XCTAssertEqual(openCount.withLock { $0 }, 0)
    }

    func testRearPendingReleaseBlocksReplacementWithoutOpeningHID() throws {
        let stopToken = TrackpadStopToken()
        let firstClock = ManualUptimeClock()
        let firstHID = ScriptedHID(clock: firstClock, steps: [
            .report(neutralReport(), at: 0),
            .report(rearReport(0x20000), at: 10),
            .stop,
        ])
        var configuration = PaddrConfiguration.default
        configuration.rearButtons.l4 = "f1"

        XCTAssertThrowsError(try TrackpadRuntime.run(
            configuration: configuration,
            observeOnly: false,
            stopToken: stopToken,
            dependencies: TrackpadRuntimeDependencies(
                openHID: { firstHID },
                makeOutput: { FailingReleaseOutput() },
                uptimeNanoseconds: { firstClock.now }
            )
        ))

        let secondClock = ManualUptimeClock()
        let secondHID = ScriptedHID(clock: secondClock, steps: [.stop])
        let openCount = Mutex(0)
        XCTAssertThrowsError(try TrackpadRuntime.run(
            configuration: .default,
            observeOnly: false,
            stopToken: stopToken,
            dependencies: TrackpadRuntimeDependencies(
                openHID: {
                    openCount.withLock { $0 += 1 }
                    return secondHID
                },
                makeOutput: { RecordingOutput() },
                uptimeNanoseconds: { secondClock.now }
            )
        )) { error in
            XCTAssertTrue(String(describing: error).contains("before reusing the stop token"))
        }
        XCTAssertEqual(openCount.withLock { $0 }, 0)
    }

    func testRearDuplicateOwnershipWithPadAndObserveOnly() throws {
        for observeOnly in [false, true] {
            for binding in ["space", "mouse-left"] {
                let clock = ManualUptimeClock()
                let output = RecordingOutput()
                var config = PaddrConfiguration.default
                config.left.mode = .dpad
                config.left.dpadKeys.up = binding
                config.rearButtons = .init(l4: binding, l5: binding == "space" ? "code:49" : binding)
                let hid = ScriptedHID(clock: clock, steps: [
                    .report(neutralReport(), at: 0),
                    .report(rearReport(0x20000), at: 10),
                    .report(rearReport(0x60000, padHeld: true), at: 20),
                    .report(rearReport(0x60000, padHeld: true), at: 30),
                    .report(rearReport(0x40000, padHeld: true), at: 40),
                    .report(rearReport(0x40000), at: 50),
                    .report(neutralReport(), at: 60),
                ])
                let result = try run(configuration: config, observeOnly: observeOnly, hid: hid,
                                     clock: clock, output: output, events: EventRecorder())
                XCTAssertEqual(result.summary.actionCount, 2)
                if observeOnly {
                    XCTAssertTrue(output.actions.isEmpty)
                } else if binding == "space" {
                    XCTAssertEqual(output.actions.count, 2)
                    XCTAssertEqual(output.actions.first, .key(try KeyCatalog.resolve("space"), isPressed: true))
                    XCTAssertEqual(output.actions.last, .key(try KeyCatalog.resolve("code:49"), isPressed: false))
                } else {
                    XCTAssertEqual(output.actions, [.mouseButton(.left, isPressed: true), .mouseButton(.left, isPressed: false)])
                }
            }
        }
    }

    func testAssignedRearNeutralGateAndUnassignedGrip() throws {
        let clock = ManualUptimeClock()
        let output = RecordingOutput()
        let events = EventRecorder()
        let gate = OutputGate()
        var config = PaddrConfiguration.default
        config.rearButtons.l4 = "f1"
        let hid = ScriptedHID(clock: clock, steps: [
            .report(rearReport(0x20000), at: 0), // assigned initial hold blocks
            .report(rearReport(0x100), at: 10), // unassigned R5 does not block
            .report(rearReport(0x20100), at: 20),
            .perform { gate.setEnabled(false) }, .wake(at: 30),
            .perform { gate.setEnabled(true) },
            .report(rearReport(0x20100), at: 40), // held across gate cannot resume
            .report(rearReport(0x100), at: 50),
            .report(rearReport(0x20100), at: 60), .stop,
        ])
        _ = try run(configuration: config, outputGate: gate, hid: hid, clock: clock, output: output, events: events)
        let f1 = try KeyCatalog.resolve("f1")
        XCTAssertEqual(output.actions, [.key(f1, isPressed: true), .key(f1, isPressed: false),
                                        .key(f1, isPressed: true), .key(f1, isPressed: false)])
        XCTAssertEqual(events.lifecycleEvents.filter { $0 == .outputArmed }.count, 2)
    }

    func testRearHoldsReleaseOnEveryLossBoundaryAndRetryFailedRelease() throws {
        let endings: [[ScriptedHID.Step]] = [
            [.stop], [.remove], [.report([0x46, 1], at: 20)],
            [.wake(at: 1_000_000_010)],
            [.delayedReport(neutralReport(), receivedAt: 20, processedAt: 1_000_000_020)],
        ]
        for ending in endings {
            let clock = ManualUptimeClock()
            let output = FailOnceReleaseOutput()
            var config = PaddrConfiguration.default
            config.rearButtons = .init(l4: "f1", l5: "f2", r4: "mouse-left", r5: "mouse-right")
            let hid = ScriptedHID(clock: clock, steps: [
                .report(neutralReport(), at: 0), .report(rearReport(0x60180), at: 10),
            ] + ending)
            _ = try run(configuration: config, hid: hid, clock: clock, output: output, events: EventRecorder())
            XCTAssertEqual(output.committed.filter { !$0.isReleaseForTesting }.count, 4)
            XCTAssertEqual(output.committed.filter(\.isReleaseForTesting).count, 4)
            XCTAssertEqual(output.attempts.filter(\.isReleaseForTesting).count, 5)
        }
    }

    func testRearPartialPostFailureReleasesOnlyCommittedPress() throws {
        let clock = ManualUptimeClock()
        let output = FailingCallOutput(failingCalls: [2])
        var config = PaddrConfiguration.default
        config.rearButtons = .init(l4: "f1", l5: "f2")
        let hid = ScriptedHID(clock: clock, steps: [.report(neutralReport(), at: 0), .report(rearReport(0x60000), at: 10)])
        XCTAssertThrowsError(try run(configuration: config, hid: hid, clock: clock, output: output, events: EventRecorder()))
        let f1 = try KeyCatalog.resolve("f1")
        XCTAssertEqual(output.committed, [.key(f1, isPressed: true), .key(f1, isPressed: false)])
    }

    func testExpiredNeutralAndPressCannotRearmAndFreshNeutralRecovers() throws {
        let clock = ManualUptimeClock()
        let output = RecordingOutput()
        let events = EventRecorder()
        var config = PaddrConfiguration.default
        config.rearButtons.l4 = "f1"
        let hid = ScriptedHID(clock: clock, steps: [
            .report(neutralReport(), at: 0), .report(rearReport(0x20000), at: 10),
            .delayedReport(neutralReport(), receivedAt: 20, processedAt: 1_000_000_020),
            .delayedReport(rearReport(0x20000), receivedAt: 30, processedAt: 1_000_000_030),
            .report(rearReport(0x20000), at: 1_000_000_040),
            .report(neutralReport(), at: 1_000_000_050),
            .report(rearReport(0x20000), at: 1_000_000_060), .stop,
        ])
        let result = try run(configuration: config, hid: hid, clock: clock, output: output, events: events)
        XCTAssertEqual(result.summary.reportCount, 5)
        XCTAssertEqual(result.summary.actionCount, 2)
        let f1 = try KeyCatalog.resolve("f1")
        XCTAssertEqual(output.actions, [.key(f1, isPressed: true), .key(f1, isPressed: false),
                                        .key(f1, isPressed: true), .key(f1, isPressed: false)])
        XCTAssertEqual(events.lifecycleEvents.filter { $0 == .outputArmed }.count, 2)
    }

    func testRuntimeChecksStopAndDurationInsideTransportBatch() throws {
        for stopByToken in [false, true] {
            let clock = ManualUptimeClock()
            let token = TrackpadStopToken()
            let output = RecordingOutput { action in
                if !action.isReleaseForTesting {
                    if stopByToken { token.requestStop() } else { clock.set(100) }
                }
            }
            var config = PaddrConfiguration.default
            config.rearButtons = .init(l4: "f1", l5: "f2")
            let hid = UncheckedBatchHID(reports: [neutralReport(), rearReport(0x20000), rearReport(0x60000)])
            _ = try TrackpadRuntime.run(configuration: config, observeOnly: false, stopToken: token,
                                        duration: stopByToken ? nil : .nanoseconds(100), dependencies: .init(
                                            openHID: { hid }, makeOutput: { output }, uptimeNanoseconds: { clock.now }))
            let f1 = try KeyCatalog.resolve("f1")
            XCTAssertEqual(output.actions, [.key(f1, isPressed: true), .key(f1, isPressed: false)])
        }
    }

    func testRearConfigurationReplacementReleasesOldBindingAndRequiresNeutral() throws {
        let clock = ManualUptimeClock()
        let token = TrackpadStopToken()
        let output = RecordingOutput()
        for binding in ["f1", "f2"] {
            var config = PaddrConfiguration.default
            config.rearButtons.l4 = binding
            let hid = ScriptedHID(clock: clock, steps: [
                .report(rearReport(0x20000), at: 0), .report(neutralReport(), at: 10),
                .report(rearReport(0x20000), at: 20), .stop,
            ])
            _ = try TrackpadRuntime.run(configuration: config, observeOnly: false, stopToken: token,
                                        dependencies: .init(openHID: { hid }, makeOutput: { output }, uptimeNanoseconds: { clock.now }))
        }
        XCTAssertEqual(output.actions, [
            .key(try KeyCatalog.resolve("f1"), isPressed: true), .key(try KeyCatalog.resolve("f1"), isPressed: false),
            .key(try KeyCatalog.resolve("f2"), isPressed: true), .key(try KeyCatalog.resolve("f2"), isPressed: false),
        ])
    }

    func testScrollResidualIsClearedAcrossGateAndControllerEpochs() throws {
        for gateReset in [false, true] {
            let clock = ManualUptimeClock()
            let gate = OutputGate()
            let output = RecordingOutput()
            var config = PaddrConfiguration.default
            config.left.scrollSensitivity = 0.5
            let reset: [ScriptedHID.Step] = gateReset
                ? [.perform { gate.setEnabled(false) }, .wake(at: 30), .perform { gate.setEnabled(true) }]
                : [.report([0x46, 1], at: 30)]
            let hid = ScriptedHID(clock: clock, steps: [
                .report(neutralReport(), at: 0),
                .report(report(leftTouched: true, rightTouched: false, leftX: 0), at: 10),
                .report(report(leftTouched: true, rightTouched: false, leftX: 360), at: 20),
            ] + reset + [
                .report(neutralReport(), at: 40),
                .report(report(leftTouched: true, rightTouched: false, leftX: 0), at: 50),
                .report(report(leftTouched: true, rightTouched: false, leftX: 120), at: 60), .stop,
            ])
            _ = try run(configuration: config, outputGate: gate, hid: hid, clock: clock,
                        output: output, events: EventRecorder())
            XCTAssertTrue(output.actions.isEmpty)
        }
    }

    func testObserveOnlyRearDiagnosticsAndFreshnessBoundary() throws {
        let clock = ManualUptimeClock()
        let output = RecordingOutput()
        let diagnostics = StringRecorder()
        var config = PaddrConfiguration.default
        config.rearButtons.r4 = "f3"
        let hid = ScriptedHID(clock: clock, steps: [
            .delayedReport(neutralReport(), receivedAt: 0, processedAt: 999_999_999),
            .delayedReport(rearReport(0x80), receivedAt: 1, processedAt: 1_000_000_000),
            .delayedReport(neutralReport(), receivedAt: 2, processedAt: 1_000_000_001),
        ])
        let result = try TrackpadRuntime.run(configuration: config, observeOnly: true, stopToken: TrackpadStopToken(),
                                             dependencies: .init(openHID: { hid }, makeOutput: { output }, uptimeNanoseconds: { clock.now }),
                                             onAction: diagnostics.append)
        XCTAssertEqual(result.summary.actionCount, 2)
        XCTAssertEqual(diagnostics.values, ["key f3 down", "key f3 up"])
        XCTAssertTrue(output.actions.isEmpty)
    }

    func testGripBindingsRequireNeutralAndShareCustodyWithPadAndRear() throws {
        let clock = ManualUptimeClock()
        let output = RecordingOutput()
        let events = EventRecorder()
        var config = PaddrConfiguration.default
        config.left.mode = .dpad
        config.left.dpadKeys.up = "space"
        config.rearButtons.l4 = "space"
        config.gripTouch = .init(left: "space", right: "code:49")
        let hid = ScriptedHID(clock: clock, steps: [
            .report(sensorRuntimeReport(grips: 0x3000_0000), at: 0),
            .report(sensorRuntimeReport(), at: 4_000_000),
            .report(sensorRuntimeReport(grips: 0x3000_0000), at: 8_000_000),
            .report(sensorRuntimeReport(grips: 0x3002_0000, padHeld: true), at: 12_000_000),
            .report(sensorRuntimeReport(grips: 0x0002_0000, padHeld: true), at: 16_000_000),
            .report(sensorRuntimeReport(grips: 0x0002_0000), at: 20_000_000),
            .report(sensorRuntimeReport(), at: 24_000_000),
        ])
        _ = try run(configuration: config, hid: hid, clock: clock, output: output, events: events)
        let key = try KeyCatalog.resolve("space")
        XCTAssertEqual(events.lifecycleEvents.filter { $0 == .outputArmed }.count, 1)
        XCTAssertEqual(output.actions, [.key(key, isPressed: true), .key(key, isPressed: false)])
    }

    func testStaleGripReleasesWhileBatteryAndLinkStayLiveAndMustReleaseToRearm() throws {
        for binding in ["space", "mouse-left"] {
            let clock = ManualUptimeClock()
            let output = RecordingOutput()
            let events = EventRecorder()
            var config = PaddrConfiguration.default
            config.gripTouch.left = binding
            let hid = ScriptedHID(clock: clock, steps: [
                .report(sensorRuntimeReport(), at: 0),
                .report(sensorRuntimeReport(grips: 0x2000_0000), at: 4_000_000),
                .report(batteryReport(chargeState: 1, percentage: 95), at: 104_000_000),
                .report([0x46, 2], at: 108_000_000),
                .report(sensorRuntimeReport(grips: 0x2000_0000), at: 112_000_000),
                .report(sensorRuntimeReport(), at: 116_000_000),
                .report(sensorRuntimeReport(grips: 0x2000_0000), at: 120_000_000),
                .remove,
            ])
            _ = try run(configuration: config, hid: hid, clock: clock, output: output, events: events)
            let press: TrackpadOutputAction = binding == "space"
                ? .key(try KeyCatalog.resolve("space"), isPressed: true) : .mouseButton(.left, isPressed: true)
            let release: TrackpadOutputAction = binding == "space"
                ? .key(try KeyCatalog.resolve("space"), isPressed: false) : .mouseButton(.left, isPressed: false)
            XCTAssertEqual(output.actions, [press, release, press, release])
            XCTAssertFalse(events.lifecycleEvents.contains { if case .controllerLost = $0 { true } else { false } })
            XCTAssertTrue(events.events.contains(.sensorsUpdated(.init(grips: nil, motionAvailable: false, gyroStatus: .off))))
        }
    }

    func testGyroRuntimeCalibrationThenRelativeMovementAndGateReset() throws {
        let clock = ManualUptimeClock()
        let output = RecordingOutput()
        let events = EventRecorder()
        let gate = OutputGate(enabled: true)
        var config = PaddrConfiguration.default
        config.gyro = .init(enabled: true, sensitivity: 12, horizontalScale: 2, holdingAngleDegrees: 0,
                            horizontalUsesTilt: false, smoothing: 0)
        var steps: [ScriptedHID.Step] = [
            .report(sensorRuntimeReport(), at: 0),
            .perform { XCTAssertTrue(gate.requestGyroCalibration()) }, .wake(at: 0),
        ]
        steps += (1 ... 130).map { index in
            .report(sensorRuntimeReport(tick: UInt32(index * 4000)), at: UInt64(index) * 4_000_000)
        }
        steps += [
            .report(sensorRuntimeReport(tick: 524_000, grips: 0x1000_0000), at: 524_000_000),
            .report(sensorRuntimeReport(tick: 528_000, grips: 0x1000_0000, gyroY: 164), at: 528_000_000),
            .perform { gate.setEnabled(false) }, .wake(at: 532_000_000),
            .perform { gate.setEnabled(true) },
            .report(sensorRuntimeReport(tick: 536_000, grips: 0x1000_0000, gyroY: 164), at: 536_000_000),
            .report(sensorRuntimeReport(tick: 540_000, grips: 0x1000_0000, gyroY: 164), at: 540_000_000),
            .remove,
        ]
        let hid = ScriptedHID(clock: clock, steps: steps)
        _ = try run(configuration: config, outputGate: gate, hid: hid, clock: clock, output: output, events: events)
        XCTAssertEqual(output.actions.count, 1)
        guard case let .mouseMove(dx, dy) = try XCTUnwrap(output.actions.first) else { return XCTFail("Expected gyro mouse output") }
        XCTAssertEqual(dx, Double(164) / 32768 * 2000 * 0.004 * 12 * 2, accuracy: 1e-8)
        XCTAssertEqual(dy, 0)
        XCTAssertTrue(events.events.contains { if case .sensorsUpdated(let value) = $0 { value.gyroStatus == .ready } else { false } })
        XCTAssertEqual(events.lifecycleEvents.filter { $0 == .outputArmed }.count, 2)
    }

    func testTiltHorizontalRuntimeMatchesOperatorConfirmedWireAxis() throws {
        let clock = ManualUptimeClock()
        let output = RecordingOutput()
        let events = EventRecorder()
        let gate = OutputGate(enabled: true)
        var configuration = PaddrConfiguration.default
        configuration.gyro = .init(enabled: true, activation: .always, sensitivity: 12, horizontalScale: 2,
                                   holdingAngleDegrees: 0, horizontalUsesTilt: true,
                                   smoothing: 0, noiseThreshold: 0)
        var steps: [ScriptedHID.Step] = [.report(sensorRuntimeReport(), at: 0),
                                         .perform { XCTAssertTrue(gate.requestGyroCalibration()) }, .wake(at: 0)]
        steps += (1 ... 130).map { index in
            .report(sensorRuntimeReport(tick: UInt32(index * 4000)), at: UInt64(index) * 4_000_000)
        }
        steps += [
            .report(sensorRuntimeReport(tick: 524_000, gyroY: 164), at: 524_000_000),
            .report(sensorRuntimeReport(tick: 528_000, gyroZ: 164), at: 528_000_000),
            .perform { gate.setEnabled(false) }, .wake(at: 532_000_000), .remove,
        ]
        _ = try run(configuration: configuration, outputGate: gate,
                    hid: ScriptedHID(clock: clock, steps: steps), clock: clock, output: output, events: events)
        XCTAssertEqual(output.actions.count, 1, "Turning must not move the cursor in flat tilt mode")
        guard case let .mouseMove(dx, dy) = try XCTUnwrap(output.actions.first) else {
            return XCTFail("Expected tilt-driven mouse movement")
        }
        XCTAssertEqual(dx, -Double(164) / 32768 * 2000 * 0.004 * 12 * 2, accuracy: 1e-8)
        XCTAssertEqual(dy, 0)
        XCTAssertFalse(gate.isEnabled)
    }

    func testSensorTelemetryWorksWithOutputOffCoalescesAndExpires() throws {
        let clock = ManualUptimeClock()
        let output = RecordingOutput()
        let events = EventRecorder()
        let gate = OutputGate(enabled: false)
        var steps: [ScriptedHID.Step] = []
        for index in 0 ... 100 {
            let grips: UInt32 = index % 2 == 0 ? 0x2000_0000 : 0x1000_0000
            let bytes = sensorRuntimeReport(tick: UInt32(index * 4000), grips: grips)
            steps.append(.report(bytes, at: UInt64(index) * 4_000_000))
        }
        steps += [.wake(at: 500_000_000), .report([0x46, 2], at: 504_000_000), .stop]
        let hid = ScriptedHID(clock: clock, steps: steps)
        _ = try run(outputGate: gate, hid: hid, clock: clock, output: output, events: events)
        let sensorValues = events.events.compactMap { event -> ControllerSensorStatus? in
            if case let .sensorsUpdated(value) = event { return value }
            return nil
        }
        XCTAssertFalse(sensorValues.isEmpty)
        XCTAssertLessThanOrEqual(sensorValues.count, 7)
        XCTAssertEqual(sensorValues.first?.grips, .init(leftTouched: true))
        XCTAssertEqual(sensorValues.first?.motionAvailable, true)
        XCTAssertEqual(sensorValues.last, .init())
        XCTAssertTrue(output.actions.isEmpty)
        XCTAssertFalse(events.lifecycleEvents.contains(.outputArmed))
    }

    func testGripGateDisableAndReconnectRequireFreshNeutralAndObserveOnlyPostsNothing() throws {
        for observeOnly in [false, true] {
            let clock = ManualUptimeClock()
            let output = RecordingOutput()
            let events = EventRecorder()
            let gate = OutputGate(enabled: true)
            var config = PaddrConfiguration.default
            config.gripTouch.right = "mouse-right"
            let hid = ScriptedHID(clock: clock, steps: [
                .report(sensorRuntimeReport(), at: 0),
                .report(sensorRuntimeReport(grips: 0x1000_0000), at: 4_000_000),
                .perform { gate.setEnabled(false) }, .wake(at: 8_000_000),
                .perform { gate.setEnabled(true) },
                .report(sensorRuntimeReport(grips: 0x1000_0000), at: 12_000_000),
                .report(sensorRuntimeReport(), at: 16_000_000),
                .report(sensorRuntimeReport(grips: 0x1000_0000), at: 20_000_000),
                .report([0x46, 1], at: 24_000_000),
                .report(sensorRuntimeReport(grips: 0x1000_0000), at: 28_000_000),
                .report(sensorRuntimeReport(), at: 32_000_000),
                .report(sensorRuntimeReport(grips: 0x1000_0000), at: 36_000_000), .remove,
            ])
            _ = try run(configuration: config, observeOnly: observeOnly, outputGate: gate,
                        hid: hid, clock: clock, output: output, events: events)
            XCTAssertEqual(events.lifecycleEvents.filter { $0 == .outputArmed }.count, 3)
            let pair: [TrackpadOutputAction] = [.mouseButton(.right, isPressed: true), .mouseButton(.right, isPressed: false)]
            XCTAssertEqual(output.actions, observeOnly ? [] : pair + pair + pair)
        }
    }

    func testGripReleaseFailureRetainsLedgerAndBlocksNewRun() throws {
        let token = TrackpadStopToken()
        let clock = ManualUptimeClock()
        let hid = ScriptedHID(clock: clock, steps: [
            .report(sensorRuntimeReport(), at: 0),
            .report(sensorRuntimeReport(grips: 0x2000_0000), at: 4_000_000), .stop,
        ])
        var config = PaddrConfiguration.default
        config.gripTouch.left = "f1"
        XCTAssertThrowsError(try TrackpadRuntime.run(configuration: config, observeOnly: false, stopToken: token,
                                                     dependencies: .init(openHID: { hid }, makeOutput: { FailingReleaseOutput() }, uptimeNanoseconds: { clock.now })))
        XCTAssertTrue(token.hasPendingOutputs)
        let opened = Mutex(false)
        XCTAssertThrowsError(try TrackpadRuntime.run(configuration: config, observeOnly: false, stopToken: token,
                                                     dependencies: .init(openHID: { opened.withLock { $0 = true }; return hid },
                                                                         makeOutput: { RecordingOutput() }, uptimeNanoseconds: { clock.now })))
        XCTAssertFalse(opened.withLock { $0 })
    }

    func testCalibrationRequestRevisionIsIndependentAndDisabledRequestsAreRejected() {
        let gate = OutputGate(enabled: false)
        XCTAssertFalse(gate.requestGyroCalibration())
        XCTAssertEqual(gate.snapshot, .init(isEnabled: false, revision: 0, gyroCalibrationRevision: 0))
        XCTAssertEqual(gate.setEnabled(true), 1)
        for _ in 0 ..< 3 { XCTAssertTrue(gate.requestGyroCalibration()) }
        XCTAssertEqual(gate.snapshot, .init(isEnabled: true, revision: 1, gyroCalibrationRevision: 3))
        XCTAssertEqual(gate.setEnabled(false), 2)
        XCTAssertFalse(gate.requestGyroCalibration())
        XCTAssertEqual(gate.snapshot, .init(isEnabled: false, revision: 2, gyroCalibrationRevision: 3))
    }

    func testRuntimeRecalibrationStopsGyroWithoutReleasingPadRearOrGripOwners() throws {
        let clock = ManualUptimeClock()
        let output = RecordingOutput()
        let events = EventRecorder()
        let gate = OutputGate(enabled: true)
        var configuration = PaddrConfiguration.default
        configuration.left.mode = .dpad
        configuration.left.dpadKeys.up = "space"
        configuration.gripTouch.left = "f1"
        configuration.rearButtons.l4 = "f2"
        configuration.gyro = .init(enabled: true, sensitivity: 12, horizontalScale: 2, holdingAngleDegrees: 0,
                                   horizontalUsesTilt: false, smoothing: 0)
        var steps: [ScriptedHID.Step] = []
        for index in 0 ... 130 {
            steps.append(.report(sensorRuntimeReport(tick: UInt32(index * 4000)), at: UInt64(index) * 4_000_000))
            if index == 0 {
                steps.append(.perform { XCTAssertTrue(gate.requestGyroCalibration()) })
                steps.append(.wake(at: 0))
            }
        }
        let held: UInt32 = 0x3002_0000
        steps.append(.report(sensorRuntimeReport(tick: 524_000, grips: held, padHeld: true), at: 524_000_000))
        steps.append(.report(sensorRuntimeReport(tick: 528_000, grips: held, gyroY: 164, padHeld: true), at: 528_000_000))
        steps.append(.perform { XCTAssertTrue(gate.requestGyroCalibration()) })
        steps.append(.wake(at: 532_000_000))
        for index in 134 ... 274 {
            let bytes = sensorRuntimeReport(tick: UInt32(index * 4000), grips: held,
                                            gyroY: index < 144 ? 164 : 0, padHeld: true)
            steps.append(.report(bytes, at: UInt64(index) * 4_000_000))
        }
        steps.append(.report(sensorRuntimeReport(tick: 1_100_000, grips: 0x2002_0000, padHeld: true), at: 1_100_000_000))
        steps.append(.report(sensorRuntimeReport(tick: 1_104_000, grips: held, gyroY: 164, padHeld: true), at: 1_104_000_000))
        steps.append(.report(sensorRuntimeReport(tick: 1_108_000, grips: held, gyroY: 164, padHeld: true), at: 1_108_000_000))
        steps.append(.report(sensorRuntimeReport(tick: 1_112_000), at: 1_112_000_000))
        let hid = ScriptedHID(clock: clock, steps: steps)
        _ = try run(configuration: configuration, outputGate: gate, hid: hid, clock: clock, output: output, events: events)
        let movements = output.actions.filter { if case .mouseMove = $0 { true } else { false } }
        XCTAssertEqual(movements.count, 2)
        let heldActions = output.actions.filter { if case .key = $0 { true } else { false } }
        let space = try KeyCatalog.resolve("space")
        let f1 = try KeyCatalog.resolve("f1")
        let f2 = try KeyCatalog.resolve("f2")
        XCTAssertEqual(heldActions, [.key(space, isPressed: true), .key(f2, isPressed: true), .key(f1, isPressed: true),
                                     .key(space, isPressed: false), .key(f2, isPressed: false), .key(f1, isPressed: false)])
        XCTAssertEqual(gate.snapshot, .init(isEnabled: true, revision: 0, gyroCalibrationRevision: 2))
        XCTAssertEqual(events.lifecycleEvents.filter { $0 == .outputArmed }.count, 1)
        XCTAssertTrue(outputReleasedEvents(in: events.events).isEmpty)
        let calibrations = events.events.filter { event in
            if case let .sensorsUpdated(value) = event { value.gyroStatus == .calibrating } else { false }
        }
        XCTAssertEqual(calibrations.count, 2)
    }

    func testCalibrationRequestsWithoutAnEpochOrAfterControllerLossCannotReviveOutput() throws {
        let clock = ManualUptimeClock()
        let output = RecordingOutput()
        let events = EventRecorder()
        let gate = OutputGate(enabled: true)
        var configuration = PaddrConfiguration.default
        configuration.gyro.enabled = true
        configuration.gripTouch.left = "f1"
        let hid = ScriptedHID(clock: clock, steps: [
            .perform { XCTAssertTrue(gate.requestGyroCalibration()) }, .wake(at: 0),
            .report(sensorRuntimeReport(), at: 4_000_000),
            .report(sensorRuntimeReport(grips: 0x2000_0000), at: 8_000_000),
            .report([0x46, 1], at: 12_000_000),
            .perform { XCTAssertTrue(gate.requestGyroCalibration()) }, .wake(at: 16_000_000),
            .report(sensorRuntimeReport(grips: 0x2000_0000), at: 20_000_000),
            .report(sensorRuntimeReport(), at: 24_000_000),
            .report(sensorRuntimeReport(grips: 0x2000_0000), at: 28_000_000), .remove,
        ])
        _ = try run(configuration: configuration, outputGate: gate, hid: hid, clock: clock, output: output, events: events)
        let key = try KeyCatalog.resolve("f1")
        XCTAssertEqual(output.actions, [.key(key, isPressed: true), .key(key, isPressed: false),
                                        .key(key, isPressed: true), .key(key, isPressed: false)])
        XCTAssertEqual(gate.snapshot, .init(isEnabled: true, revision: 0, gyroCalibrationRevision: 2))
        XCTAssertEqual(events.lifecycleEvents.filter { $0 == .outputArmed }.count, 2)
        XCTAssertTrue(outputReleasedEvents(in: events.events).isEmpty)
    }

    func testSameRightGripCanHoldKeyOrMouseAndActivateGyroThroughCalibrationAndCleanup() throws {
        for binding in ["space", "mouse-left", "mouse-right"] {
            for ending in ["release", "disable", "disconnect", "stale"] {
                let clock = ManualUptimeClock()
                let events = EventRecorder()
                let gate = OutputGate(enabled: true)
                let posted = Mutex<[CGEventRequest]>([])
                let output = CGEventOutput(currentMouseLocation: { CGPoint(x: 100, y: 200) },
                                           postEvent: { request in posted.withLock { $0.append(request) } })
                var configuration = PaddrConfiguration.default
                configuration.gyro = .init(enabled: true, activation: .rightGrip, holdingAngleDegrees: 0,
                                           horizontalUsesTilt: false, smoothing: 0)
                configuration.gripTouch.right = binding
                let held: UInt32 = 0x1000_0000
                var steps: [ScriptedHID.Step] = [
                    .report(sensorRuntimeReport(grips: held), at: 0),
                    .perform { XCTAssertFalse(events.lifecycleEvents.contains(.outputArmed)) },
                    .report(sensorRuntimeReport(tick: 4_000), at: 4_000_000),
                ]
                for index in 2 ... 140 {
                    steps.append(.report(sensorRuntimeReport(tick: UInt32(index * 4000)),
                                         at: UInt64(index) * 4_000_000))
                }
                steps += [
                    .perform {
                        XCTAssertTrue(posted.withLock { $0.isEmpty })
                        XCTAssertFalse(events.events.contains {
                            if case let .sensorsUpdated(status) = $0 {
                                return [.calibrating, .ready, .active].contains(status.gyroStatus)
                            }
                            return false
                        }, "Enabling output and holding still cannot start calibration")
                        XCTAssertTrue(gate.requestGyroCalibration())
                    }, .wake(at: 564_000_000),
                ]
                for index in 142 ... 272 {
                    steps.append(.report(sensorRuntimeReport(tick: UInt32(index * 4000)),
                                         at: UInt64(index) * 4_000_000))
                }
                steps += [
                    .report(sensorRuntimeReport(tick: 1_092_000, grips: held), at: 1_092_000_000),
                    .report(sensorRuntimeReport(tick: 1_096_000, grips: held, gyroY: 164), at: 1_096_000_000),
                    .perform { XCTAssertTrue(gate.requestGyroCalibration()) }, .wake(at: 1_100_000_000),
                ]
                for index in 276 ... 406 {
                    steps.append(.report(sensorRuntimeReport(tick: UInt32(index * 4000), grips: held),
                                         at: UInt64(index) * 4_000_000))
                }
                steps += [
                    // Still-held activation must not resume motion after recalibration.
                    .report(sensorRuntimeReport(tick: 1_628_000, grips: held, gyroY: 164), at: 1_628_000_000),
                    .report(sensorRuntimeReport(tick: 1_632_000), at: 1_632_000_000),
                    .report(sensorRuntimeReport(tick: 1_636_000, grips: held), at: 1_636_000_000),
                    .report(sensorRuntimeReport(tick: 1_640_000, grips: held, gyroY: 164), at: 1_640_000_000),
                ]
                switch ending {
                case "release":
                    steps.append(.report(sensorRuntimeReport(tick: 1_644_000, gyroY: 164), at: 1_644_000_000))
                case "disable":
                    steps += [.perform { gate.setEnabled(false) }, .wake(at: 1_644_000_000)]
                case "disconnect":
                    steps.append(.report([0x46, 1], at: 1_644_000_000))
                default:
                    steps.append(.wake(at: 1_740_000_000))
                }
                steps.append(.remove)
                let hid = ScriptedHID(clock: clock, steps: steps)
                _ = try run(configuration: configuration, outputGate: gate, hid: hid,
                            clock: clock, output: output, events: events)
                let trace = posted.withLock { requests in
                    requests.map { request -> String in
                        switch request {
                        case let .key(_, isPressed): return isPressed ? "down" : "up"
                        case let .mouse(kind, _, _, _, _, _):
                            switch kind {
                            case .leftDown, .rightDown: return "down"
                            case .leftUp, .rightUp: return "up"
                            case .leftDragged: return "left-drag"
                            case .rightDragged: return "right-drag"
                            case .moved: return "move"
                            }
                        case .scroll: return "unexpected-scroll"
                        }
                    }
                }
                let motion = binding == "space" ? "move" : binding == "mouse-left" ? "left-drag" : "right-drag"
                XCTAssertEqual(trace, ["down", motion, "up", "down", motion, "up"], "\(binding), \(ending)")
                XCTAssertEqual(events.lifecycleEvents.filter { $0 == .outputArmed }.count, 1)
            }
        }
    }

    func testMidBatchGateDisableStopsRemainingPressesAndReleasesPrefixBeforeAck() throws {
        let clock = ManualUptimeClock()
        let timeline = TimelineRecorder()
        let gate = OutputGate(enabled: true)
        let output = RecordingOutput { action in
            timeline.append("action:\(action.description)")
            if action.description == "key space down" {
                gate.setEnabled(false)
            }
        }
        let events = EventRecorder { event in
            if case let .outputReleased(revision) = event {
                timeline.append("event:outputReleased(\(revision))")
            }
        }
        let hid = ScriptedHID(clock: clock, steps: [
            .report(neutralReport(), at: 0),
            .report(report(leftTouched: true, rightTouched: true), at: 10),
            .wake(at: 20),
            .stop,
        ])
        var configuration = PaddrConfiguration.default
        configuration.left.mode = .dpad
        configuration.left.dpadKeys.up = "space"
        configuration.right.mode = .dpad
        configuration.right.dpadKeys.up = "return"

        let result = try run(
            configuration: configuration,
            outputGate: gate,
            hid: hid,
            clock: clock,
            output: output,
            events: events
        )

        let space = try KeyCatalog.resolve("space")
        XCTAssertEqual(output.actions, [
            .key(space, isPressed: true),
            .key(space, isPressed: false),
        ])
        XCTAssertEqual(result.summary.actionCount, 1)
        XCTAssertEqual(timeline.entries, [
            "action:key space down",
            "action:key space up",
            "event:outputReleased(1)",
        ])
    }

    func testMidBatchStopTokenStopsRemainingPressesAndReleasesOnlyDispatchedPrefix() throws {
        let clock = ManualUptimeClock()
        let token = TrackpadStopToken()
        let output = RecordingOutput { action in
            if action.description == "key space down" {
                token.requestStop()
            }
        }
        let hid = ScriptedHID(clock: clock, steps: [
            .report(neutralReport(), at: 0),
            .report(report(leftTouched: true, rightTouched: true), at: 10),
            .wake(at: 20),
        ])
        var configuration = PaddrConfiguration.default
        configuration.left.mode = .dpad
        configuration.left.dpadKeys.up = "space"
        configuration.right.mode = .dpad
        configuration.right.dpadKeys.up = "return"

        let result = try TrackpadRuntime.run(
            configuration: configuration,
            observeOnly: false,
            outputGate: OutputGate(enabled: true),
            stopToken: token,
            dependencies: TrackpadRuntimeDependencies(
                openHID: { hid },
                makeOutput: { output },
                uptimeNanoseconds: { clock.now }
            )
        )

        let space = try KeyCatalog.resolve("space")
        XCTAssertEqual(result.termination, .stopped)
        XCTAssertEqual(output.actions, [
            .key(space, isPressed: true),
            .key(space, isPressed: false),
        ])
        XCTAssertFalse(token.hasPendingOutputs)
    }

    func testMidBatchGateDisableRetriesFailOnceReleaseAndSuppressesAckOnPersistentFailure() throws {
        var configuration = PaddrConfiguration.default
        configuration.left.mode = .dpad
        configuration.left.dpadKeys.up = "space"
        configuration.right.mode = .dpad
        configuration.right.dpadKeys.up = "return"
        let space = try KeyCatalog.resolve("space")

        // Fail once on release, then succeed on retry: ack fires after release commits.
        do {
            let clock = ManualUptimeClock()
            let gate = OutputGate(enabled: true)
            let output = RevokingFailingReleaseOutput(failReleaseCount: 1) { action in
                if action == .key(space, isPressed: true) { gate.setEnabled(false) }
            }
            let events = EventRecorder()
            let hid = ScriptedHID(clock: clock, steps: [
                .report(neutralReport(), at: 0),
                .report(report(leftTouched: true, rightTouched: true), at: 10),
                .wake(at: 20),
                .stop,
            ])

            _ = try run(
                configuration: configuration,
                outputGate: gate,
                hid: hid,
                clock: clock,
                output: output,
                events: events
            )

            XCTAssertEqual(output.attempts, [
                .key(space, isPressed: true),
                .key(space, isPressed: false),
                .key(space, isPressed: false),
            ])
            XCTAssertEqual(output.committed, [
                .key(space, isPressed: true),
                .key(space, isPressed: false),
            ])
            XCTAssertEqual(outputReleasedEvents(in: events.lifecycleEvents), [.outputReleased(revision: 1)])
        }

        // Persistent release failure: return is never attempted, ack is never emitted, pending remains.
        do {
            let clock = ManualUptimeClock()
            let gate = OutputGate(enabled: true)
            let token = TrackpadStopToken()
            let output = RevokingFailingReleaseOutput(failReleaseCount: .max) { action in
                if action == .key(space, isPressed: true) { gate.setEnabled(false) }
            }
            let events = EventRecorder()
            let hid = ScriptedHID(clock: clock, steps: [
                .report(neutralReport(), at: 0),
                .report(report(leftTouched: true, rightTouched: true), at: 10),
                .wake(at: 20),
            ])

            XCTAssertThrowsError(try TrackpadRuntime.run(
                configuration: configuration,
                observeOnly: false,
                outputGate: gate,
                stopToken: token,
                dependencies: TrackpadRuntimeDependencies(
                    openHID: { hid },
                    makeOutput: { output },
                    uptimeNanoseconds: { clock.now }
                ),
                onEvent: events.record
            ))

            XCTAssertFalse(output.attempts.contains { $0.description.contains("return") })
            XCTAssertEqual(outputReleasedEvents(in: events.lifecycleEvents), [])
            XCTAssertTrue(token.hasPendingOutputs)
        }
    }

    func testRapidOffOnBetweenReportsAndMidBatchReleasesPriorHoldAndRequiresFreshNeutral() throws {
        var configuration = PaddrConfiguration.default
        configuration.left.mode = .dpad
        configuration.left.dpadKeys.up = "space"
        configuration.right.mode = .dpad
        configuration.right.dpadKeys.up = "return"
        let space = try KeyCatalog.resolve("space")

        // Coalesced off/on between reports: prior hold releases and still-held input cannot re-press.
        do {
            let clock = ManualUptimeClock()
            let gate = OutputGate(enabled: true)
            let output = RecordingOutput()
            let events = EventRecorder()
            let hid = ScriptedHID(clock: clock, steps: [
                .report(neutralReport(), at: 0),
                .report(heldLeftReport(), at: 10),
                .perform {
                    gate.setEnabled(false)
                    gate.setEnabled(true)
                },
                .report(heldLeftReport(), at: 20),
                .report(neutralReport(), at: 30),
                .report(heldLeftReport(), at: 40),
                .report(neutralReport(), at: 50),
            ])

            _ = try run(
                configuration: configuration,
                outputGate: gate,
                hid: hid,
                clock: clock,
                output: output,
                events: events
            )

            XCTAssertEqual(output.actions, [
                .key(space, isPressed: true),
                .key(space, isPressed: false),
                .key(space, isPressed: true),
                .key(space, isPressed: false),
            ])
            XCTAssertEqual(events.lifecycleEvents.filter { $0 == .outputArmed }.count, 2)
        }

        // Coalesced off/on mid-batch: return is never pressed, space releases, neutral is required.
        do {
            let clock = ManualUptimeClock()
            let gate = OutputGate(enabled: true)
            let output = RecordingOutput { action in
                if action == .key(space, isPressed: true), gate.snapshot.revision == 0 {
                    gate.setEnabled(false)
                    gate.setEnabled(true)
                }
            }
            let events = EventRecorder()
            let hid = ScriptedHID(clock: clock, steps: [
                .report(neutralReport(), at: 0),
                .report(report(leftTouched: true, rightTouched: true), at: 10),
                .report(heldLeftReport(), at: 20),
                .report(neutralReport(), at: 30),
                .report(heldLeftReport(), at: 40),
                .report(neutralReport(), at: 50),
            ])

            _ = try run(
                configuration: configuration,
                outputGate: gate,
                hid: hid,
                clock: clock,
                output: output,
                events: events
            )

            XCTAssertEqual(output.actions, [
                .key(space, isPressed: true),
                .key(space, isPressed: false),
                .key(space, isPressed: true),
                .key(space, isPressed: false),
            ])
            XCTAssertEqual(events.lifecycleEvents.filter { $0 == .outputArmed }.count, 2)
        }
    }

    func testReportsCapturedBeforeEnableCannotArmOrEmitWhilePassiveObservationContinues() throws {
        var configuration = PaddrConfiguration.default
        configuration.left.mode = .dpad
        configuration.left.dpadKeys.up = "space"
        let space = try KeyCatalog.resolve("space")

        // Without injected gate clock (runtime observes enable boundary at wake/report uptime).
        do {
            let clock = ManualUptimeClock()
            let gate = OutputGate(enabled: false)
            let output = RecordingOutput()
            let events = EventRecorder()
            let hid = ScriptedHID(clock: clock, steps: [
                .report(sensorRuntimeReport(tick: 10_000), at: 10_000_000),
                .report(sensorRuntimeReport(tick: 60_000), at: 60_000_000),
                .perform {
                    clock.set(130_000_000)
                    gate.setEnabled(true)
                },
                .delayedReport(sensorRuntimeReport(tick: 120_000), receivedAt: 120_000_000, processedAt: 131_000_000),
                .delayedReport(
                    sensorRuntimeReport(tick: 124_000, grips: 0x2000_0000, padHeld: true),
                    receivedAt: 124_000_000,
                    processedAt: 132_000_000
                ),
                .report(sensorRuntimeReport(tick: 140_000, grips: 0x2000_0000, padHeld: true), at: 140_000_000),
                .report(sensorRuntimeReport(tick: 150_000), at: 150_000_000),
                .report(sensorRuntimeReport(tick: 160_000, padHeld: true), at: 160_000_000),
                .report(sensorRuntimeReport(tick: 170_000), at: 170_000_000),
            ])

            let result = try run(
                configuration: configuration,
                outputGate: gate,
                hid: hid,
                clock: clock,
                output: output,
                events: events
            )

            // Only the post-enable neutral (150ms) + press (160ms) + release (170ms) emit output.
            XCTAssertEqual(result.summary.reportCount, 8)
            XCTAssertEqual(output.actions, [
                .key(space, isPressed: true),
                .key(space, isPressed: false),
            ])
            XCTAssertEqual(events.lifecycleEvents.filter { $0 == .outputArmed }.count, 1)
            // Passive sensor observation still observed the pre-enable grip contact.
            let sawLeftGrip = events.events.contains { event in
                if case let .sensorsUpdated(status) = event {
                    return status.grips?.leftTouched == true
                }
                return false
            }
            XCTAssertTrue(sawLeftGrip)
        }

        // With clock-stamped gate: pre-enable delayed reports are rejected, while a report
        // received immediately after enable is admitted even if drained a millisecond later.
        do {
            let clock = ManualUptimeClock()
            let gate = OutputGate(enabled: false, uptimeNanoseconds: { clock.now })
            let output = RecordingOutput()
            let events = EventRecorder()
            let hid = ScriptedHID(clock: clock, steps: [
                .report(neutralReport(), at: 10_000_000),
                .perform {
                    clock.set(30_000_000)
                    gate.setEnabled(true)
                },
                .delayedReport(neutralReport(), receivedAt: 20_000_000, processedAt: 31_000_000),
                .delayedReport(heldLeftReport(), receivedAt: 24_000_000, processedAt: 32_000_000),
                .delayedReport(neutralReport(), receivedAt: 30_500_000, processedAt: 33_000_000),
                .delayedReport(heldLeftReport(), receivedAt: 31_500_000, processedAt: 34_000_000),
                .report(neutralReport(), at: 35_000_000),
            ])

            _ = try run(
                configuration: configuration,
                outputGate: gate,
                hid: hid,
                clock: clock,
                output: output,
                events: events
            )

            XCTAssertEqual(output.actions, [
                .key(space, isPressed: true),
                .key(space, isPressed: false),
            ])
            XCTAssertEqual(events.lifecycleEvents.filter { $0 == .outputArmed }.count, 1)
        }

        // Only pre-enable reports drained after enable: zero actions and never arms.
        do {
            let clock = ManualUptimeClock()
            let gate = OutputGate(enabled: false)
            let output = RecordingOutput()
            let events = EventRecorder()
            let hid = ScriptedHID(clock: clock, steps: [
                .report(neutralReport(), at: 10_000_000),
                .perform {
                    clock.set(30_000_000)
                    gate.setEnabled(true)
                },
                .delayedReport(neutralReport(), receivedAt: 20_000_000, processedAt: 31_000_000),
                .delayedReport(heldLeftReport(), receivedAt: 24_000_000, processedAt: 32_000_000),
                .stop,
            ])

            _ = try run(
                configuration: configuration,
                outputGate: gate,
                hid: hid,
                clock: clock,
                output: output,
                events: events
            )

            XCTAssertEqual(output.actions, [])
            XCTAssertEqual(events.lifecycleEvents.filter { $0 == .outputArmed }.count, 0)
        }
    }

    func testWirelessLinkKeepalivesDoNotKeepStaleHoldAliveAndRequireFreshNeutral() throws {
        let clock = ManualUptimeClock()
        let output = RecordingOutput()
        let events = EventRecorder()
        let hid = ScriptedHID(clock: clock, steps: [
            .report(neutralReport(), at: 0),
            .report(heldLeftReport(), at: 4_000_000),
            .report([0x46, 2], at: 900_000_000),
            .wake(at: 1_003_999_999),
            .wake(at: 1_004_000_000),
            .report([0x46, 2], at: 1_800_000_000),
            // State resumes still held: must not re-press before fresh neutral.
            .report(heldLeftReport(), at: 1_900_000_000),
            .report(neutralReport(), at: 1_950_000_000),
            .report(heldLeftReport(), at: 1_960_000_000),
            .report(neutralReport(), at: 1_970_000_000),
            .stop,
        ])
        var configuration = PaddrConfiguration.default
        configuration.left.mode = .dpad
        configuration.left.dpadKeys.up = "space"

        _ = try run(
            configuration: configuration,
            hid: hid,
            clock: clock,
            output: output,
            events: events
        )

        let space = try KeyCatalog.resolve("space")
        XCTAssertEqual(output.actions, [
            .key(space, isPressed: true),
            .key(space, isPressed: false),
            .key(space, isPressed: true),
            .key(space, isPressed: false),
        ])
        XCTAssertEqual(events.lifecycleEvents.filter { $0 == .controllerConnected }.count, 1)
        XCTAssertEqual(events.lifecycleEvents.filter {
            if case .controllerLost = $0 { return true }
            return false
        }.count, 0)
        XCTAssertEqual(events.lifecycleEvents.filter { $0 == .outputArmed }.count, 2)
        XCTAssertEqual(events.lifecycleEvents.filter { $0 == .outputDisarmed }.count, 1)
    }

    func testWirelessLinkOnlyStreamReleasesHeldOutputBeforeStreamStop() throws {
        let clock = ManualUptimeClock()
        let timeline = TimelineRecorder()
        let output = RecordingOutput { action in timeline.append(action.description) }
        let hid = ScriptedHID(clock: clock, steps: [
            .report(neutralReport(), at: 0),
            .report(heldLeftReport(), at: 4_000_000),
            .report([0x46, 2], at: 900_000_000),
            .report([0x46, 2], at: 1_800_000_000),
            .perform { timeline.append("before-stop") },
            .stop,
        ])
        var configuration = PaddrConfiguration.default
        configuration.left.mode = .dpad
        configuration.left.dpadKeys.up = "space"

        _ = try run(
            configuration: configuration,
            hid: hid,
            clock: clock,
            output: output,
            events: EventRecorder()
        )

        XCTAssertEqual(timeline.entries, [
            "key space down",
            "key space up",
            "before-stop",
        ])
    }

    #if canImport(CoreGraphics)
    func testDisableDuringMousePointerLookupPreventsPostAndEmitsReleaseAck() throws {
        // Mouse button press: disabling the gate while looking up the cursor location
        // must prevent the mouse-down from posting and still emit the release ack.
        do {
            let clock = ManualUptimeClock()
            let events = EventRecorder()
            let gate = OutputGate(enabled: true)
            let posts = Mutex<[CGEventRequest]>([])
            let output = CGEventOutput(
                currentMouseLocation: {
                    if gate.isEnabled { gate.setEnabled(false) }
                    return .zero
                },
                postEvent: { request in
                    posts.withLock { $0.append(request) }
                }
            )
            let hid = ScriptedHID(clock: clock, steps: [
                .report(neutralReport(), at: 0),
                .report(heldLeftReport(), at: 5_000_000),
                .wake(at: 10_000_000),
                .stop,
            ])
            var configuration = PaddrConfiguration.default
            configuration.left.mode = .dpad
            configuration.left.dpadKeys.up = "mouse-left"

            _ = try run(
                configuration: configuration,
                outputGate: gate,
                hid: hid,
                clock: clock,
                output: output,
                events: events
            )

            XCTAssertEqual(posts.withLock { $0 }, [])
            XCTAssertTrue(events.events.contains(.outputReleased(revision: 1)))
        }

        // Mouse movement: disabling during pointer lookup must also suppress the move event.
        do {
            let clock = ManualUptimeClock()
            let events = EventRecorder()
            let gate = OutputGate(enabled: true)
            let posts = Mutex<[CGEventRequest]>([])
            let lookupCount = Mutex(0)
            let output = CGEventOutput(
                currentMouseLocation: {
                    lookupCount.withLock { $0 += 1 }
                    if gate.isEnabled { gate.setEnabled(false) }
                    return .zero
                },
                postEvent: { request in
                    posts.withLock { $0.append(request) }
                }
            )
            let hid = ScriptedHID(clock: clock, steps: [
                .report(neutralReport(), at: 0),
                .report(report(leftTouched: true, rightTouched: false, leftX: 0), at: 4_000_000),
                .report(report(leftTouched: true, rightTouched: false, leftX: 8000), at: 8_000_000),
                .wake(at: 12_000_000),
                .stop,
            ])
            var configuration = PaddrConfiguration.default
            configuration.left.mode = .mouse

            _ = try run(
                configuration: configuration,
                outputGate: gate,
                hid: hid,
                clock: clock,
                output: output,
                events: events
            )

            XCTAssertEqual(lookupCount.withLock { $0 }, 1)
            XCTAssertEqual(posts.withLock { $0 }, [])
            XCTAssertTrue(events.events.contains(.outputReleased(revision: 1)))
        }
    }
    #endif

    func testDelayedStateReportCrossingWallClockDeadlineDisarmsInsteadOfEmitting() throws {
        let clock = ManualUptimeClock()
        let events = EventRecorder()
        let output = RecordingOutput()
        let hid = ScriptedHID(clock: clock, steps: [
            .report(neutralReport(), at: 0),
            .report([0x46, 2], at: 800_000_000),
            .delayedReport(heldLeftReport(), receivedAt: 999_000_000, processedAt: 1_020_000_000),
            .wake(at: 1_020_000_001),
            .report(neutralReport(), at: 1_030_000_000),
            .report(heldLeftReport(), at: 1_040_000_000),
            .stop,
        ])
        var configuration = PaddrConfiguration.default
        configuration.left.mode = .dpad
        configuration.left.dpadKeys.up = "space"

        _ = try run(
            configuration: configuration,
            hid: hid,
            clock: clock,
            output: output,
            events: events
        )

        let space = try KeyCatalog.resolve("space")
        XCTAssertTrue(events.events.contains(.outputDisarmed))
        // Controller remained connected via the 800 ms keepalive, so it was not lost,
        // and only the post-neutral press at 1040 ms emitted a single space press/release.
        XCTAssertFalse(events.events.contains { if case .controllerLost = $0 { true } else { false } })
        XCTAssertEqual(output.actions, [
            .key(space, isPressed: true),
            .key(space, isPressed: false),
        ])
        XCTAssertEqual(events.lifecycleEvents.filter { $0 == .outputArmed }.count, 2)
    }

    func testSessionEventBufferPreservesReleaseAcknowledgementAcrossControllerReconnectOverflow() async {
        let produced = Mutex(false)
        let session = TrackpadSession { _, _, _, token, emit in
            let summary = TrackpadRunSummary(reportCount: 1, actionCount: 0)
            emit(.waitingForController("Fake receiver"))
            emit(.controllerConnected)
            emit(.outputArmed)
            emit(.outputReleased(revision: 2))
            emit(.controllerLost(summary))
            emit(.controllerConnected)
            for _ in 0 ..< 70 {
                emit(.progress(summary))
            }
            produced.withLock { $0 = true }
            while token.shouldContinue {
                Thread.sleep(forTimeInterval: 0.001)
            }
            return TrackpadRunResult(summary: summary, termination: .stopped)
        }

        let stream = await session.start(configuration: .default)
        while !produced.withLock({ $0 }) {
            await Task.yield()
        }
        await session.stop()

        var received: [TrackpadSessionEvent] = []
        for await event in stream {
            received.append(event)
        }

        XCTAssertTrue(
            received.contains(.outputReleased(revision: 2)),
            "Expected .outputReleased(revision: 2) to survive reconnect + buffer overflow; got \(received)"
        )
        XCTAssertTrue(received.contains(.controllerConnected))
    }

    func testSameFrameSharedBindingHandoffBetweenPadRearAndGripInBothDirections() throws {
        let space = try KeyCatalog.resolve("space")
        let dKey = try KeyCatalog.resolve("d")
        let wKey = try KeyCatalog.resolve("w")

        // Pad -> Rear L4 and Rear L4 -> Pad in the same frame must both stay continuously held.
        for padStarts in [true, false] {
            let clock = ManualUptimeClock()
            let output = RecordingOutput()
            var configuration = PaddrConfiguration.default
            configuration.left.mode = .dpad
            configuration.left.dpadKeys.up = "space"
            configuration.rearButtons.l4 = "space"
            let firstHold = padStarts ? rearReport(0, padHeld: true) : rearReport(0x20000, padHeld: false)
            let secondHold = padStarts ? rearReport(0x20000, padHeld: false) : rearReport(0, padHeld: true)
            let hid = ScriptedHID(clock: clock, steps: [
                .report(neutralReport(), at: 0),
                .report(firstHold, at: 10),
                .report(secondHold, at: 20),
                .report(neutralReport(), at: 30),
            ])

            _ = try run(
                configuration: configuration,
                hid: hid,
                clock: clock,
                output: output,
                events: EventRecorder()
            )

            XCTAssertEqual(
                output.actions,
                [.key(space, isPressed: true), .key(space, isPressed: false)],
                "padStarts=\(padStarts)"
            )
        }

        // Pad -> Right grip handoff for mouse-left with simultaneous right-pad motion keeps drag intact.
        do {
            let clock = ManualUptimeClock()
            let posted = Mutex<[CGEventRequest]>([])
            let output = CGEventOutput(
                currentMouseLocation: { CGPoint(x: 100, y: 100) },
                postEvent: { request in posted.withLock { $0.append(request) } }
            )
            var configuration = PaddrConfiguration.default
            configuration.left.mode = .dpad
            configuration.left.dpadKeys.up = TapBindingCatalog.leftMouseButton
            configuration.right.mode = .mouse
            configuration.right.sensitivity = 1
            configuration.right.mouseDeadzone = 0
            configuration.right.pointerSmoothingEnabled = false
            configuration.gripTouch.right = TapBindingCatalog.leftMouseButton

            var handoffWithMove = sensorRuntimeReport(tick: 12_000, grips: 0x1000_0000, padHeld: false)
            // Right pad touched and moved +1000 raw X from previous frame's touch at 0.
            var touchBoth = sensorRuntimeReport(tick: 8_000, grips: 0, padHeld: true)
            // Set right pad touched bit (0x0020_0000) in bytes[2..5].
            touchBoth[4] |= 0x20
            handoffWithMove[4] |= 0x20
            write(2000, to: &handoffWithMove, at: 24)

            let hid = ScriptedHID(clock: clock, steps: [
                .report(sensorRuntimeReport(tick: 4_000), at: 4_000_000),
                .report(touchBoth, at: 8_000_000),
                .report(handoffWithMove, at: 12_000_000),
                .report(sensorRuntimeReport(tick: 16_000), at: 16_000_000),
            ])

            _ = try run(
                configuration: configuration,
                hid: hid,
                clock: clock,
                output: output,
                events: EventRecorder()
            )

            let mouseKinds = posted.withLock { requests in
                requests.compactMap { request -> String? in
                    guard case let .mouse(kind, _, _, _, _, _) = request else { return nil }
                    switch kind {
                    case .leftDown: return "leftDown"
                    case .leftDragged: return "leftDragged"
                    case .leftUp: return "leftUp"
                    case .moved: return "moved"
                    case .rightDown, .rightDragged, .rightUp: return "right"
                    }
                }
            }
            XCTAssertEqual(mouseKinds, ["leftDown", "leftDragged", "leftUp"])
        }

        // Different bindings in the same frame still emit release before press.
        do {
            let clock = ManualUptimeClock()
            let output = RecordingOutput()
            var configuration = PaddrConfiguration.default
            configuration.left.mode = .dpad
            configuration.left.dpadKeys.up = "w"
            configuration.rearButtons.l4 = "d"
            let hid = ScriptedHID(clock: clock, steps: [
                .report(neutralReport(), at: 0),
                .report(rearReport(0, padHeld: true), at: 10),
                .report(rearReport(0x20000, padHeld: false), at: 20),
                .report(neutralReport(), at: 30),
            ])

            _ = try run(
                configuration: configuration,
                hid: hid,
                clock: clock,
                output: output,
                events: EventRecorder()
            )

            XCTAssertEqual(output.actions, [
                .key(wKey, isPressed: true),
                .key(wKey, isPressed: false),
                .key(dKey, isPressed: true),
                .key(dKey, isPressed: false),
            ])
        }
    }

    func testGyroContactStartingDuringCalibrationRequiresRetouchWithoutAffectingGripBinding() throws {
        let clock = ManualUptimeClock()
        let output = RecordingOutput()
        let events = EventRecorder()
        let gate = OutputGate(enabled: true)
        var configuration = PaddrConfiguration.default
        configuration.gyro = GyroConfiguration(
            enabled: true,
            activation: .rightGrip,
            sensitivity: 10,
            verticalScale: 1,
            horizontalScale: 1,
            holdingAngleDegrees: 0,
            horizontalUsesTilt: false,
            smoothing: 0,
            noiseThreshold: 0
        )
        configuration.gripTouch.right = "space"
        let rightGrip: UInt32 = 0x1000_0000
        var steps: [ScriptedHID.Step] = [
            .report(sensorRuntimeReport(tick: 0), at: 0),
            .perform { gate.requestGyroCalibration() },
            .wake(at: 4_000_000),
        ]
        // First half of calibration untouched, second half touched and held through completion.
        for index in 1 ... 60 {
            steps.append(.report(sensorRuntimeReport(tick: UInt32(index * 4000)), at: UInt64(index) * 4_000_000))
        }
        for index in 61 ... 130 {
            steps.append(.report(
                sensorRuntimeReport(tick: UInt32(index * 4000), grips: rightGrip),
                at: UInt64(index) * 4_000_000
            ))
        }
        // Motion while still holding the same grip contact from calibration must NOT move the mouse.
        for index in 131 ... 136 {
            steps.append(.report(
                sensorRuntimeReport(tick: UInt32(index * 4000), grips: rightGrip, gyroY: 164),
                at: UInt64(index) * 4_000_000
            ))
        }
        // Release grip, then retouch and rotate: aiming should start only after retouch.
        steps.append(.report(sensorRuntimeReport(tick: 137 * 4000), at: 137 * 4_000_000))
        steps.append(.report(sensorRuntimeReport(tick: 138 * 4000, grips: rightGrip), at: 138 * 4_000_000))
        steps.append(.report(sensorRuntimeReport(tick: 139 * 4000, grips: rightGrip, gyroY: 164), at: 139 * 4_000_000))
        steps.append(.report(sensorRuntimeReport(tick: 140 * 4000), at: 140 * 4_000_000))
        steps.append(.stop)

        _ = try run(
            configuration: configuration,
            outputGate: gate,
            hid: ScriptedHID(clock: clock, steps: steps),
            clock: clock,
            output: output,
            events: events
        )

        let space = try KeyCatalog.resolve("space")
        let mouseMovesBeforeRelease = output.actions.prefix { $0 != .key(space, isPressed: false) }
            .filter { if case .mouseMove = $0 { true } else { false } }
        let mouseMovesAfterRetouch = output.actions.drop(while: { $0 != .key(space, isPressed: false) })
            .filter { if case .mouseMove = $0 { true } else { false } }
        XCTAssertTrue(mouseMovesBeforeRelease.isEmpty)
        XCTAssertEqual(mouseMovesAfterRetouch.count, 1)
        // Independent grip key binding still fired twice (during calibration and on retouch).
        XCTAssertEqual(output.actions.filter { $0 == .key(space, isPressed: true) }.count, 2)
        XCTAssertEqual(output.actions.filter { $0 == .key(space, isPressed: false) }.count, 2)
    }

    func testRuntimeReportDispatchLatencyStaysWellWithinRealTimeBudget() throws {
        let clock = ManualUptimeClock()
        let output = RecordingOutput()
        let events = EventRecorder()
        var configuration = PaddrConfiguration.default
        configuration.left.mode = .mouse
        configuration.left.pointerSmoothingEnabled = true
        configuration.right.mode = .dpad
        configuration.right.dpadKeys.up = "space"
        configuration.rearButtons.l4 = "f1"
        configuration.gripTouch.right = "e"

        var reports: [[UInt8]] = [sensorRuntimeReport(tick: 0)]
        reports.reserveCapacity(2001)
        for index in 1 ... 2000 {
            let x = Int16(((index % 40) - 20) * 120)
            var bytes = sensorRuntimeReport(
                tick: UInt32(index * 4000),
                grips: index.isMultiple(of: 20) ? 0x1000_0000 : 0,
                gyroY: Int16((index % 5) * 20),
                padHeld: true
            )
            write(x, to: &bytes, at: 18)
            reports.append(bytes)
        }

        let latencies = Mutex<[UInt64]>([])
        let hid = TimedBatchHID(clock: clock, reports: reports) { elapsed in
            latencies.withLock { $0.append(elapsed) }
        }

        let result = try TrackpadRuntime.run(
            configuration: configuration,
            observeOnly: false,
            outputGate: OutputGate(enabled: true),
            stopToken: TrackpadStopToken(),
            dependencies: TrackpadRuntimeDependencies(
                openHID: { hid },
                makeOutput: { output },
                uptimeNanoseconds: { clock.now }
            ),
            onEvent: events.record
        )

        XCTAssertEqual(result.summary.reportCount, 2001)
        let sorted = latencies.withLock { $0.sorted() }
        XCTAssertEqual(sorted.count, 2001)
        let p50 = sorted[sorted.count / 2]
        let p95 = sorted[Int(Double(sorted.count) * 0.95)]
        let p99 = sorted[Int(Double(sorted.count) * 0.99)]
        // 4 ms report interval budget; median stays well below 2 ms and Debug tail stays bounded even on loaded runners.
        XCTAssertLessThan(p50, 2_000_000, "p50 report latency = \(p50) ns")
        XCTAssertLessThan(p95, 5_000_000, "p95 report latency = \(p95) ns")
        XCTAssertLessThan(p99, 15_000_000, "p99 report latency = \(p99) ns")
    }

    private func run(
        configuration: PaddrConfiguration = .default,
        observeOnly: Bool = false,
        outputGate: OutputGate? = nil,
        duration: Duration? = nil,
        hid: ScriptedHID,
        clock: ManualUptimeClock,
        output: any TrackpadOutputDispatching = RecordingOutput(),
        events: EventRecorder
    ) throws -> TrackpadRunResult {
        try TrackpadRuntime.run(
            configuration: configuration,
            observeOnly: observeOnly,
            outputGate: outputGate,
            stopToken: TrackpadStopToken(),
            duration: duration,
            dependencies: TrackpadRuntimeDependencies(
                openHID: { hid },
                makeOutput: { output },
                uptimeNanoseconds: { clock.now }
            ),
            onEvent: events.record
        )
    }
}

private final class ManualUptimeClock: Sendable {
    private let storage = Mutex<UInt64>(0)
    var now: UInt64 { storage.withLock { $0 } }
    func set(_ value: UInt64) { storage.withLock { $0 = value } }
}

private final class ScriptedHID: TrackpadHIDStreaming, Sendable {
    enum Step: Sendable {
        case report([UInt8], at: UInt64)
        case slotReport(Int, [UInt8], at: UInt64)
        case delayedReport([UInt8], receivedAt: UInt64, processedAt: UInt64)
        case wake(at: UInt64)
        case perform(@Sendable () -> Void)
        case remove
        case stop
    }

    let summaryDescription = "Fake receiver"
    private let clock: ManualUptimeClock
    private let steps: [Step]

    init(clock: ManualUptimeClock, steps: [Step]) {
        self.clock = clock
        self.steps = steps
    }

    func stream(
        shouldContinue: () -> Bool,
        onWake: () throws -> Void,
        onReport: (TrackpadHIDReport) throws -> Void
    ) throws -> TrackpadStreamTermination {
        for step in steps {
            guard shouldContinue() else { return .stopped }
            switch step {
            case let .report(bytes, uptime):
                clock.set(uptime)
                try onReport(TrackpadHIDReport(slot: 0, bytes: bytes, timestampNanoseconds: uptime))
            case let .slotReport(slot, bytes, uptime):
                clock.set(uptime)
                try onReport(TrackpadHIDReport(slot: slot, bytes: bytes, timestampNanoseconds: uptime))
            case let .delayedReport(bytes, receivedAt, processedAt):
                clock.set(processedAt)
                try onReport(TrackpadHIDReport(slot: 0, bytes: bytes, timestampNanoseconds: receivedAt))
            case let .wake(uptime):
                clock.set(uptime)
                try onWake()
            case let .perform(action):
                action()
            case .remove:
                return .deviceRemoved
            case .stop:
                return .stopped
            }
        }
        return .stopped
    }
}

private final class RecordingOutput: TrackpadOutputDispatching, Sendable {
    private struct Storage: ~Copyable {
        var actions: [TrackpadOutputAction] = []
    }

    private let storage = Mutex(Storage())
    private let onAction: @Sendable (TrackpadOutputAction) -> Void

    init(onAction: @escaping @Sendable (TrackpadOutputAction) -> Void = { _ in }) {
        self.onAction = onAction
    }

    var actions: [TrackpadOutputAction] { storage.withLock { $0.actions } }

    func dispatch(_ actions: [TrackpadOutputAction]) throws {
        storage.withLock { $0.actions.append(contentsOf: actions) }
        for action in actions { onAction(action) }
    }
}

private final class EventRecorder: Sendable {
    private let storage = Mutex<[TrackpadSessionEvent]>([])
    private let onEvent: @Sendable (TrackpadSessionEvent) -> Void

    init(onEvent: @escaping @Sendable (TrackpadSessionEvent) -> Void = { _ in }) {
        self.onEvent = onEvent
    }

    var events: [TrackpadSessionEvent] { storage.withLock { $0 } }
    // Existing lifecycle tests assert their original complete event ordering; sensor
    // telemetry is asserted separately by the sensor runtime regressions below.
    var lifecycleEvents: [TrackpadSessionEvent] {
        events.filter { if case .sensorsUpdated = $0 { false } else { true } }
    }

    func record(_ event: TrackpadSessionEvent) {
        storage.withLock { $0.append(event) }
        onEvent(event)
    }
}

private final class TimelineRecorder: Sendable {
    private let storage = Mutex<[String]>([])
    var entries: [String] { storage.withLock { $0 } }
    func append(_ entry: String) { storage.withLock { $0.append(entry) } }
}

private final class StringRecorder: Sendable {
    private let storage = Mutex<[String]>([])
    var values: [String] { storage.withLock { $0 } }
    func append(_ value: String) { storage.withLock { $0.append(value) } }
}

private final class FailingCallOutput: TrackpadOutputDispatching, Sendable {
    private struct State: ~Copyable {
        var callCount = 0
        var failingCalls: Set<Int>
        var attempts: [TrackpadOutputAction] = []
        var committed: [TrackpadOutputAction] = []
    }

    private let state: Mutex<State>

    init(failingCalls: Set<Int>) {
        state = Mutex(State(failingCalls: failingCalls))
    }

    var attempts: [TrackpadOutputAction] { state.withLock { $0.attempts } }
    var committed: [TrackpadOutputAction] { state.withLock { $0.committed } }

    func dispatch(_ actions: [TrackpadOutputAction]) throws {
        for action in actions {
            try state.withLock { state in
                state.callCount += 1
                state.attempts.append(action)
                if state.failingCalls.remove(state.callCount) != nil {
                    throw PaddrError.output("Injected output failure.")
                }
                state.committed.append(action)
            }
        }
    }
}

private final class FailOnceReleaseOutput: TrackpadOutputDispatching, Sendable {
    private struct State: ~Copyable {
        var failedRelease = false
        var attempts: [TrackpadOutputAction] = []
        var committed: [TrackpadOutputAction] = []
    }

    private let state = Mutex(State())
    var attempts: [TrackpadOutputAction] { state.withLock { $0.attempts } }
    var committed: [TrackpadOutputAction] { state.withLock { $0.committed } }

    func dispatch(_ actions: [TrackpadOutputAction]) throws {
        for action in actions {
            try state.withLock { state in
                state.attempts.append(action)
                if action.isReleaseForTesting, !state.failedRelease {
                    state.failedRelease = true
                    throw PaddrError.output("Injected one-time release failure.")
                }
                state.committed.append(action)
            }
        }
    }
}

private final class FailingReleaseOutput: TrackpadOutputDispatching, Sendable {
    private let releaseStorage = Mutex<[TrackpadOutputAction]>([])
    var releaseAttempts: [TrackpadOutputAction] { releaseStorage.withLock { $0 } }

    func dispatch(_ actions: [TrackpadOutputAction]) throws {
        for action in actions where action.isReleaseForTesting {
            releaseStorage.withLock { $0.append(action) }
            throw PaddrError.output("Injected release failure.")
        }
    }
}

private final class RevokingFailingReleaseOutput: TrackpadOutputDispatching, Sendable {
    private struct State: ~Copyable {
        var remainingReleaseFailures: Int
        var attempts: [TrackpadOutputAction] = []
        var committed: [TrackpadOutputAction] = []
    }

    private let state: Mutex<State>
    private let onCommitted: @Sendable (TrackpadOutputAction) -> Void

    init(
        failReleaseCount: Int,
        onCommitted: @escaping @Sendable (TrackpadOutputAction) -> Void = { _ in }
    ) {
        state = Mutex(State(remainingReleaseFailures: failReleaseCount))
        self.onCommitted = onCommitted
    }

    var attempts: [TrackpadOutputAction] { state.withLock { $0.attempts } }
    var committed: [TrackpadOutputAction] { state.withLock { $0.committed } }

    func dispatch(_ actions: [TrackpadOutputAction]) throws {
        for action in actions {
            try state.withLock { state in
                state.attempts.append(action)
                if action.isReleaseForTesting, state.remainingReleaseFailures > 0 {
                    state.remainingReleaseFailures -= 1
                    throw PaddrError.output("Injected release failure.")
                }
                state.committed.append(action)
            }
            onCommitted(action)
        }
    }
}

private func outputReleasedEvents(in events: [TrackpadSessionEvent]) -> [TrackpadSessionEvent] {
    events.filter { event in
        if case .outputReleased = event { return true }
        return false
    }
}

private func neutralReport() -> [UInt8] {
    report(leftTouched: false, rightTouched: false)
}

private func heldLeftReport() -> [UInt8] {
    report(leftTouched: true, rightTouched: false)
}

private func batteryReport(chargeState: UInt8, percentage: UInt8) -> [UInt8] {
    [0x43, chargeState, percentage] + [UInt8](repeating: 0, count: 12)
}

private func unknownReport() -> [UInt8] {
    var bytes = neutralReport()
    bytes[0] = 0x99
    return bytes
}

private func report(
    leftTouched: Bool,
    rightTouched: Bool,
    leftX: Int16 = 0,
    leftY: Int16 = 20_000,
    rightX: Int16 = 0,
    rightY: Int16 = 20_000
) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 54)
    bytes[0] = 0x42
    var buttons: UInt32 = 0
    if leftTouched { buttons |= 0x0200_0000 }
    if rightTouched { buttons |= 0x0020_0000 }
    for offset in 0 ..< 4 {
        bytes[2 + offset] = UInt8(truncatingIfNeeded: buttons >> (offset * 8))
    }
    write(leftX, to: &bytes, at: 18)
    write(leftY, to: &bytes, at: 20)
    write(rightX, to: &bytes, at: 24)
    write(rightY, to: &bytes, at: 26)
    return bytes
}

private func write(_ value: Int16, to bytes: inout [UInt8], at offset: Int) {
    let unsigned = UInt16(bitPattern: value)
    bytes[offset] = UInt8(truncatingIfNeeded: unsigned)
    bytes[offset + 1] = UInt8(truncatingIfNeeded: unsigned >> 8)
}

private extension TrackpadOutputAction {
    var isReleaseForTesting: Bool {
        switch self {
        case let .key(_, isPressed), let .mouseButton(_, isPressed): !isPressed
        case .mouseMove, .scroll: false
        }
    }
}

private func rearReport(_ bits: UInt32, padHeld: Bool = false) -> [UInt8] {
    var bytes = report(leftTouched: padHeld, rightTouched: false)
    for offset in 0 ..< 4 { bytes[2 + offset] |= UInt8(truncatingIfNeeded: bits >> (8 * offset)) }
    return bytes
}

private struct UncheckedBatchHID: TrackpadHIDStreaming {
    let reports: [[UInt8]]
    let summaryDescription = "Unchecked batch fixture"
    func stream(shouldContinue: () -> Bool, onWake: () throws -> Void,
                onReport: (TrackpadHIDReport) throws -> Void) throws -> TrackpadStreamTermination {
        guard shouldContinue() else { return .stopped }
        for bytes in reports { try onReport(.init(slot: 0, bytes: bytes, timestampNanoseconds: 0)) }
        return .stopped
    }
}

private struct TimedBatchHID: TrackpadHIDStreaming {
    let clock: ManualUptimeClock
    let reports: [[UInt8]]
    let onSampleElapsed: @Sendable (UInt64) -> Void
    let summaryDescription = "Timed batch fixture"

    func stream(
        shouldContinue: () -> Bool,
        onWake: () throws -> Void,
        onReport: (TrackpadHIDReport) throws -> Void
    ) throws -> TrackpadStreamTermination {
        for (index, bytes) in reports.enumerated() {
            guard shouldContinue() else { return .stopped }
            let reportTime = UInt64(index) * 4_000_000
            clock.set(reportTime)
            let start = DispatchTime.now().uptimeNanoseconds
            try onReport(.init(slot: 0, bytes: bytes, timestampNanoseconds: reportTime))
            onSampleElapsed(DispatchTime.now().uptimeNanoseconds &- start)
        }
        return .stopped
    }
}

private func sensorRuntimeReport(
    tick: UInt32 = 0, grips: UInt32 = 0, gyroZ: Int16 = 0, gyroY: Int16 = 0, padHeld: Bool = false
) -> [UInt8] {
    var bytes = rearReport(grips, padHeld: padHeld)
    for offset in 0 ..< 4 { bytes[30 + offset] = UInt8(truncatingIfNeeded: tick >> (8 * offset)) }
    write(16_384, to: &bytes, at: 38)
    write(gyroY, to: &bytes, at: 42)
    write(gyroZ, to: &bytes, at: 44)
    return bytes
}
