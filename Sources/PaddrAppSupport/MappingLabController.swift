import Dispatch
import Foundation
import Observation
import PaddrCore
import Synchronization

/// Drives the Live Mapping Lab while real macOS output is off.
///
/// Incoming controller reports are processed in-memory through `MappingLabSession`
/// (reusing the exact `ControllerEpoch` mapping pipeline) on the passive report tap
/// thread, then coalesced to at most ~60 Hz onto `@MainActor` while the lab is open
/// and 0 Hz while closed. It never enables `OutputGate`, writes profiles, opens HID
/// devices, or posts CGEvents.
@MainActor
@Observable
public final class MappingLabController {
    public static let defaultPublishIntervalNanoseconds: UInt64 = 16_000_000

    public private(set) var isPresented = false
    public private(set) var isActive = false
    public private(set) var isControllerConnected = false
    public private(set) var isInputMonitoringGranted = true
    public private(set) var draftConfiguration: PaddrConfiguration
    public private(set) var snapshot: MappingLabSnapshot
    public private(set) var publishedUpdateCount = 0

    @ObservationIgnored private let reportTap: LiveControllerReportTap?
    @ObservationIgnored private let worker: LabWorker
    @ObservationIgnored private let uptimeNanoseconds: @Sendable () -> UInt64
    @ObservationIgnored private var activeEpoch: UInt64 = 0
    @ObservationIgnored private var pendingFlushTask: Task<Void, Never>?
    @ObservationIgnored private var expiryTask: Task<Void, Never>?

    public init(
        reportTap: LiveControllerReportTap? = nil,
        initialConfiguration: PaddrConfiguration = .default,
        publishIntervalNanoseconds: UInt64 = MappingLabController.defaultPublishIntervalNanoseconds,
        uptimeNanoseconds: @escaping @Sendable () -> UInt64 = { DispatchTime.now().uptimeNanoseconds }
    ) {
        self.reportTap = reportTap
        self.uptimeNanoseconds = uptimeNanoseconds
        draftConfiguration = initialConfiguration
        let session = MappingLabSession(configuration: initialConfiguration)
        snapshot = session.snapshot
        worker = LabWorker(
            session: session,
            publishIntervalNanoseconds: publishIntervalNanoseconds
        )
    }

    isolated deinit {
        close()
    }

    /// Opens the lab against the current unsaved draft. Must only be called while
    /// real output is disabled and fully idle.
    public func open(
        draft: PaddrConfiguration,
        controllerConnected: Bool,
        inputMonitoringGranted: Bool = true
    ) {
        pendingFlushTask?.cancel()
        pendingFlushTask = nil
        draftConfiguration = draft
        isControllerConnected = controllerConnected
        isInputMonitoringGranted = inputMonitoringGranted
        let (initialSnapshot, epoch) = worker.activate(configuration: draft)
        activeEpoch = epoch
        snapshot = initialSnapshot
        isPresented = true
        isActive = true

        if let reportTap {
            let worker = self.worker
            reportTap.setHandler { [weak self] state, receivedAt in
                guard let delay = worker.process(state, at: receivedAt, forEpoch: epoch) else { return }
                Task { @MainActor [weak self] in
                    self?.scheduleFlush(delayNanoseconds: delay, forEpoch: epoch)
                }
            }
        }
        startExpiryMonitor(forEpoch: epoch)
    }

    /// Closes the lab, detaches the passive report tap, and stops all UI updates.
    public func close() {
        reportTap?.setHandler(nil)
        pendingFlushTask?.cancel()
        pendingFlushTask = nil
        expiryTask?.cancel()
        expiryTask = nil
        let (resetSnapshot, epoch) = worker.deactivate()
        activeEpoch = epoch
        isPresented = false
        isActive = false
        snapshot = resetSnapshot
    }

    /// Hot-reloads draft edits into the active lab simulation without touching disk.
    public func updateDraft(_ configuration: PaddrConfiguration) {
        draftConfiguration = configuration
        guard isActive else { return }
        let updated = worker.updateConfiguration(configuration)
        publishSnapshot(updated)
    }

    /// Updates live controller presence. Disconnecting resets held simulated state.
    public func setControllerConnected(_ connected: Bool) {
        guard isControllerConnected != connected else { return }
        isControllerConnected = connected
        guard isActive else { return }
        if !connected {
            let reset = worker.resetSession()
            publishSnapshot(reset)
        }
    }

    public func setInputMonitoringGranted(_ granted: Bool) {
        isInputMonitoringGranted = granted
    }

    /// Resets the simulated pointer/scroll target and action feed without disarming.
    public func resetTarget() {
        let updated = worker.resetTarget()
        publishSnapshot(updated)
    }

    /// Starts a lab-local gyro bias calibration without touching the runtime OutputGate.
    public func requestGyroCalibration(at uptime: UInt64? = nil) {
        guard isActive else { return }
        let now = uptime ?? uptimeNanoseconds()
        let updated = worker.requestGyroCalibration(at: now)
        publishSnapshot(updated)
    }

