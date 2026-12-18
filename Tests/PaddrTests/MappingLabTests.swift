@testable import PaddrCore
import Synchronization
import XCTest

final class MappingLabTests: XCTestCase {
    func testMappingLabMatchesTrackpadRuntimeExactlyAcrossModesHandoffsAndSensors() throws {
        var config = PaddrConfiguration.default
        config.left.mode = .dpad
        config.left.zoneLayout = .radialFour
        config.left.dpadDeadzone = 0.25
        config.left.dpadKeys.up = "w"
        config.left.dpadKeys.right = TapBindingCatalog.leftMouseButton
        config.right.mode = .mouse
        config.right.sensitivity = 2.0
        config.right.mouseAccelerationEnabled = false
        config.right.pointerSmoothingEnabled = false
        config.right.tapKey = "space"
        config.rearButtons.l4 = TapBindingCatalog.leftMouseButton
        config.gripTouch.right = "e"

        let timeline: [TritonControllerState] = [
            // Neutral arming report
            makeState(timestamp: 10_000_000),
            // Touch left pad up zone ("w")
            makeState(timestamp: 20_000_000, left: (true, false, 0, 28_000)),
            // Slide to right zone ("mouse-left") and touch right pad for pointer anchor
            makeState(
                timestamp: 30_000_000,
                left: (true, false, 28_000, 0),
                right: (true, false, 0, 0)
            ),
            // Move right pad (dragging!) while handing off mouse-left from left pad to rear L4,
            // and touch right grip ("e")
            makeState(
                timestamp: 40_000_000,
                left: (false, false, 0, 0),
                right: (true, false, 4_200, -2_100),
                rear: TritonRearButtonState(l4: true),
                grips: TritonGripState(leftTouched: false, rightTouched: true)
            ),
            // Second right-pad move after tap stabilization clears -> produces real mouseMove delta while dragging!
            makeState(
                timestamp: 45_000_000,
                left: (false, false, 0, 0),
                right: (true, false, 9_800, -4_900),
                rear: TritonRearButtonState(l4: true),
                grips: TritonGripState(leftTouched: false, rightTouched: true)
            ),
            // Release rear L4, lift right pad (no tap because it moved), release right grip
            makeState(
                timestamp: 50_000_000,
                left: (false, false, 0, 0),
                right: (false, false, 0, 0),
                rear: TritonRearButtonState(),
                grips: TritonGripState()
            ),
            // Quick right-pad tap -> space down + space up
            makeState(timestamp: 60_000_000, right: (true, false, 0, 0)),
            makeState(timestamp: 90_000_000, right: (false, false, 0, 0)),
        ]

        // 1. Run through MappingLabSession
        var lab = MappingLabSession(configuration: config)
        var labActions: [TrackpadOutputAction] = []
        for state in timeline {
            labActions += lab.process(state, at: state.pads.left.timestampNanoseconds)
        }

        // 2. Run the exact same encoded packets through TrackpadRuntime.run
        let runtimeActions = Mutex<[TrackpadOutputAction]>([])
        let reports = timeline.map { state in
            TrackpadHIDReport(
                slot: 0,
                bytes: encodeStateReport(state),
                timestampNanoseconds: state.pads.left.timestampNanoseconds
            )
        }
        let clock = LabClock()
        let hid = ScriptedLabHID(reports: reports, clock: clock)
        let output = RecordingLabOutput { action in
            runtimeActions.withLock { $0.append(action) }
        }
        let stopToken = TrackpadStopToken()
        _ = try TrackpadRuntime.run(
            configuration: config,
            observeOnly: false,
            outputGate: OutputGate(enabled: true),
            stopToken: stopToken,
            dependencies: TrackpadRuntimeDependencies(
                openHID: { hid },
                makeOutput: { output },
                uptimeNanoseconds: { clock.now }
            )
        )

        let recordedRuntime = runtimeActions.withLock { $0 }
        XCTAssertFalse(labActions.isEmpty, "Fixture must exercise real mapped actions")
        XCTAssertEqual(labActions, recordedRuntime, "Live Mapping Lab must match TrackpadRuntime action-for-action")
        XCTAssertTrue(lab.snapshot.isArmed)
        XCTAssertGreaterThan(lab.snapshot.pointer.totalPointerDistance, 0)
        XCTAssertTrue(lab.snapshot.heldOutputs.isEmpty)
    }

