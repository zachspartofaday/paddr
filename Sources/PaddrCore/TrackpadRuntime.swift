import Dispatch
import Synchronization

public final class TrackpadStopToken: Sendable {
    private struct State: ~Copyable {
        var nextStopGeneration: UInt64 = 0
        var pendingStopGeneration: UInt64?
        var consumedStopGeneration: UInt64?
        var outputLedger: HeldOutputLedger?
        var hasActiveRun = false
    }

    private let state = Mutex(State())

    public init() {}

    public func requestStop() {
        state.withLock { state in
            state.nextStopGeneration &+= 1
            state.pendingStopGeneration = state.nextStopGeneration
        }
    }

    public var shouldContinue: Bool {
        state.withLock { state in
            guard let pendingStopGeneration = state.pendingStopGeneration else { return true }
            if state.hasActiveRun {
                state.consumedStopGeneration = pendingStopGeneration
            }
            return false
        }
    }

    func beginRun(retaining ledger: HeldOutputLedger) throws {
        let priorLedger: HeldOutputLedger? = try state.withLock { state in
            guard !state.hasActiveRun else {
                throw PaddrError.output("The stop token is already attached to an active run.")
            }
            state.hasActiveRun = true
            state.consumedStopGeneration = nil
            return state.outputLedger
        }

        do {
            if let priorLedger {
                let releaseAttempt = priorLedger.releasePending(maxPasses: 2)
                guard releaseAttempt.isDrained else {
                    throw PaddrError.output(
                        "Could not release held outputs before reusing the stop token: "
                            + "\(releaseAttempt.diagnostic)."
                    )
                }
            }
            state.withLock { $0.outputLedger = ledger }
        } catch {
            state.withLock { $0.hasActiveRun = false }
            throw error
        }
    }

    func finishRun() {
        state.withLock { state in
            if state.pendingStopGeneration == state.consumedStopGeneration {
                state.pendingStopGeneration = nil
            }
            state.consumedStopGeneration = nil
            state.hasActiveRun = false
        }
    }

    var hasPendingOutputs: Bool {
        retainedOutputLedger?.pendingOutputs.isEmpty == false
    }

    func releasePendingOutputs(maxPasses: Int) -> OutputReleaseAttempt? {
        retainedOutputLedger?.releasePending(maxPasses: maxPasses)
    }

    /// Called by the CLI owner after its synchronous runtime has returned. A diagnostic
    /// means ownership must be retained and cleanup retried; nil means nothing is held.
    package func retryPendingOutputRelease() -> String? {
        guard let attempt = releasePendingOutputs(maxPasses: 1), !attempt.isDrained else {
            return nil
        }
        return attempt.diagnostic
    }

    private var retainedOutputLedger: HeldOutputLedger? {
        state.withLock { $0.outputLedger }
    }
}

public struct OutputGateSnapshot: Equatable, Sendable {
    public let isEnabled: Bool
    public let revision: UInt64
    public let gyroCalibrationRevision: UInt64
    public let enabledAtUptime: UInt64?

    public init(
        isEnabled: Bool,
        revision: UInt64,
        gyroCalibrationRevision: UInt64 = 0,
        enabledAtUptime: UInt64? = nil
    ) {
        self.isEnabled = isEnabled
        self.revision = revision
        self.gyroCalibrationRevision = gyroCalibrationRevision
        self.enabledAtUptime = enabledAtUptime
    }
}

public final class OutputGate: Sendable {
    private struct State: ~Copyable {
        var isEnabled: Bool
        var revision: UInt64 = 0
        var gyroCalibrationRevision: UInt64 = 0
        var enabledAtUptime: UInt64?
    }

    private let state: Mutex<State>
    private let uptimeNanoseconds: (@Sendable () -> UInt64)?

    public init(
        enabled: Bool = true,
        uptimeNanoseconds: (@Sendable () -> UInt64)? = nil
    ) {
        self.uptimeNanoseconds = uptimeNanoseconds
        let initialUptime = enabled ? uptimeNanoseconds?() : nil
        state = Mutex(State(isEnabled: enabled, enabledAtUptime: initialUptime))
    }

    @discardableResult
    public func setEnabled(_ enabled: Bool) -> UInt64 {
        let timestamp = enabled ? uptimeNanoseconds?() : nil
        return state.withLock { state in
            state.isEnabled = enabled
            state.revision &+= 1
            state.enabledAtUptime = timestamp
            return state.revision
        }
    }

    /// An independent request channel: calibration must never impersonate an
    /// Enable output transition or consume its release acknowledgement revision.
    @discardableResult
    public func requestGyroCalibration() -> Bool {
        state.withLock { state in
            guard state.isEnabled else { return false }
            state.gyroCalibrationRevision &+= 1
            return true
        }
    }

    public var isEnabled: Bool {
        state.withLock { $0.isEnabled }
    }

    public var snapshot: OutputGateSnapshot {
        state.withLock {
            OutputGateSnapshot(
                isEnabled: $0.isEnabled,
                revision: $0.revision,
                gyroCalibrationRevision: $0.gyroCalibrationRevision,
                enabledAtUptime: $0.enabledAtUptime
            )
        }
    }
}

