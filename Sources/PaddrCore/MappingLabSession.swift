import Foundation
import Synchronization

/// Thread-safe passive report observer attached to the existing runtime worker so
/// Live Mapping Lab receives parsed controller reports while output is off without
/// opening a second HID device or adding lock overhead while output is enabled.
public final class LiveControllerReportTap: Sendable {
    public typealias Handler = @Sendable (_ state: TritonControllerState, _ receivedAtUptime: UInt64) -> Void
    private let handler = Mutex<Handler?>(nil)

    public init() {}

    public func setHandler(_ next: Handler?) {
        handler.withLock { $0 = next }
    }

    public func emit(_ state: TritonControllerState, at uptimeNanoseconds: UInt64) {
        let active = handler.withLock { $0 }
        active?(state, uptimeNanoseconds)
    }
}

/// Explains why output would wait to arm or why a control is currently suppressed.
public enum MappingLabBlocker: Equatable, Hashable, Sendable {
    case invalidConfiguration(String)
    case leftPadTouched
    case rightPadTouched
    case rearButtonHeld(RearButton)
    case gripHeld(PadSide)
    case leftPadInNeutralDeadzone
    case rightPadInNeutralDeadzone
    case gyroMotionUnavailable
    case gyroCalibrationNeeded
    case gyroCalibrating
    case gyroAwaitingActivationRelease

    /// True when the blocker prevents Paddr's neutral safety gate from arming.
    public var blocksArming: Bool {
        switch self {
        case .invalidConfiguration, .leftPadTouched, .rightPadTouched, .rearButtonHeld, .gripHeld:
            true
        case .leftPadInNeutralDeadzone, .rightPadInNeutralDeadzone,
             .gyroMotionUnavailable, .gyroCalibrationNeeded, .gyroCalibrating,
             .gyroAwaitingActivationRelease:
            false
        }
    }
}

public struct MappingLabPadState: Equatable, Sendable {
    public let side: PadSide
    public let mode: PadMode
    public let isTouched: Bool
    public let isClicked: Bool
    /// Normalized horizontal pad coordinate in `[-1, 1]` (+X right).
    public let normalizedX: Double
    /// Normalized vertical pad coordinate in `[-1, 1]` (+Y up).
    public let normalizedY: Double
    public let insideDeadzone: Bool
    public let insideCenterTapZone: Bool
    public let activeZones: Set<ButtonZone>
    public let wouldBeBinding: String?

    public init(
        side: PadSide,
        mode: PadMode,
        isTouched: Bool = false,
        isClicked: Bool = false,
        normalizedX: Double = 0,
        normalizedY: Double = 0,
        insideDeadzone: Bool = false,
        insideCenterTapZone: Bool = false,
        activeZones: Set<ButtonZone> = [],
        wouldBeBinding: String? = nil
    ) {
        self.side = side
        self.mode = mode
        self.isTouched = isTouched
        self.isClicked = isClicked
        self.normalizedX = normalizedX
        self.normalizedY = normalizedY
        self.insideDeadzone = insideDeadzone
        self.insideCenterTapZone = insideCenterTapZone
        self.activeZones = activeZones
        self.wouldBeBinding = wouldBeBinding
    }
}

public struct MappingLabPointerState: Equatable, Sendable {
    public static let cursorHalfWidth: Double = 120
    public static let cursorHalfHeight: Double = 70

    public var cursorX: Double
    public var cursorY: Double
    public var scrollOffsetX: Double
    public var scrollOffsetY: Double
    public var isDragging: Bool
    public var totalPointerDistance: Double

    public init(
        cursorX: Double = 0,
        cursorY: Double = 0,
        scrollOffsetX: Double = 0,
        scrollOffsetY: Double = 0,
        isDragging: Bool = false,
        totalPointerDistance: Double = 0
    ) {
        self.cursorX = cursorX
        self.cursorY = cursorY
        self.scrollOffsetX = scrollOffsetX
        self.scrollOffsetY = scrollOffsetY
        self.isDragging = isDragging
        self.totalPointerDistance = totalPointerDistance
    }
}

public struct MappingLabRecordedAction: Identifiable, Equatable, Sendable {
    public let id: UInt64
    public let action: TrackpadOutputAction

    public init(id: UInt64, action: TrackpadOutputAction) {
        self.id = id
        self.action = action
    }