    func testMappingLabReportsExactArmingAndLiveBlockers() {
        var config = PaddrConfiguration.default
        config.left.mode = .dpad
        config.left.zoneLayout = .radialFour
        config.left.dpadDeadzone = 0.30
        config.rearButtons.l4 = "f1"
        config.gripTouch.right = "e"
        config.gyro.enabled = true
        config.gyro.activation = .leftGrip

        var lab = MappingLabSession(configuration: config)

        // Held pad + rear + grip block arming and are explicitly diagnosed.
        let blockedActions = lab.process(
            makeState(
                timestamp: 10_000_000,
                left: (true, false, 20_000, 0),
                rear: TritonRearButtonState(l4: true),
                grips: TritonGripState(leftTouched: false, rightTouched: true)
            ),
            at: 10_000_000
        )
        XCTAssertTrue(blockedActions.isEmpty)
        XCTAssertFalse(lab.snapshot.isArmed)
        XCTAssertTrue(lab.snapshot.blockers.contains(.leftPadTouched))
        XCTAssertTrue(lab.snapshot.blockers.contains(.rearButtonHeld(.l4)))
        XCTAssertTrue(lab.snapshot.blockers.contains(.gripHeld(.right)))
        XCTAssertTrue(lab.snapshot.leftPad.isTouched, "Touch lens still tracks finger position while blocked")
        XCTAssertGreaterThan(lab.snapshot.leftPad.normalizedX, 0.5)

        // Neutral report arms the lab and surfaces gyro calibration blocker when motion is present.
        let stationaryMotion = TritonMotionSample(
            angularVelocity: .zero,
            acceleration: SIMD3(0, 9.81, 0),
            sensorTimestamp: .microseconds(1_000),
            timestampNanoseconds: 20_000_000
        )
        _ = lab.process(makeState(timestamp: 20_000_000, motion: stationaryMotion), at: 20_000_000)
        XCTAssertTrue(lab.snapshot.isArmed)
        XCTAssertTrue(lab.snapshot.blockers.contains(.gyroCalibrationNeeded))

        // Touch inside deadzone reports deadzone guidance and sends nothing.
        let deadzoneActions = lab.process(
            makeState(timestamp: 30_000_000, left: (true, false, 1_000, 1_000)),
            at: 30_000_000
        )
        XCTAssertTrue(deadzoneActions.isEmpty)
        XCTAssertTrue(lab.snapshot.leftPad.insideDeadzone)
        XCTAssertTrue(lab.snapshot.blockers.contains(.leftPadInNeutralDeadzone))

        // Calibrate lab gyro while left grip is held -> finishes calibration and requires release/retouch.
        lab.requestGyroCalibration(at: 40_000_000)
        XCTAssertEqual(lab.snapshot.gyroStatus, .calibrating)
        XCTAssertTrue(lab.snapshot.blockers.contains(.gyroCalibrating))

        for index in 0 ..< 60 {
            let t: UInt64 = 40_000_000 + UInt64(index) * 10_000_000
            let sample = TritonMotionSample(
                angularVelocity: .zero,
                acceleration: SIMD3(0, 9.81, 0),
                sensorTimestamp: .microseconds(UInt32(40_000 + index * 10_000)),
                timestampNanoseconds: t
            )
            _ = lab.process(
                makeState(
                    timestamp: t,
                    grips: TritonGripState(leftTouched: true, rightTouched: false),
                    motion: sample
                ),
                at: t
            )
        }
        XCTAssertEqual(lab.snapshot.gyroStatus, .ready)
        XCTAssertTrue(lab.snapshot.blockers.contains(.gyroAwaitingActivationRelease))
    }