public struct TrackpadRunSummary: Equatable, Sendable {
    public let reportCount: Int
    public let actionCount: Int

    public init(reportCount: Int, actionCount: Int) {
        self.reportCount = reportCount
        self.actionCount = actionCount
    }
}

public struct TrackpadRunResult: Equatable, Sendable {
    public let summary: TrackpadRunSummary
    public let termination: TrackpadStreamTermination

    public init(summary: TrackpadRunSummary, termination: TrackpadStreamTermination) {
        self.summary = summary
        self.termination = termination
    }
}

public enum TrackpadSessionEvent: Equatable, Sendable {
    case connecting
    case waitingForController(String)
    case controllerConnected
    case batteryUpdated(ControllerBatteryStatus)
    case sensorsUpdated(ControllerSensorStatus)
    case outputArmed
    case outputDisarmed
    case outputReleased(revision: UInt64)
    case progress(TrackpadRunSummary)
    case controllerLost(TrackpadRunSummary)
    case stopped(TrackpadRunSummary)
    case receiverRemoved(TrackpadRunSummary)
    case receiverUnavailable(String)
    case failed(String)
}

public enum TrackpadSessionStopOutcome: Equatable, Sendable {
    case clean
    /// A held key or mouse button still requires its matching physical release event.
    case failed(String)
}

public protocol TrackpadSessionControlling: Sendable {
    func start(
        configuration: PaddrConfiguration,
        observeOnly: Bool,
        outputGate: OutputGate?
    ) async -> AsyncStream<TrackpadSessionEvent>
    @discardableResult
    func stop() async -> TrackpadSessionStopOutcome
}

public struct TrackpadRuntimeDependencies: Sendable {
    public var openHID: @Sendable () throws -> any TrackpadHIDStreaming
    public var makeOutput: @Sendable () -> any TrackpadOutputDispatching
    public var uptimeNanoseconds: @Sendable () -> UInt64

    public init(
        openHID: @escaping @Sendable () throws -> any TrackpadHIDStreaming,
        makeOutput: @escaping @Sendable () -> any TrackpadOutputDispatching,
        uptimeNanoseconds: @escaping @Sendable () -> UInt64 = { DispatchTime.now().uptimeNanoseconds }
    ) {
        self.openHID = openHID
        self.makeOutput = makeOutput
        self.uptimeNanoseconds = uptimeNanoseconds
    }

    public static let live = TrackpadRuntimeDependencies(
        openHID: { try TritonHIDDevice.open() },
        makeOutput: { CGEventOutput() }
    )
}

private struct MonotonicRunLimit: Sendable {
    let startedAt: UInt64
    let durationNanoseconds: UInt64

    func permits(_ uptime: UInt64) -> Bool {
        guard uptime >= startedAt else { return false }
        return uptime - startedAt < durationNanoseconds
    }
}

public enum TrackpadRuntime {
    static let controllerLossDeadlineNanoseconds: UInt64 = 1_000_000_000

    package static func validatedDurationNanoseconds(_ duration: Duration) throws -> UInt64 {
        let components = duration.components
        guard duration > .zero,
              components.seconds >= 0,
              components.attoseconds >= 0
        else {
            throw PaddrError.configuration("--duration must be positive.")
        }

        let (wholeNanoseconds, wholeOverflow) = UInt64(components.seconds)
            .multipliedReportingOverflow(by: 1_000_000_000)
        guard !wholeOverflow else {
            throw PaddrError.configuration("--duration is too large.")
        }
        let fractionalNanoseconds = (UInt64(components.attoseconds) + 999_999_999)
            / 1_000_000_000
        let (nanoseconds, additionOverflow) = wholeNanoseconds
            .addingReportingOverflow(fractionalNanoseconds)
        guard !additionOverflow, nanoseconds > 0 else {
            throw PaddrError.configuration("--duration is too large.")
        }
        return nanoseconds
    }