    public var description: String { action.description }
}

public struct MappingLabSnapshot: Equatable, Sendable {
    public var isArmed: Bool
    public var reportCount: Int
    public var actionCount: Int
    public var leftPad: MappingLabPadState
    public var rightPad: MappingLabPadState
    public var pressedRearButtons: Set<RearButton>
    public var grips: TritonGripState
    public var motionAvailable: Bool
    public var gyroStatus: GyroStatus
    public var heldOutputs: [String]
    public var pointer: MappingLabPointerState
    public var blockers: [MappingLabBlocker]
    public var recentActions: [MappingLabRecordedAction]

    public init(
        configuration: PaddrConfiguration,
        isArmed: Bool = false,
        reportCount: Int = 0,
        actionCount: Int = 0,
        leftPad: MappingLabPadState? = nil,
        rightPad: MappingLabPadState? = nil,
        pressedRearButtons: Set<RearButton> = [],
        grips: TritonGripState = TritonGripState(),
        motionAvailable: Bool = false,
        gyroStatus: GyroStatus? = nil,
        heldOutputs: [String] = [],
        pointer: MappingLabPointerState = MappingLabPointerState(),
        blockers: [MappingLabBlocker] = [],
        recentActions: [MappingLabRecordedAction] = []
    ) {
        self.isArmed = isArmed
        self.reportCount = reportCount
        self.actionCount = actionCount
        self.leftPad = leftPad ?? MappingLabPadState(side: .left, mode: configuration.left.mode)
        self.rightPad = rightPad ?? MappingLabPadState(side: .right, mode: configuration.right.mode)
        self.pressedRearButtons = pressedRearButtons
        self.grips = grips
        self.motionAvailable = motionAvailable
        self.gyroStatus = gyroStatus ?? (configuration.gyro.enabled ? .unavailable : .off)
        self.heldOutputs = heldOutputs
        self.pointer = pointer
        self.blockers = blockers
        self.recentActions = recentActions
    }
}

/// Pure, in-memory mapping simulator that reuses the exact `ControllerEpoch` pipeline
/// (`PadMapper`, `RearButtonMapper`, `GripTouchMapper`, `GyroMapper`, and `OutputArbiter`)
/// without emitting any macOS CGEvents, touching profiles on disk, or opening HID devices.
public struct MappingLabSession: Sendable {
    public static let maxRecentActions = 16

    public private(set) var configuration: PaddrConfiguration
    public private(set) var snapshot: MappingLabSnapshot

    private let gyroCalibrationMode: GyroCalibrationMode
    private var validatedConfiguration: PaddrConfiguration?
    private var configurationError: String?
    private var epoch: ControllerEpoch?
    private var sensorObservation = ControllerSensorObservation()
    private var lastStateReportUptime: UInt64?
    private var lastStateProcessedUptime: UInt64?
    private var nextActionID: UInt64 = 1

    public init(
        configuration: PaddrConfiguration,
        gyroCalibrationMode: GyroCalibrationMode = .onRequest
    ) {
        self.configuration = configuration
        self.gyroCalibrationMode = gyroCalibrationMode
        snapshot = MappingLabSnapshot(configuration: configuration)
        rebuildEpoch(for: configuration)
    }

    public mutating func updateConfiguration(_ next: PaddrConfiguration) {
        configuration = next
        rebuildEpoch(for: next)
    }

    public mutating func resetTarget() {
        snapshot.pointer = MappingLabPointerState(isDragging: snapshot.pointer.isDragging)
        snapshot.recentActions = []
    }

    public mutating func resetSession() {
        sensorObservation = ControllerSensorObservation()
        lastStateReportUptime = nil
        lastStateProcessedUptime = nil
        rebuildEpoch(for: configuration)
    }

    public mutating func requestGyroCalibration(at now: UInt64) {
        guard var currentEpoch = epoch, currentEpoch.isArmed else { return }
        let freshMotion = SensorFreshness.isFresh(sensorObservation.lastMotionUptime, at: now)
        currentEpoch.gyroMapper.beginCalibration(at: now, motionAvailable: freshMotion)
        epoch = currentEpoch
        snapshot.gyroStatus = currentEpoch.gyroMapper.status
        snapshot.blockers = computeLiveBlockers(
            epoch: currentEpoch,
            leftPad: snapshot.leftPad,
            rightPad: snapshot.rightPad
        )
    }