    func testLiveControllerReportTapOnlyFiresWhileOutputIsDisabled() throws {
        var config = PaddrConfiguration.default
        config.left.mode = .dpad
        config.left.dpadKeys.up = "w"

        let gate = OutputGate(enabled: false)
        let tap = LiveControllerReportTap()
        let tappedTimestamps = Mutex<[UInt64]>([])
        tap.setHandler { state, _ in
            tappedTimestamps.withLock { $0.append(state.pads.left.timestampNanoseconds) }
        }

        let r1 = makeState(timestamp: 10_000_000, left: (true, false, 0, 28_000))
        let r2 = makeState(timestamp: 20_000_000)
        let r3 = makeState(timestamp: 30_000_000, left: (true, false, 0, 28_000))
        let r4 = makeState(timestamp: 40_000_000)

        let clock = LabClock()
        let emitted = Mutex<[TrackpadOutputAction]>([])
        let hid = GatedLabHID(
            steps: [
                (encodeStateReport(r1), 10_000_000, {}),
                (encodeStateReport(r2), 20_000_000, { _ = gate.setEnabled(true) }),
                (encodeStateReport(r3), 30_000_000, {}),
                (encodeStateReport(r4), 40_000_000, { _ = gate.setEnabled(false) }),
            ],
            clock: clock
        )
        let output = RecordingLabOutput { action in
            emitted.withLock { $0.append(action) }
        }
        _ = try TrackpadRuntime.run(
            configuration: config,
            observeOnly: false,
            outputGate: gate,
            stopToken: TrackpadStopToken(),
            dependencies: TrackpadRuntimeDependencies(
                openHID: { hid },
                makeOutput: { output },
                uptimeNanoseconds: { clock.now }
            ),
            reportTap: tap
        )

        let receivedByTap = tappedTimestamps.withLock { $0 }
        XCTAssertEqual(receivedByTap, [10_000_000, 40_000_000],
                       "Report tap receives reports only while OutputGate is disabled")
        XCTAssertTrue(emitted.withLock { $0 }.contains {
            if case let .key(key, isPressed: true) = $0 { return key.name == "w" }
            return false
        }, "Real runtime output still emits normally while OutputGate is enabled")
    }

    func testMappingLabHotReloadsDraftAndHandlesInvalidConfiguration() {
        var config = PaddrConfiguration.default
        config.left.mode = .dpad
        config.left.zoneLayout = .gridNine
        config.left.gridKeys.center = "k"

        var lab = MappingLabSession(configuration: config)
        _ = lab.process(makeState(timestamp: 10_000_000), at: 10_000_000)
        let actions = lab.process(
            makeState(timestamp: 20_000_000, left: (true, false, 0, 0)),
            at: 20_000_000
        )
        XCTAssertEqual(actions.map(\.description), ["key k down"])
        XCTAssertEqual(lab.snapshot.leftPad.wouldBeBinding, "k")

        var invalid = config
        invalid.left.sensitivity = 999
        lab.updateConfiguration(invalid)
        XCTAssertFalse(lab.snapshot.isArmed)
        XCTAssertTrue(lab.snapshot.blockers.contains {
            if case .invalidConfiguration = $0 { return true }
            return false
        })

        var recovered = config
        recovered.left.gridKeys.center = "m"
        lab.updateConfiguration(recovered)
        _ = lab.process(makeState(timestamp: 30_000_000), at: 30_000_000)
        let afterReload = lab.process(
            makeState(timestamp: 40_000_000, left: (true, false, 0, 0)),
            at: 40_000_000
        )
        XCTAssertEqual(afterReload.map(\.description), ["key m down"])
        XCTAssertEqual(lab.snapshot.leftPad.wouldBeBinding, "m")
    }