    public static func run(
        configuration: PaddrConfiguration,
        observeOnly: Bool,
        outputGate: OutputGate? = nil,
        gyroCalibrationMode: GyroCalibrationMode = .onRequest,
        stopToken: TrackpadStopToken,
        duration: Duration? = nil,
        dependencies: TrackpadRuntimeDependencies = .live,
        reportTap: LiveControllerReportTap? = nil,
        onEvent: (@Sendable (TrackpadSessionEvent) -> Void)? = nil,
        onAction: (@Sendable (String) -> Void)? = nil
    ) throws -> TrackpadRunResult {
        let validated = try configuration.validated()
        let runLimit = try duration.map {
            MonotonicRunLimit(
                startedAt: dependencies.uptimeNanoseconds(),
                durationNanoseconds: try validatedDurationNanoseconds($0)
            )
        }
        let output = HeldOutputLedger(output: dependencies.makeOutput())
        try stopToken.beginRun(retaining: output)
        defer { stopToken.finishRun() }
        let device = try dependencies.openHID()
        var controllerEpoch: ControllerEpoch?
        var controllerLive = false
        var lastAcceptedReportUptime: UInt64?
        var lastAcceptedProcessedUptime: UInt64?
        // Tracks state-report freshness separately from link-status-only keepalives so
        // mapped holds expire at the state deadline even when wireless link frames continue.
        var lastStateReportUptime: UInt64?
        var lastStateProcessedUptime: UInt64?
        // The dongle carries one controller slot per interface; Paddr drives one controller,
        // so the first slot with evidence is adopted and other slots are ignored until loss.
        var activeSlot: Int?
        var observedGate = outputGate?.snapshot ?? OutputGateSnapshot(isEnabled: true, revision: 0)
        var outputAdmissionNotBeforeUptime: UInt64? = if outputGate != nil, observedGate.isEnabled {
            observedGate.enabledAtUptime ?? dependencies.uptimeNanoseconds()
        } else {
            nil
        }
        var reportCount = 0
        var actionCount = 0
        var sensorObservation = ControllerSensorObservation()
        var lastPublishedSensorStatus: ControllerSensorStatus?
        var lastSensorPublishUptime: UInt64?

        func summary() -> TrackpadRunSummary {
            TrackpadRunSummary(reportCount: reportCount, actionCount: actionCount)
        }

        func isOutputAdmitted(forRevision expectedRevision: UInt64) -> Bool {
            guard stopToken.shouldContinue else { return false }
            guard let outputGate else { return true }
            let current = outputGate.snapshot
            return current.isEnabled && current.revision == expectedRevision
        }

        func publishSensors(at now: UInt64, force: Bool = false) {
            let status = ControllerSensorStatus(
                grips: sensorObservation.grips,
                motionAvailable: sensorObservation.motionAvailable,
                gyroStatus: observedGate.isEnabled
                    ? (controllerEpoch?.gyroMapper.status ?? (validated.gyro.enabled ? .unavailable : .off))
                    : .off
            )
            guard status != lastPublishedSensorStatus else { return }
            if !force, let previous = lastSensorPublishUptime, now >= previous,
               now - previous < 100_000_000 { return }
            lastPublishedSensorStatus = status
            lastSensorPublishUptime = now
            onEvent?(.sensorsUpdated(status))
        }

        func dispatchCleanup(_ actions: [TrackpadOutputAction]) throws {
            if !observeOnly {
                for action in actions {
                    try output.releaseIfPending(action)
                }
            }
            actionCount += actions.count
            for action in actions { onAction?(action.description) }
        }

        func dispatchAdmitted(_ actions: [TrackpadOutputAction], gateRevision: UInt64) throws -> Bool {
            guard !actions.isEmpty else {
                return !isOutputAdmitted(forRevision: gateRevision)
            }
            if observeOnly {
                var revoked = false
                for action in actions {
                    guard isOutputAdmitted(forRevision: gateRevision) else {
                        revoked = true
                        break
                    }
                    actionCount += 1
                    onAction?(action.description)
                }
                return revoked
            }
            let (dispatched, revoked) = try output.dispatch(actions) {
                isOutputAdmitted(forRevision: gateRevision)
            }
            actionCount += dispatched.count
            for action in dispatched { onAction?(action.description) }
            return revoked
        }

        func expireSensors(at now: UInt64) throws {
            sensorObservation.expire(at: now)
            if var epoch = controllerEpoch {
                var releases: [TrackpadOutputAction] = []
                if sensorObservation.grips == nil {
                    for (source, action) in epoch.gripMapper.releaseAndReset() {
                        releases += epoch.arbiter.process([action], from: source)
                    }
                }
                epoch.gyroMapper.expire(at: now)
                controllerEpoch = epoch
                try dispatchCleanup(releases)
            }
            if controllerLive { publishSensors(at: now) }
        }

        func releaseEpochOutputs() throws {
            let epochToRelease = controllerEpoch
            controllerEpoch = nil

            var mappingFailures: [String] = []
            var dispatchFailures: [String] = []
            if var epoch = epochToRelease {
                let leftReleases: [TrackpadOutputAction]
                do {
                    leftReleases = try epoch.leftMapper.releaseAll()
                } catch {
                    leftReleases = []
                    mappingFailures.append("left-pad release mapping failed: \(error)")
                }
                let rightReleases: [TrackpadOutputAction]
                do {
                    rightReleases = try epoch.rightMapper.releaseAll()
                } catch {
                    rightReleases = []
                    mappingFailures.append("right-pad release mapping failed: \(error)")
                }
                let releases = epoch.arbiter.process(leftReleases, from: .leftPad)
                    + epoch.arbiter.process(rightReleases, from: .rightPad)
                    + epoch.arbiter.releaseAll()
                for release in releases {
                    guard !observeOnly else { continue }
                    do {
                        try output.releaseIfPending(release)
                    } catch {
                        dispatchFailures.append("\(release.description): \(error)")
                    }
                }
            }

            let releaseAttempt = output.releasePending(maxPasses: 2)
            output.resetMouseMotion()
            guard releaseAttempt.isDrained, mappingFailures.isEmpty else {
                var cleanupFailures = mappingFailures
                if !releaseAttempt.isDrained {
                    cleanupFailures.append(contentsOf: dispatchFailures)
                    cleanupFailures.append(releaseAttempt.diagnostic)
                }
                throw PaddrError.output(
                    "Could not release held outputs: \(cleanupFailures.joined(separator: "; "))."
                )
            }
        }

        func loseController() throws {
            activeSlot = nil
            lastAcceptedReportUptime = nil
            lastAcceptedProcessedUptime = nil
            lastStateReportUptime = nil
            lastStateProcessedUptime = nil
            controllerLive = false
            sensorObservation = .init()
            try releaseEpochOutputs()
            publishSensors(at: dependencies.uptimeNanoseconds(), force: true)
            onEvent?(.controllerLost(summary()))
        }

        func deadlineReached(since previous: UInt64?, at uptime: UInt64) -> Bool {
            guard let previous, uptime >= previous else { return false }
            return uptime - previous >= controllerLossDeadlineNanoseconds
        }

        func loseControllerIfDeadlineReached(at uptime: UInt64) throws {
            guard deadlineReached(since: lastAcceptedReportUptime, at: uptime) else { return }
            try loseController()
        }

        func loseControllerIfDeadlineReached(atTimestamp timestamp: UInt64, processedAt now: UInt64) throws {
            guard deadlineReached(since: lastAcceptedReportUptime, at: timestamp)
                || deadlineReached(since: lastAcceptedProcessedUptime, at: now)
            else { return }
            try loseController()
        }

        func expireStaleOutputStateIfDeadlineReached(at uptime: UInt64) throws {
            guard deadlineReached(since: lastStateReportUptime, at: uptime) else { return }
            try expireStaleOutputState()
        }

        func expireStaleOutputStateIfDeadlineReached(atTimestamp timestamp: UInt64, processedAt now: UInt64) throws {
            guard deadlineReached(since: lastStateReportUptime, at: timestamp)
                || deadlineReached(since: lastStateProcessedUptime, at: now)
            else { return }
            try expireStaleOutputState()
        }

        func expireStaleOutputState() throws {
            guard let epoch = controllerEpoch else { return }
            let wasArmed = epoch.isArmed
            lastStateReportUptime = nil
            lastStateProcessedUptime = nil
            try releaseEpochOutputs()
            if wasArmed {
                onEvent?(.outputDisarmed)
            }
            if controllerLive {
                publishSensors(at: dependencies.uptimeNanoseconds(), force: true)
            }
        }

        func reconcileOutputGate() throws {
            guard let outputGate else { return }
            let current = outputGate.snapshot
            let gateChanged = current.revision != observedGate.revision
            let calibrationRequested = current.gyroCalibrationRevision != observedGate.gyroCalibrationRevision
            guard gateChanged || calibrationRequested else { return }
            observedGate = current
            let now = dependencies.uptimeNanoseconds()
            if gateChanged {
                if !current.isEnabled {
                    outputAdmissionNotBeforeUptime = nil
                    try releaseEpochOutputs()
                    onEvent?(.outputReleased(revision: current.revision))
                    if controllerLive { publishSensors(at: now, force: true) }
                    return
                }
                let wasArmed = controllerEpoch?.isArmed == true
                if controllerEpoch != nil || !output.pendingOutputs.isEmpty {
                    try releaseEpochOutputs()
                }
                if wasArmed {
                    onEvent?(.outputDisarmed)
                }
                outputAdmissionNotBeforeUptime = current.enabledAtUptime ?? now
                if controllerLive { publishSensors(at: now, force: true) }
                return
            }
            if calibrationRequested, current.isEnabled, var epoch = controllerEpoch {
                let freshMotion = epoch.isArmed
                    && SensorFreshness.isFresh(sensorObservation.lastMotionUptime, at: now)
                epoch.gyroMapper.beginCalibration(at: now, motionAvailable: freshMotion)
                controllerEpoch = epoch
                output.resetMouseMotion()
                publishSensors(at: now, force: true)
            }
        }

        onEvent?(.waitingForController(device.summaryDescription))
        if outputGate != nil, !observedGate.isEnabled {
            onEvent?(.outputReleased(revision: observedGate.revision))
        }
        let streamOutcome: Result<TrackpadStreamTermination, any Error>
        do {
            streamOutcome = .success(try device.stream(
                shouldContinue: {
                    stopToken.shouldContinue
                        && (runLimit.map { $0.permits(dependencies.uptimeNanoseconds()) } ?? true)
                },
                onWake: {
                    try reconcileOutputGate()
                    let now = dependencies.uptimeNanoseconds()
                    try loseControllerIfDeadlineReached(at: now)
                    try expireStaleOutputStateIfDeadlineReached(at: now)
                    try expireSensors(at: now)
                },
                onReport: { report in
                    let now = dependencies.uptimeNanoseconds()
                    guard stopToken.shouldContinue,
                          runLimit.map({ $0.permits(now) }) ?? true else { return }
                    let bytes = report.bytes
                    let timestamp = report.timestampNanoseconds
                    try expireSensors(at: now)
                    // Queued input cannot renew liveness or re-arm a new epoch after expiry.
                    guard now >= timestamp,
                          now - timestamp < controllerLossDeadlineNanoseconds else {
                        if controllerLive, activeSlot == report.slot { try loseController() }
                        return
                    }
                    if let wirelessConnected = TritonParser.parseWirelessConnection(bytes) {
                        if wirelessConnected {
                            if let activeSlot, activeSlot != report.slot { return }
                            try loseControllerIfDeadlineReached(atTimestamp: timestamp, processedAt: now)
                            activeSlot = report.slot
                            lastAcceptedReportUptime = timestamp
                            lastAcceptedProcessedUptime = now
                            try expireStaleOutputStateIfDeadlineReached(atTimestamp: timestamp, processedAt: now)
                            if !controllerLive {
                                controllerLive = true
                                onEvent?(.controllerConnected)
                            }
                        } else if controllerLive, activeSlot == report.slot {
                            try loseController()
                        }
                        return
                    }
                    if let battery = TritonParser.parseBatteryStatus(bytes) {
                        guard activeSlot == report.slot else { return }
                        try loseControllerIfDeadlineReached(atTimestamp: timestamp, processedAt: now)
                        try expireStaleOutputStateIfDeadlineReached(atTimestamp: timestamp, processedAt: now)
                        guard controllerLive, activeSlot == report.slot else { return }
                        onEvent?(.batteryUpdated(battery))
                        return
                    }
                    guard let state = TritonParser.parseControllerState(bytes, timestampNanoseconds: timestamp) else {
                        return
                    }
                    if let activeSlot, activeSlot != report.slot { return }
                    try loseControllerIfDeadlineReached(atTimestamp: timestamp, processedAt: now)
                    try expireStaleOutputStateIfDeadlineReached(atTimestamp: timestamp, processedAt: now)
                    activeSlot = report.slot
                    lastAcceptedReportUptime = timestamp
                    lastAcceptedProcessedUptime = now
                    lastStateReportUptime = timestamp
                    lastStateProcessedUptime = now
                    reportCount += 1

                    if !controllerLive {
                        controllerLive = true
                        onEvent?(.controllerConnected)
                    }
                    try reconcileOutputGate()
                    sensorObservation.observe(state, at: now)
                    sensorObservation.expire(at: now)
                    if let reportTap, !observedGate.isEnabled {
                        reportTap.emit(state, at: now)
                    }
                    guard observedGate.isEnabled else {
                        publishSensors(at: now)
                        if reportCount.isMultiple(of: 100) { onEvent?(.progress(summary())) }
                        return
                    }
                    // Reports captured before the current enable cycle cannot arm or emit output;
                    // passive observation above still processes them.
                    guard outputAdmissionNotBeforeUptime.map({ timestamp >= $0 }) ?? true else {
                        publishSensors(at: now)
                        if reportCount.isMultiple(of: 100) { onEvent?(.progress(summary())) }
                        return
                    }

                    if controllerEpoch == nil {
                        controllerEpoch = try ControllerEpoch(configuration: validated, gyroCalibrationMode: gyroCalibrationMode)
                    }
                    guard var epoch = controllerEpoch else { return }

                    if !epoch.isArmed {
                        let gripsFresh = validated.gripTouch == .unassigned
                            || SensorFreshness.isFresh(timestamp, at: now)
                        guard try epoch.armIfNeutral(state: state, at: now, gripsFresh: gripsFresh) else {
                            controllerEpoch = epoch
                            publishSensors(at: now)
                            return
                        }
                        controllerEpoch = epoch
                        onEvent?(.outputArmed)
                        publishSensors(at: now)
                        if reportCount.isMultiple(of: 100) { onEvent?(.progress(summary())) }
                        return
                    }

                    let gateRevision = observedGate.revision
                    let acceptGrips = SensorFreshness.isFresh(timestamp, at: now)
                        && (sensorObservation.lastGripUptime.map { timestamp >= $0 } ?? true)
                    let actions = try epoch.processFrame(
                        state: state,
                        at: now,
                        acceptGrips: acceptGrips
                    )
                    let revoked = try dispatchAdmitted(actions, gateRevision: gateRevision)
                    if revoked || !isOutputAdmitted(forRevision: gateRevision) {
                        if stopToken.shouldContinue {
                            try reconcileOutputGate()
                        }
                        return
                    }
                    controllerEpoch = epoch
                    publishSensors(at: now)
                    if reportCount.isMultiple(of: 100) { onEvent?(.progress(summary())) }
                }
            ))
        } catch {
            streamOutcome = .failure(error)
        }

        do {
            try releaseEpochOutputs()
        } catch {
            let streamFailure: String
            switch streamOutcome {
            case .success:
                streamFailure = ""
            case let .failure(runtimeError):
                streamFailure = " Runtime also failed: \(runtimeError)."
            }
            throw PaddrError.output("\(error)\(streamFailure)")
        }

        return TrackpadRunResult(
            summary: summary(),
            termination: try streamOutcome.get()
        )
    }
}