    public mutating func expire(at now: UInt64) {
        expireSensors(at: now)
        if let lastState = lastStateReportUptime,
           now >= lastState,
           now - lastState >= TrackpadRuntime.controllerLossDeadlineNanoseconds {
            resetSession()
        }
    }

    @discardableResult
    public mutating func process(
        _ state: TritonControllerState,
        at now: UInt64
    ) -> [TrackpadOutputAction] {
        let timestamp = state.pads.left.timestampNanoseconds
        expireSensors(at: now)
        guard now >= timestamp,
              now - timestamp < TrackpadRuntime.controllerLossDeadlineNanoseconds else {
            resetSession()
            return []
        }

        let timestampExpired = lastStateReportUptime.map { lastState in
            timestamp >= lastState
                && timestamp - lastState >= TrackpadRuntime.controllerLossDeadlineNanoseconds
        } ?? false
        let processingExpired = lastStateProcessedUptime.map { lastProcessed in
            now >= lastProcessed
                && now - lastProcessed >= TrackpadRuntime.controllerLossDeadlineNanoseconds
        } ?? false
        if timestampExpired || processingExpired {
            resetSession()
        }
        lastStateReportUptime = timestamp
        lastStateProcessedUptime = now
        snapshot.reportCount += 1

        sensorObservation.observe(state, at: now)
        expireSensors(at: now)
        snapshot.grips = sensorObservation.grips ?? TritonGripState()
        snapshot.motionAvailable = sensorObservation.motionAvailable
        snapshot.pressedRearButtons = Set(RearButton.allCases.filter { state.rearButtons.isPressed($0) })

        guard let validated = validatedConfiguration, var currentEpoch = epoch else {
            let error = configurationError ?? "Invalid draft configuration."
            snapshot.isArmed = false
            snapshot.blockers = [.invalidConfiguration(error)]
            snapshot.leftPad = padSnapshot(side: .left, sample: state.pads.left, config: configuration.left, activeZones: [])
            snapshot.rightPad = padSnapshot(side: .right, sample: state.pads.right, config: configuration.right, activeZones: [])
            return []
        }

        if !currentEpoch.isArmed {
            let gripsFresh = validated.gripTouch == .unassigned
                || SensorFreshness.isFresh(timestamp, at: now)
            let armed: Bool
            do {
                armed = try currentEpoch.armIfNeutral(state: state, at: now, gripsFresh: gripsFresh)
            } catch {
                snapshot.blockers = [.invalidConfiguration(String(describing: error))]
                return []
            }
            epoch = currentEpoch
            snapshot.isArmed = currentEpoch.isArmed
            snapshot.gyroStatus = currentEpoch.gyroMapper.status
            snapshot.leftPad = padSnapshot(
                side: .left,
                sample: state.pads.left,
                config: validated.left,
                activeZones: currentEpoch.leftMapper.currentActiveZones
            )
            snapshot.rightPad = padSnapshot(
                side: .right,
                sample: state.pads.right,
                config: validated.right,
                activeZones: currentEpoch.rightMapper.currentActiveZones
            )
            if armed {
                snapshot.blockers = computeLiveBlockers(
                    epoch: currentEpoch,
                    leftPad: snapshot.leftPad,
                    rightPad: snapshot.rightPad
                )
            } else {
                snapshot.blockers = computeArmingBlockers(
                    state: state,
                    configuration: validated,
                    gripsFresh: gripsFresh
                )
            }
            return []
        }

        let acceptGrips = SensorFreshness.isFresh(timestamp, at: now)
            && (sensorObservation.lastGripUptime.map { timestamp >= $0 } ?? true)
        let actions: [TrackpadOutputAction]
        do {
            actions = try currentEpoch.processFrame(
                state: state,
                at: now,
                acceptGrips: acceptGrips
            )
        } catch {
            snapshot.blockers = [.invalidConfiguration(String(describing: error))]
            return []
        }

        epoch = currentEpoch
        snapshot.isArmed = true
        snapshot.gyroStatus = currentEpoch.gyroMapper.status
        snapshot.leftPad = padSnapshot(
            side: .left,
            sample: state.pads.left,
            config: validated.left,
            activeZones: currentEpoch.leftMapper.currentActiveZones
        )
        snapshot.rightPad = padSnapshot(
            side: .right,
            sample: state.pads.right,
            config: validated.right,
            activeZones: currentEpoch.rightMapper.currentActiveZones
        )
        recordActions(actions, arbiter: currentEpoch.arbiter)
        snapshot.blockers = computeLiveBlockers(
            epoch: currentEpoch,
            leftPad: snapshot.leftPad,
            rightPad: snapshot.rightPad
        )
        return actions
    }