    func testMappingLabExpiresStaleGripsGyroBlockersAndDistinguishesDecoupledCenterTap() {
        var config = PaddrConfiguration.default
        config.left.mode = .mouse
        config.left.mouseDeadzone = 0.35
        config.left.centerTapTrackingMode = .decoupled
        config.gripTouch.left = "e"
        config.gyro.enabled = true
        config.gyro.activation = .rightGrip

        var lab = MappingLabSession(configuration: config)
        let motion = TritonMotionSample(
            angularVelocity: .zero,
            acceleration: SIMD3(0, 9.81, 0),
            sensorTimestamp: .microseconds(10_000),
            timestampNanoseconds: 10_000_000
        )
        _ = lab.process(makeState(timestamp: 10_000_000, motion: motion), at: 10_000_000)
        XCTAssertTrue(lab.snapshot.isArmed)
        XCTAssertTrue(lab.snapshot.blockers.contains(.gyroCalibrationNeeded))

        // Touch inside decoupled mouse center circle: center tap zone, NOT neutral deadzone!
        _ = lab.process(
            makeState(
                timestamp: 20_000_000,
                left: (true, false, 1_000, 1_000),
                grips: TritonGripState(leftTouched: true, rightTouched: false)
            ),
            at: 20_000_000
        )
        XCTAssertFalse(lab.snapshot.leftPad.insideDeadzone, "Decoupled pointer tracks inside center circle")
        XCTAssertTrue(lab.snapshot.leftPad.insideCenterTapZone)
        XCTAssertEqual(lab.snapshot.heldOutputs, ["e"])

        // 200ms gap arrives with queued stale report (50ms) at now = 250ms:
        // pre-observation expiry must release the held grip and update gyro blocker to unavailable.
        _ = lab.process(
            makeState(
                timestamp: 50_000_000,
                grips: TritonGripState(leftTouched: true, rightTouched: false)
            ),
            at: 250_000_000
        )
        XCTAssertTrue(lab.snapshot.heldOutputs.isEmpty, "Stale grip must release instead of staying stuck")
        XCTAssertEqual(lab.snapshot.gyroStatus, .unavailable)
        XCTAssertTrue(lab.snapshot.blockers.contains(.gyroMotionUnavailable))
        XCTAssertFalse(lab.snapshot.blockers.contains(.gyroCalibrationNeeded))

        // Report older than 1s resets and disarms the lab session (matching TrackpadRuntime).
        _ = lab.process(makeState(timestamp: 100_000_000), at: 1_200_000_000)
        XCTAssertFalse(lab.snapshot.isArmed)
    }