struct ControllerEpoch: Sendable {
    var leftMapper: PadMapper
    var rightMapper: PadMapper
    var rearMapper: RearButtonMapper
    var gripMapper: GripTouchMapper
    var gyroMapper: GyroMapper
    var arbiter = OutputArbiter()
    var isArmed = false

    init(configuration: PaddrConfiguration, gyroCalibrationMode: GyroCalibrationMode) throws {
        leftMapper = PadMapper(side: .left, configuration: configuration.left)
        rightMapper = PadMapper(side: .right, configuration: configuration.right)
        rearMapper = try RearButtonMapper(configuration: configuration.rearButtons)
        gripMapper = try GripTouchMapper(configuration: configuration.gripTouch)
        gyroMapper = GyroMapper(configuration: configuration.gyro, calibrationMode: gyroCalibrationMode)
    }

    mutating func armIfNeutral(
        state: TritonControllerState,
        at now: UInt64,
        gripsFresh: Bool
    ) throws -> Bool {
        guard state.pads.isNeutral,
              rearMapper.isNeutral(state.rearButtons),
              gripMapper.isNeutral(state.grips),
              gripsFresh else {
            return false
        }
        _ = try leftMapper.process(state.pads.left)
        _ = try rightMapper.process(state.pads.right)
        _ = gripMapper.process(state.grips)
        _ = gyroMapper.process(state, at: now)
        isArmed = true
        return true
    }