    private mutating func expireSensors(at now: UInt64) {
        sensorObservation.expire(at: now)
        snapshot.motionAvailable = sensorObservation.motionAvailable
        if sensorObservation.grips == nil {
            snapshot.grips = TritonGripState()
        }
        if var currentEpoch = epoch {
            if sensorObservation.grips == nil {
                var releases: [TrackpadOutputAction] = []
                for (source, action) in currentEpoch.gripMapper.releaseAndReset() {
                    releases += currentEpoch.arbiter.process([action], from: source)
                }
                recordActions(releases, arbiter: currentEpoch.arbiter)
            }
            currentEpoch.gyroMapper.expire(at: now)
            epoch = currentEpoch
            snapshot.gyroStatus = currentEpoch.gyroMapper.status
            if currentEpoch.isArmed {
                snapshot.blockers = computeLiveBlockers(
                    epoch: currentEpoch,
                    leftPad: snapshot.leftPad,
                    rightPad: snapshot.rightPad
                )
            }
        }
    }

    private mutating func rebuildEpoch(for nextConfiguration: PaddrConfiguration) {
        let preservedPointer = MappingLabPointerState(
            cursorX: snapshot.pointer.cursorX,
            cursorY: snapshot.pointer.cursorY,
            scrollOffsetX: snapshot.pointer.scrollOffsetX,
            scrollOffsetY: snapshot.pointer.scrollOffsetY,
            isDragging: false,
            totalPointerDistance: snapshot.pointer.totalPointerDistance
        )
        do {
            let validated = try nextConfiguration.validated()
            let nextEpoch = try ControllerEpoch(
                configuration: validated,
                gyroCalibrationMode: gyroCalibrationMode
            )
            validatedConfiguration = validated
            configurationError = nil
            epoch = nextEpoch
            snapshot = MappingLabSnapshot(
                configuration: validated,
                pointer: preservedPointer
            )
        } catch {
            validatedConfiguration = nil
            configurationError = String(describing: error)
            epoch = nil
            snapshot = MappingLabSnapshot(
                configuration: nextConfiguration,
                pointer: preservedPointer,
                blockers: [.invalidConfiguration(String(describing: error))]
            )
        }
    }

    private mutating func recordActions(_ actions: [TrackpadOutputAction], arbiter: OutputArbiter) {
        for action in actions {
            snapshot.actionCount += 1
            switch action {
            case let .mouseMove(dx, dy):
                snapshot.pointer.cursorX = min(
                    max(snapshot.pointer.cursorX + dx, -MappingLabPointerState.cursorHalfWidth),
                    MappingLabPointerState.cursorHalfWidth
                )
                snapshot.pointer.cursorY = min(
                    max(snapshot.pointer.cursorY + dy, -MappingLabPointerState.cursorHalfHeight),
                    MappingLabPointerState.cursorHalfHeight
                )
                snapshot.pointer.totalPointerDistance += hypot(dx, dy)
            case let .scroll(dx, dy):
                snapshot.pointer.scrollOffsetX += dx
                snapshot.pointer.scrollOffsetY += dy
            case .key, .mouseButton:
                break
            }
            snapshot.recentActions.append(MappingLabRecordedAction(id: nextActionID, action: action))
            nextActionID &+= 1
        }
        if snapshot.recentActions.count > Self.maxRecentActions {
            snapshot.recentActions.removeFirst(snapshot.recentActions.count - Self.maxRecentActions)
        }

        let held = arbiter.heldOutputs
        snapshot.heldOutputs = held.map(Self.displayName(for:))
        snapshot.pointer.isDragging = held.contains { output in
            if case .mouseButton = output { return true }
            return false
        }
    }