    func testMappingLabMatchesTrackpadRuntimeAcrossDelayedStateStaleDeadline() throws {
        var config = PaddrConfiguration.default
        config.left.mode = .dpad
        config.left.dpadKeys.up = "space"

        // Case A: neutral at 0, keepalive at 800 ms, delayed held state stamped 999 ms processed at 1020 ms.
        // Both TrackpadRuntime and MappingLabSession must expire/disarm and emit zero output.
        do {
            let neutral = makeState(timestamp: 0)
            let held = makeState(timestamp: 999_000_000, left: (true, false, 0, 28_000))
            let clock = LabClock()
            let output = RecordingLabOutput()
            let hid = DelayedLabHID(
                steps: [
                    (encodeStateReport(neutral), 0, 0),
                    ([0x46, 2], 800_000_000, 800_000_000),
                    (encodeStateReport(held), 999_000_000, 1_020_000_000),
                ],
                clock: clock
            )
            _ = try TrackpadRuntime.run(
                configuration: config,
                observeOnly: false,
                outputGate: OutputGate(enabled: true),
                stopToken: TrackpadStopToken(),
                dependencies: TrackpadRuntimeDependencies(
                    openHID: { hid },
                    makeOutput: { output },
                    uptimeNanoseconds: { clock.now }
                )
            )

            var lab = MappingLabSession(configuration: config)
            let labActions = lab.process(neutral, at: 0) + lab.process(held, at: 1_020_000_000)

            XCTAssertEqual(output.actions, [])
            XCTAssertEqual(labActions, [])
            XCTAssertFalse(lab.snapshot.isArmed)
        }

        // Case B: freshly drained back-to-back reports inside the 1 s freshness window stay armed in both.
        do {
            let neutral = makeState(timestamp: 0)
            let held = makeState(timestamp: 1, left: (true, false, 0, 28_000))
            let release = makeState(timestamp: 2)
            let clock = LabClock()
            let output = RecordingLabOutput()
            let hid = DelayedLabHID(
                steps: [
                    (encodeStateReport(neutral), 0, 999_999_999),
                    (encodeStateReport(held), 1, 1_000_000_000),
                    (encodeStateReport(release), 2, 1_000_000_001),
                ],
                clock: clock
            )
            _ = try TrackpadRuntime.run(
                configuration: config,
                observeOnly: false,
                outputGate: OutputGate(enabled: true),
                stopToken: TrackpadStopToken(),
                dependencies: TrackpadRuntimeDependencies(
                    openHID: { hid },
                    makeOutput: { output },
                    uptimeNanoseconds: { clock.now }
                )
            )

            var lab = MappingLabSession(configuration: config)
            let labActions = lab.process(neutral, at: 999_999_999)
                + lab.process(held, at: 1_000_000_000)
                + lab.process(release, at: 1_000_000_001)

            XCTAssertEqual(labActions, output.actions)
            XCTAssertEqual(labActions.map(\.description), ["key space down", "key space up"])
            XCTAssertTrue(lab.snapshot.isArmed)
        }
    }

    private func makeState(
        timestamp: UInt64,
        left: (Bool, Bool, Int16, Int16) = (false, false, 0, 0),
        right: (Bool, Bool, Int16, Int16) = (false, false, 0, 0),
        rear: TritonRearButtonState = TritonRearButtonState(),
        grips: TritonGripState = TritonGripState(),
        motion: TritonMotionSample? = nil
    ) -> TritonControllerState {
        TritonControllerState(
            pads: TrackpadPair(
                left: TrackpadSample(
                    isTouched: left.0,
                    isClicked: left.1,
                    x: left.2,
                    y: left.3,
                    pressure: 0,
                    timestampNanoseconds: timestamp
                ),
                right: TrackpadSample(
                    isTouched: right.0,
                    isClicked: right.1,
                    x: right.2,
                    y: right.3,
                    pressure: 0,
                    timestampNanoseconds: timestamp
                )
            ),
            rearButtons: rear,
            grips: grips,
            motion: motion
        )
    }

    private func encodeStateReport(_ state: TritonControllerState) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 46)
        bytes[0] = 0x45
        var buttons: UInt32 = 0
        if state.pads.left.isTouched { buttons |= 0x0200_0000 }
        if state.pads.right.isTouched { buttons |= 0x0020_0000 }
        if state.pads.left.isClicked { buttons |= 0x0400_0000 }
        if state.pads.right.isClicked { buttons |= 0x0040_0000 }
        if state.rearButtons.l4 { buttons |= 0x0002_0000 }
        if state.rearButtons.l5 { buttons |= 0x0004_0000 }
        if state.rearButtons.r4 { buttons |= 0x0000_0080 }
        if state.rearButtons.r5 { buttons |= 0x0000_0100 }
        if state.grips.leftTouched { buttons |= 0x2000_0000 }
        if state.grips.rightTouched { buttons |= 0x1000_0000 }
        bytes[2] = UInt8(truncatingIfNeeded: buttons)
        bytes[3] = UInt8(truncatingIfNeeded: buttons >> 8)
        bytes[4] = UInt8(truncatingIfNeeded: buttons >> 16)
        bytes[5] = UInt8(truncatingIfNeeded: buttons >> 24)

        func writeInt16(_ value: Int16, at offset: Int) {
            let bits = UInt16(bitPattern: value)
            bytes[offset] = UInt8(truncatingIfNeeded: bits)
            bytes[offset + 1] = UInt8(truncatingIfNeeded: bits >> 8)
        }
        writeInt16(state.pads.left.x, at: 18)
        writeInt16(state.pads.left.y, at: 20)
        writeInt16(state.pads.right.x, at: 24)
        writeInt16(state.pads.right.y, at: 26)
        return bytes
    }
}