    mutating func processFrame(
        state: TritonControllerState,
        at now: UInt64,
        acceptGrips: Bool
    ) throws -> [TrackpadOutputAction] {
        var frameSources: [(OutputSource, [TrackpadOutputAction])] = [
            (.leftPad, try leftMapper.process(state.pads.left)),
            (.rightPad, try rightMapper.process(state.pads.right)),
        ]
        for (source, action) in rearMapper.process(state.rearButtons) {
            frameSources.append((source, [action]))
        }
        if acceptGrips {
            for (source, action) in gripMapper.process(state.grips) {
                frameSources.append((source, [action]))
            }
        }
        frameSources.append((.gyro, gyroMapper.process(state, at: now)))
        return arbiter.processFrame(frameSources)
    }
}

// One logical owner per physical button preserves duplicate key/mouse bindings.
struct RearButtonMapper: Sendable {
    private var bindings: [RearButton: HeldOutput] = [:]
    private var previous = TritonRearButtonState()

    init(configuration: RearButtonConfiguration) throws {
        for button in RearButton.allCases {
            guard let binding = configuration[button] else { continue }
            switch binding {
            case TapBindingCatalog.leftMouseButton: bindings[button] = .mouseButton(.left)
            case TapBindingCatalog.rightMouseButton: bindings[button] = .mouseButton(.right)
            default: bindings[button] = .key(try KeyCatalog.resolve(binding))
            }
        }
    }