    private func padSnapshot(
        side: PadSide,
        sample: TrackpadSample,
        config: PadConfiguration,
        activeZones: Set<ButtonZone>
    ) -> MappingLabPadState {
        let normalizedX = min(max(Double(sample.x) / 32_768.0, -1), 1)
        let normalizedY = min(max(Double(sample.y) / 32_768.0, -1), 1)
        let insideCenterTapZone = sample.isTouched
            && config.mode == .mouse
            && config.mouseDeadzone > 0
            && PadMapper.isInsideMouseDeadzone(sample, deadzone: config.mouseDeadzone)
        let insideDeadzone: Bool
        switch config.mode {
        case .disabled, .scroll:
            insideDeadzone = false
        case .mouse:
            insideDeadzone = config.centerTapTrackingMode == .coupled && insideCenterTapZone
        case .dpad:
            insideDeadzone = sample.isTouched
                && PadMapper.activeButtonZones(
                    x: sample.x,
                    y: sample.y,
                    deadzone: config.dpadDeadzone,
                    layout: config.zoneLayout
                ).isEmpty
        }

        let wouldBeBinding: String?
        if config.mode == .dpad,
           let activeZone = activeZones.sorted(by: { $0.rawValue < $1.rawValue }).first {
            let mapper = PadMapper(side: side, configuration: config)
            wouldBeBinding = mapper.binding(for: activeZone)
        } else {
            wouldBeBinding = nil
        }

        return MappingLabPadState(
            side: side,
            mode: config.mode,
            isTouched: sample.isTouched,
            isClicked: sample.isClicked,
            normalizedX: normalizedX,
            normalizedY: normalizedY,
            insideDeadzone: insideDeadzone,
            insideCenterTapZone: insideCenterTapZone,
            activeZones: activeZones,
            wouldBeBinding: wouldBeBinding
        )
    }

    private func computeArmingBlockers(
        state: TritonControllerState,
        configuration: PaddrConfiguration,
        gripsFresh: Bool
    ) -> [MappingLabBlocker] {
        var blockers: [MappingLabBlocker] = []
        if state.pads.left.isTouched || state.pads.left.isClicked {
            blockers.append(.leftPadTouched)
        }
        if state.pads.right.isTouched || state.pads.right.isClicked {
            blockers.append(.rightPadTouched)
        }
        for button in RearButton.allCases where configuration.rearButtons[button] != nil {
            if state.rearButtons.isPressed(button) {
                blockers.append(.rearButtonHeld(button))
            }
        }
        if configuration.gripTouch.left != nil, state.grips.leftTouched || !gripsFresh {
            blockers.append(.gripHeld(.left))
        }
        if configuration.gripTouch.right != nil, state.grips.rightTouched || !gripsFresh {
            blockers.append(.gripHeld(.right))
        }
        return blockers
    }

    private func computeLiveBlockers(
        epoch: ControllerEpoch,
        leftPad: MappingLabPadState,
        rightPad: MappingLabPadState
    ) -> [MappingLabBlocker] {
        var blockers: [MappingLabBlocker] = []
        if leftPad.insideDeadzone,
           leftPad.mode == .dpad || (leftPad.mode == .mouse && configuration.left.centerTapTrackingMode == .coupled) {
            blockers.append(.leftPadInNeutralDeadzone)
        }
        if rightPad.insideDeadzone,
           rightPad.mode == .dpad || (rightPad.mode == .mouse && configuration.right.centerTapTrackingMode == .coupled) {
            blockers.append(.rightPadInNeutralDeadzone)
        }
        if configuration.gyro.enabled {
            switch epoch.gyroMapper.status {
            case .unavailable:
                blockers.append(.gyroMotionUnavailable)
            case .calibrationNeeded:
                blockers.append(.gyroCalibrationNeeded)
            case .calibrating:
                blockers.append(.gyroCalibrating)
            case .ready where epoch.gyroMapper.isWaitingForActivationRelease:
                blockers.append(.gyroAwaitingActivationRelease)
            case .off, .ready, .active:
                break
            }
        }
        return blockers
    }

    private static func displayName(for output: HeldOutput) -> String {
        switch output {
        case let .key(key):
            key.name
        case let .mouseButton(button):
            button == .left ? TapBindingCatalog.leftMouseButton : TapBindingCatalog.rightMouseButton
        }
    }
}