private final class LabClock: Sendable {
    private let value = Mutex<UInt64>(0)

    var now: UInt64 {
        get { value.withLock { $0 } }
        set { value.withLock { $0 = newValue } }
    }
}

private final class ScriptedLabHID: TrackpadHIDStreaming, Sendable {
    let summaryDescription = "Fake Lab Puck"
    private let reports: [TrackpadHIDReport]
    private let clock: LabClock

    init(reports: [TrackpadHIDReport], clock: LabClock) {
        self.reports = reports
        self.clock = clock
    }

    func stream(
        shouldContinue: () -> Bool,
        onWake: () throws -> Void,
        onReport: (TrackpadHIDReport) throws -> Void
    ) throws -> TrackpadStreamTermination {
        for report in reports {
            guard shouldContinue() else { break }
            clock.now = report.timestampNanoseconds
            try onWake()
            try onReport(report)
        }
        return .stopped
    }
}

private final class GatedLabHID: TrackpadHIDStreaming, Sendable {
    let summaryDescription = "Fake Gated Lab Puck"
    private let steps: [([UInt8], UInt64, @Sendable () -> Void)]
    private let clock: LabClock

    init(steps: [([UInt8], UInt64, @Sendable () -> Void)], clock: LabClock) {
        self.steps = steps
        self.clock = clock
    }

    func stream(
        shouldContinue: () -> Bool,
        onWake: () throws -> Void,
        onReport: (TrackpadHIDReport) throws -> Void
    ) throws -> TrackpadStreamTermination {
        for (bytes, timestamp, beforeReport) in steps {
            guard shouldContinue() else { break }
            clock.now = timestamp
            beforeReport()
            try onWake()
            try onReport(TrackpadHIDReport(slot: 0, bytes: bytes, timestampNanoseconds: timestamp))
        }
        return .stopped
    }
}

private final class DelayedLabHID: TrackpadHIDStreaming, Sendable {
    let summaryDescription = "Delayed Lab Puck"
    private let steps: [([UInt8], UInt64, UInt64)]
    private let clock: LabClock

    init(steps: [([UInt8], UInt64, UInt64)], clock: LabClock) {
        self.steps = steps
        self.clock = clock
    }

    func stream(
        shouldContinue: () -> Bool,
        onWake: () throws -> Void,
        onReport: (TrackpadHIDReport) throws -> Void
    ) throws -> TrackpadStreamTermination {
        for (bytes, receivedAt, processedAt) in steps {
            guard shouldContinue() else { break }
            clock.now = processedAt
            try onReport(TrackpadHIDReport(slot: 0, bytes: bytes, timestampNanoseconds: receivedAt))
        }
        return .stopped
    }
}

private final class RecordingLabOutput: TrackpadOutputDispatching, Sendable {
    private let recorded = Mutex<[TrackpadOutputAction]>([])
    private let onAction: @Sendable (TrackpadOutputAction) -> Void

    init(onAction: @escaping @Sendable (TrackpadOutputAction) -> Void = { _ in }) {
        self.onAction = onAction
    }

    var actions: [TrackpadOutputAction] {
        recorded.withLock { $0 }
    }

    func dispatch(_ actions: [TrackpadOutputAction]) throws {
        recorded.withLock { $0.append(contentsOf: actions) }
        for action in actions {
            onAction(action)
        }
    }
}