    func isNeutral(_ state: TritonRearButtonState) -> Bool {
        bindings.keys.allSatisfy { !state.isPressed($0) }
    }

    mutating func process(_ state: TritonRearButtonState) -> [(OutputSource, TrackpadOutputAction)] {
        defer { previous = state }
        return RearButton.allCases.compactMap { button in
            guard let binding = bindings[button],
                  state.isPressed(button) != previous.isPressed(button) else { return nil }
            let source: OutputSource
            switch button {
            case .l4: source = .rearL4
            case .l5: source = .rearL5
            case .r4: source = .rearR4
            case .r5: source = .rearR5
            }
            let action: TrackpadOutputAction
            switch binding {
            case let .key(key): action = .key(key, isPressed: state.isPressed(button))
            case let .mouseButton(mouse): action = .mouseButton(mouse, isPressed: state.isPressed(button))
            }
            return (source, action)
        }
    }
}

extension TrackpadPair {
    var isNeutral: Bool {
        !left.isTouched && !left.isClicked && !right.isTouched && !right.isClicked
    }
}

public actor TrackpadSession: TrackpadSessionControlling {
    public typealias Runtime = @Sendable (
        PaddrConfiguration,
        Bool,
        OutputGate?,
        TrackpadStopToken,
        @escaping @Sendable (TrackpadSessionEvent) -> Void
    ) throws -> TrackpadRunResult

    private struct WorkerRecord: Sendable {
        let id: UInt64
        let stopToken: TrackpadStopToken
        let task: Task<Void, Never>
        var teardown: TeardownRecord?
    }

    private struct TeardownRecord: Sendable {
        let id: UInt64
        let task: Task<TrackpadSessionStopOutcome, Never>
        var waiterCount: Int
    }

    private let runtime: Runtime
    private let eventGate = SessionEventGate()
    private var activeWorker: WorkerRecord?
    private var requestEpoch: UInt64 = 0
    private var teardownEpoch: UInt64 = 0

    public init(runtime: @escaping Runtime = TrackpadSession.liveRuntime) {
        self.runtime = runtime
    }

    public init(reportTap: LiveControllerReportTap?) {
        runtime = { configuration, observeOnly, outputGate, stopToken, onEvent in
            try TrackpadRuntime.run(
                configuration: configuration,
                observeOnly: observeOnly,
                outputGate: outputGate,
                stopToken: stopToken,
                reportTap: reportTap,
                onEvent: onEvent
            )
        }
    }

    public func start(
        configuration: PaddrConfiguration,
        observeOnly: Bool = false,
        outputGate: OutputGate? = nil
    ) async -> AsyncStream<TrackpadSessionEvent> {
        advanceRequestEpoch()
        let request = requestEpoch
        eventGate.activate(request)
        let teardownOutcome = await teardownActiveWorker()

        guard request == requestEpoch, !Task.isCancelled else {
            return Self.finishedEventStream()
        }
        if activeWorker != nil {
            let diagnostic: String
            switch teardownOutcome {
            case .clean:
                diagnostic = "Could not start output while prior held outputs remain pending."
            case let .failed(message):
                diagnostic = message
            }
            return Self.failedEventStream(diagnostic)
        }

        let token = TrackpadStopToken()
        let (stream, continuation) = AsyncStream<TrackpadSessionEvent>.makeStream(
            bufferingPolicy: .bufferingNewest(32)
        )
        let eventBuffer = SessionEventBuffer(continuation: continuation)
        eventBuffer.yield(.connecting)
        let runtime = self.runtime
        let eventGate = self.eventGate

        let task = Task.detached(priority: .userInitiated) {
            let outcome = Result {
                try runtime(
                    configuration,
                    observeOnly,
                    outputGate,
                    token,
                    { event in
                        eventGate.enqueue(ifCurrent: request) {
                            eventBuffer.yield(event)
                        }
                    }
                )
            }
            let delivered = eventGate.enqueue(ifCurrent: request) {
                switch outcome {
                case let .success(result):
                    switch result.termination {
                    case .stopped: eventBuffer.yield(.stopped(result.summary))
                    case .deviceRemoved: eventBuffer.yield(.receiverRemoved(result.summary))
                    }
                case let .failure(error as PaddrError):
                    if case .device = error {
                        eventBuffer.yield(.receiverUnavailable(error.description))
                    } else {
                        eventBuffer.yield(.failed(error.description))
                    }
                case let .failure(error):
                    eventBuffer.yield(.failed(String(describing: error)))
                }
                eventBuffer.finish()
            }
            if !delivered { eventBuffer.finish() }
        }
        activeWorker = WorkerRecord(
            id: request,
            stopToken: token,
            task: task,
            teardown: nil
        )
        continuation.onTermination = { @Sendable [weak token] _ in token?.requestStop() }
        return stream
    }

    @discardableResult
    public func stop() async -> TrackpadSessionStopOutcome {
        advanceRequestEpoch()
        eventGate.activate(requestEpoch)
        return await teardownActiveWorker()
    }

    @discardableResult
    private func teardownActiveWorker() async -> TrackpadSessionStopOutcome {
        guard let worker = activeWorker else { return .clean }
        if let teardown = worker.teardown {
            activeWorker?.teardown?.waiterCount += 1
            let outcome = await teardown.task.value
            return finishTeardown(
                of: worker,
                teardownID: teardown.id,
                with: outcome
            )
        }
        worker.stopToken.requestStop()
        teardownEpoch &+= 1
        let teardownID = teardownEpoch
        let teardownTask = Task.detached {
            await worker.task.value
            if let releaseAttempt = worker.stopToken.releasePendingOutputs(maxPasses: 2),
               !releaseAttempt.isDrained {
                return TrackpadSessionStopOutcome.failed(
                    "Could not release held outputs: \(releaseAttempt.diagnostic)."
                )
            }
            return TrackpadSessionStopOutcome.clean
        }
        activeWorker?.teardown = TeardownRecord(
            id: teardownID,
            task: teardownTask,
            waiterCount: 1
        )
        let outcome = await teardownTask.value
        return finishTeardown(of: worker, teardownID: teardownID, with: outcome)
    }

    private func finishTeardown(
        of worker: WorkerRecord,
        teardownID: UInt64,
        with outcome: TrackpadSessionStopOutcome
    ) -> TrackpadSessionStopOutcome {
        guard activeWorker?.id == worker.id,
              activeWorker?.teardown?.id == teardownID else { return outcome }
        switch outcome {
        case .clean:
            activeWorker = nil
        case .failed:
            activeWorker?.teardown?.waiterCount -= 1
            if activeWorker?.teardown?.waiterCount == 0 {
                activeWorker?.teardown = nil
            }
        }
        return outcome
    }

    private static func finishedEventStream() -> AsyncStream<TrackpadSessionEvent> {
        let (stream, continuation) = AsyncStream<TrackpadSessionEvent>.makeStream()
        continuation.finish()
        return stream
    }

    private static func failedEventStream(_ diagnostic: String) -> AsyncStream<TrackpadSessionEvent> {
        let (stream, continuation) = AsyncStream<TrackpadSessionEvent>.makeStream()
        continuation.yield(.failed(diagnostic))
        continuation.finish()
        return stream
    }

    #if DEBUG
    func requestEpochForTesting() -> UInt64 {
        requestEpoch
    }
    #endif

    private func advanceRequestEpoch() {
        requestEpoch &+= 1
    }

    public static func liveRuntime(
        configuration: PaddrConfiguration,
        observeOnly: Bool,
        outputGate: OutputGate?,
        stopToken: TrackpadStopToken,
        onEvent: @escaping @Sendable (TrackpadSessionEvent) -> Void
    ) throws -> TrackpadRunResult {
        try TrackpadRuntime.run(
            configuration: configuration,
            observeOnly: observeOnly,
            outputGate: outputGate,
            stopToken: stopToken,
            onEvent: onEvent
        )
    }
}