    /// Injects a controller state directly into the lab pipeline (used by tests and previews).
    @discardableResult
    public func injectSimulatedState(
        _ state: TritonControllerState,
        at uptime: UInt64
    ) -> [TrackpadOutputAction] {
        let (actions, updated) = worker.processSynchronously(state, at: uptime)
        if isActive {
            publishSnapshot(updated)
        }
        return actions
    }

    /// Complete VoiceOver / textual equivalent of the live visual touch canvas,
    /// blockers, held outputs, and simulated pointer/scroll state.
    public var accessibilityLiveSummary: String {
        var parts: [String] = ["Draft only, no input sent to macOS."]
        if !isInputMonitoringGranted {
            parts.append("Input Monitoring is needed to read your controller.")
        } else if !isControllerConnected, snapshot.reportCount == 0 {
            parts.append("Controller not connected.")
        } else if !snapshot.isArmed {
            let reasons = snapshot.blockers.map(Self.blockerDescription).joined(separator: ", ")
            if reasons.isEmpty {
                parts.append("Waiting for neutral controls.")
            } else {
                parts.append("Waiting for neutral: \(reasons).")
            }
        } else if !snapshot.blockers.isEmpty {
            let guidance = snapshot.blockers.map(Self.blockerDescription).joined(separator: ", ")
            parts.append("Ready. \(guidance).")
        } else {
            parts.append("Ready.")
        }

        parts.append(Self.padSummary(snapshot.leftPad, label: "Left pad"))
        parts.append(Self.padSummary(snapshot.rightPad, label: "Right pad"))

        if !snapshot.pressedRearButtons.isEmpty {
            let rear = RearButton.allCases
                .filter { snapshot.pressedRearButtons.contains($0) }
                .map { $0.rawValue.uppercased() }
                .joined(separator: ", ")
            parts.append("Rear buttons pressed: \(rear).")
        }

        if snapshot.grips.leftTouched || snapshot.grips.rightTouched {
            var touched: [String] = []
            if snapshot.grips.leftTouched { touched.append("left") }
            if snapshot.grips.rightTouched { touched.append("right") }
            parts.append("Grips touched: \(touched.joined(separator: ", ")).")
        }

        if snapshot.heldOutputs.isEmpty {
            parts.append("Simulated held outputs: none.")
        } else {
            parts.append("Simulated held outputs: \(snapshot.heldOutputs.joined(separator: ", ")).")
        }

        if snapshot.pointer.totalPointerDistance > 0 || snapshot.pointer.isDragging {
            let x = Int(snapshot.pointer.cursorX.rounded())
            let y = Int(snapshot.pointer.cursorY.rounded())
            let drag = snapshot.pointer.isDragging ? ", dragging" : ""
            parts.append("Simulated pointer at \(x), \(y)\(drag).")
        }

        if let latest = snapshot.recentActions.last {
            parts.append("Latest action: \(latest.description).")
        }

        return parts.joined(separator: " ")
    }

    public static func blockerDescription(_ blocker: MappingLabBlocker) -> String {
        switch blocker {
        case let .invalidConfiguration(message):
            "Invalid draft: \(message)"
        case .leftPadTouched:
            "release left pad"
        case .rightPadTouched:
            "release right pad"
        case let .rearButtonHeld(button):
            "release rear button \(button.rawValue.uppercased())"
        case let .gripHeld(side):
            "release \(side.rawValue) grip"
        case .leftPadInNeutralDeadzone:
            "left pad is inside its neutral region"
        case .rightPadInNeutralDeadzone:
            "right pad is inside its neutral region"
        case .gyroMotionUnavailable:
            "controller motion is unavailable"
        case .gyroCalibrationNeeded:
            "calibrate lab gyro to preview aiming"
        case .gyroCalibrating:
            "hold controller still to finish lab gyro calibration"
        case .gyroAwaitingActivationRelease:
            "release and retouch the gyro activation contact to aim"
        }
    }