private final class SessionEventBuffer: Sendable {
    private let continuation: AsyncStream<TrackpadSessionEvent>.Continuation
    private let controllerSnapshot = Mutex<[TrackpadSessionEvent]>([.connecting])

    init(continuation: AsyncStream<TrackpadSessionEvent>.Continuation) {
        self.continuation = continuation
    }

    func yield(_ event: TrackpadSessionEvent) {
        let recoveryEvents = controllerSnapshot.withLock { snapshot in
            switch event {
            case .connecting:
                snapshot = [.connecting]
            case let .waitingForController(description):
                snapshot = preservingReleaseAcknowledgement(
                    base: [.waitingForController(description)],
                    from: snapshot
                )
            case .controllerConnected:
                snapshot = preservingReleaseAcknowledgement(
                    base: [.controllerConnected] + latestBatterySnapshot(in: snapshot) + latestSensorsSnapshot(in: snapshot),
                    from: snapshot
                )
            case let .batteryUpdated(battery):
                snapshot.removeAll { $0.isBatteryUpdate }
                snapshot.append(.batteryUpdated(battery))
            case let .sensorsUpdated(sensors):
                snapshot.removeAll { $0.isSensorsUpdate }
                snapshot.append(.sensorsUpdated(sensors))
            case .outputArmed:
                snapshot = [.controllerConnected, .outputArmed] + latestBatterySnapshot(in: snapshot)
                    + latestSensorsSnapshot(in: snapshot)
            case .outputDisarmed:
                snapshot = [.controllerConnected, .outputDisarmed] + latestBatterySnapshot(in: snapshot)
                    + latestSensorsSnapshot(in: snapshot)
            case let .outputReleased(revision):
                snapshot = snapshot.filter { event in
                    switch event {
                    case .outputArmed, .outputDisarmed, .outputReleased: false
                    default: true
                    }
                } + [.outputReleased(revision: revision)]
            case let .controllerLost(summary):
                snapshot = preservingReleaseAcknowledgement(
                    base: [.controllerLost(summary)],
                    from: snapshot
                )
            case .progress:
                break
            case .stopped, .receiverRemoved, .receiverUnavailable, .failed:
                snapshot = []
            }
            return snapshot
        }

        guard case let .dropped(droppedEvent) = continuation.yield(event),
              droppedEvent.isControllerState,
              !recoveryEvents.isEmpty
        else { return }
        for recoveryEvent in recoveryEvents {
            continuation.yield(recoveryEvent)
        }
    }

    func finish() {
        continuation.finish()
    }
}

private func preservingReleaseAcknowledgement(
    base: [TrackpadSessionEvent],
    from snapshot: [TrackpadSessionEvent]
) -> [TrackpadSessionEvent] {
    guard let acknowledgement = snapshot.last(where: { event in
        if case .outputReleased = event { return true }
        return false
    }) else { return base }
    return base + [acknowledgement]
}

private func latestBatterySnapshot(in snapshot: [TrackpadSessionEvent]) -> [TrackpadSessionEvent] {
    snapshot.last(where: \.isBatteryUpdate).map { [$0] } ?? []
}

private func latestSensorsSnapshot(in snapshot: [TrackpadSessionEvent]) -> [TrackpadSessionEvent] {
    snapshot.last(where: \.isSensorsUpdate).map { [$0] } ?? []
}

private extension TrackpadSessionEvent {
    var isSensorsUpdate: Bool {
        if case .sensorsUpdated = self { return true }
        return false
    }

    var isBatteryUpdate: Bool {
        if case .batteryUpdated = self { return true }
        return false
    }

    var isControllerState: Bool {
        switch self {
        case .connecting, .waitingForController, .controllerConnected, .batteryUpdated, .sensorsUpdated,
             .outputArmed, .outputDisarmed, .outputReleased, .controllerLost:
            true
        case .progress, .stopped, .receiverRemoved, .receiverUnavailable, .failed:
            false
        }
    }
}

final class SessionEventGate: Sendable {
    private let generation = Mutex<UInt64>(0)

    func activate(_ value: UInt64) {
        generation.withLock { $0 = value }
    }

    @discardableResult
    func enqueue(ifCurrent value: UInt64, _ operation: () -> Void) -> Bool {
        generation.withLock { current in
            guard current == value else { return false }
            operation()
            return true
        }
    }
}