    private func scheduleFlush(delayNanoseconds: UInt64, forEpoch epoch: UInt64) {
        guard isActive, activeEpoch == epoch else { return }
        if delayNanoseconds == 0 {
            flushWorkerSnapshot(forEpoch: epoch)
            return
        }
        pendingFlushTask?.cancel()
        pendingFlushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .nanoseconds(Int64(delayNanoseconds)))
            guard !Task.isCancelled else { return }
            self?.flushWorkerSnapshot(forEpoch: epoch)
        }
    }

    private func flushWorkerSnapshot(forEpoch epoch: UInt64) {
        guard isActive, activeEpoch == epoch else { return }
        let now = uptimeNanoseconds()
        guard let latest = worker.consumePendingSnapshot(at: now, forEpoch: epoch) else { return }
        publishSnapshot(latest)
    }

    private func publishSnapshot(_ next: MappingLabSnapshot) {
        guard next != snapshot else { return }
        snapshot = next
        publishedUpdateCount += 1
    }

    private func startExpiryMonitor(forEpoch epoch: UInt64) {
        expiryTask?.cancel()
        expiryTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled, let self, self.isActive, self.activeEpoch == epoch else { return }
                let now = self.uptimeNanoseconds()
                if let updated = self.worker.expire(at: now, forEpoch: epoch) {
                    self.publishSnapshot(updated)
                }
            }
        }
    }

    private static func padSummary(_ pad: MappingLabPadState, label: String) -> String {
        guard pad.isTouched else {
            return "\(label): untouched."
        }
        if pad.insideDeadzone {
            return "\(label): touched inside neutral region."
        }
        if pad.insideCenterTapZone {
            return "\(label): touching inside center tap zone."
        }
        if pad.mode == .dpad, let binding = pad.wouldBeBinding {
            let zoneNames = pad.activeZones.map(\.rawValue).sorted().joined(separator: ", ")
            return "\(label): \(zoneNames) zone would send \(binding)."
        }
        return "\(label): touching in \(pad.mode.rawValue) mode."
    }
}

private final class LabWorker: Sendable {
    private struct State: ~Copyable {
        var session: MappingLabSession
        var epoch: UInt64 = 0
        var isActive = false
        var pendingPublishScheduled = false
        var lastPublishUptime: UInt64 = 0
    }

    private let state: Mutex<State>
    private let publishIntervalNanoseconds: UInt64

    init(session: MappingLabSession, publishIntervalNanoseconds: UInt64) {
        state = Mutex(State(session: session))
        self.publishIntervalNanoseconds = publishIntervalNanoseconds
    }

    func activate(configuration: PaddrConfiguration) -> (MappingLabSnapshot, UInt64) {
        state.withLock { state in
            state.epoch &+= 1
            state.isActive = true
            state.pendingPublishScheduled = false
            state.lastPublishUptime = 0
            state.session = MappingLabSession(configuration: configuration)
            return (state.session.snapshot, state.epoch)
        }
    }

    func deactivate() -> (MappingLabSnapshot, UInt64) {
        state.withLock { state in
            state.epoch &+= 1
            state.isActive = false
            state.pendingPublishScheduled = false
            state.session.resetSession()
            return (state.session.snapshot, state.epoch)
        }
    }

    func updateConfiguration(_ configuration: PaddrConfiguration) -> MappingLabSnapshot {
        state.withLock { state in
            state.session.updateConfiguration(configuration)
            return state.session.snapshot
        }
    }

    func resetTarget() -> MappingLabSnapshot {
        state.withLock { state in
            state.session.resetTarget()
            return state.session.snapshot
        }
    }

    func resetSession() -> MappingLabSnapshot {
        state.withLock { state in
            state.session.resetSession()
            return state.session.snapshot
        }
    }

    func requestGyroCalibration(at now: UInt64) -> MappingLabSnapshot {
        state.withLock { state in
            state.session.requestGyroCalibration(at: now)
            return state.session.snapshot
        }
    }

    func expire(at now: UInt64, forEpoch epoch: UInt64) -> MappingLabSnapshot? {
        state.withLock { state in
            guard state.isActive, state.epoch == epoch else { return nil }
            state.session.expire(at: now)
            return state.session.snapshot
        }
    }

    /// Processes a live HID report on the background tap thread. Returns `nil` if
    /// the lab is inactive, the closure belongs to a previous open cycle, or a
    /// throttled UI flush is already scheduled; otherwise returns the delay in
    /// nanoseconds before the next `@MainActor` snapshot flush.
    func process(
        _ controllerState: TritonControllerState,
        at now: UInt64,
        forEpoch epoch: UInt64
    ) -> UInt64? {
        state.withLock { state in
            guard state.isActive, state.epoch == epoch else { return nil }
            _ = state.session.process(controllerState, at: now)
            guard !state.pendingPublishScheduled else { return nil }
            state.pendingPublishScheduled = true
            if state.lastPublishUptime > 0 {
                if now < state.lastPublishUptime {
                    return publishIntervalNanoseconds
                }
                let elapsed = now - state.lastPublishUptime
                if elapsed < publishIntervalNanoseconds {
                    return publishIntervalNanoseconds - elapsed
                }
            }
            return 0
        }
    }

    func processSynchronously(
        _ controllerState: TritonControllerState,
        at now: UInt64
    ) -> ([TrackpadOutputAction], MappingLabSnapshot) {
        state.withLock { state in
            let actions = state.session.process(controllerState, at: now)
            return (actions, state.session.snapshot)
        }
    }

    func consumePendingSnapshot(at now: UInt64, forEpoch epoch: UInt64) -> MappingLabSnapshot? {
        state.withLock { state in
            guard state.isActive, state.epoch == epoch else { return nil }
            state.pendingPublishScheduled = false
            state.lastPublishUptime = now
            return state.session.snapshot
        }
    }
}
