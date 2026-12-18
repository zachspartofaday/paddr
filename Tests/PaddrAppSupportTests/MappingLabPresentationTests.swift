import AppKit
import PaddrAppSupport
@testable import PaddrCore
@testable import PaddrMenu
import SwiftUI
import Synchronization
import XCTest

@MainActor
final class MappingLabPresentationTests: XCTestCase {
    func testMappingLabTestsUnsavedDraftWithoutEnablingOutputOrSavingProfiles() async throws {
        var doc = ConfigurationProfileDocument.default
        let editable = try doc.createProfile(named: "LabTest")
        try doc.activateProfile(id: editable.id)
        let loadedDoc = doc

        let saveCount = Mutex(0)
        let tap = LiveControllerReportTap()
        let session = LabFixtureSession()
        let model = PaddrMenuModel(dependencies: MenuDependencies(
            session: session,
            loadProfiles: { ConfigurationProfileLoadResult(document: loadedDoc) },
            saveProfiles: { _ in saveCount.withLock { $0 += 1 } },
            liveReportTap: tap,
            probeReceiver: { "Fake puck" },
            accessibilityTrusted: { _ in true },
            inputMonitoringAccess: { _ in .granted },
            openPrivacySettings: { _ in },
            sleep: { _ in throw CancellationError() }
        ))

        let initialized = await waitUntil { model.isInitialized && model.controllerConnected }
        XCTAssertTrue(initialized)

        // Make unsaved draft edits while output is OFF.
        model.configuration.left.mode = .dpad
        model.configuration.left.zoneLayout = .radialFour
        model.configuration.left.dpadKeys.up = "q"
        XCTAssertTrue(model.hasUnsavedChanges)
        XCTAssertFalse(model.isEnabled)
        XCTAssertTrue(model.canOpenMappingLab)

        XCTAssertTrue(model.openMappingLab())
        XCTAssertTrue(model.mappingLab.isPresented)
        XCTAssertTrue(model.mappingLab.isActive)
        XCTAssertFalse(model.isEnabled, "Opening Live Mapping Lab must never enable output")
        XCTAssertEqual(saveCount.withLock { $0 }, 0, "Opening Live Mapping Lab must never write profiles")

        // Feed reports through the passive LiveControllerReportTap.
        tap.emit(makeState(timestamp: 10_000_000), at: 10_000_000)
        tap.emit(makeState(timestamp: 20_000_000, left: (true, false, 0, 28_000)), at: 20_000_000)

        let updated = await waitUntil {
            model.mappingLab.snapshot.isArmed && model.mappingLab.snapshot.leftPad.wouldBeBinding == "q"
        }
        XCTAssertTrue(updated)
        XCTAssertEqual(model.mappingLab.snapshot.heldOutputs, ["q"])
        XCTAssertTrue(model.mappingLab.accessibilityLiveSummary.contains("Draft only, no input sent to macOS."))
        XCTAssertTrue(model.mappingLab.accessibilityLiveSummary.contains("would send q"))
        XCTAssertEqual(saveCount.withLock { $0 }, 0)
        XCTAssertFalse(model.isEnabled)
        XCTAssertTrue(model.hasUnsavedChanges)

        // Hot-reload draft edit while lab is open.
        model.configuration.left.dpadKeys.up = "r"
        model.mappingLab.injectSimulatedState(makeState(timestamp: 30_000_000), at: 30_000_000)
        model.mappingLab.injectSimulatedState(
            makeState(timestamp: 40_000_000, left: (true, false, 0, 28_000)),
            at: 40_000_000
        )
        XCTAssertEqual(model.mappingLab.snapshot.leftPad.wouldBeBinding, "r")
        XCTAssertEqual(saveCount.withLock { $0 }, 0)
    }

    func testEnablingOutputAutoClosesLabAndClosedLabConsumesZeroUIUpdates() async throws {
        var doc = ConfigurationProfileDocument.default
        let editable = try doc.createProfile(named: "LabClose")
        try doc.activateProfile(id: editable.id)
        let loadedDoc = doc

        let tap = LiveControllerReportTap()
        let session = LabFixtureSession()
        let model = PaddrMenuModel(dependencies: MenuDependencies(
            session: session,
            loadProfiles: { ConfigurationProfileLoadResult(document: loadedDoc) },
            saveProfiles: { _ in },
            liveReportTap: tap,
            probeReceiver: { "Fake puck" },
            accessibilityTrusted: { _ in true },
            inputMonitoringAccess: { _ in .granted },
            openPrivacySettings: { _ in },
            sleep: { _ in throw CancellationError() }
        ))

        let initialized = await waitUntil { model.isInitialized && model.controllerConnected }
        XCTAssertTrue(initialized)

        XCTAssertTrue(model.openMappingLab())
        tap.emit(makeState(timestamp: 10_000_000), at: 10_000_000)
        let sawUpdate = await waitUntil { model.mappingLab.publishedUpdateCount > 0 }
        XCTAssertTrue(sawUpdate)

        // Enabling output closes Live Mapping Lab and blocks reopening while enabled.
        model.isEnabled = true
        XCTAssertFalse(model.mappingLab.isPresented)
        XCTAssertFalse(model.mappingLab.isActive)
        XCTAssertFalse(model.canOpenMappingLab)
        XCTAssertFalse(model.openMappingLab())

        let updatesAfterClose = model.mappingLab.publishedUpdateCount
        for index in 1 ... 50 {
            let t = UInt64(index) * 1_000_000
            tap.emit(makeState(timestamp: t, left: (true, false, 10_000, 10_000)), at: t)
        }
        try? await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(
            model.mappingLab.publishedUpdateCount,
            updatesAfterClose,
            "Closed lab must detach report tap and publish zero UI updates"
        )
    }

    func testMappingLabViewRendersAcrossAppearancesAndExposesAccessibilitySummary() async throws {
        var doc = ConfigurationProfileDocument.default
        let editable = try doc.createProfile(named: "VisualLab")
        try doc.activateProfile(id: editable.id)
        let loadedDoc = doc

        let model = PaddrMenuModel(dependencies: MenuDependencies(
            session: LabFixtureSession(),
            loadProfiles: { ConfigurationProfileLoadResult(document: loadedDoc) },
            saveProfiles: { _ in },
            probeReceiver: { "Fake puck" },
            accessibilityTrusted: { _ in true },
            inputMonitoringAccess: { _ in .granted },
            openPrivacySettings: { _ in },
            sleep: { _ in throw CancellationError() }
        ))
        let initialized = await waitUntil { model.isInitialized }
        XCTAssertTrue(initialized)

        model.configuration.left.mode = .dpad
        model.configuration.left.dpadKeys.up = "w"
        XCTAssertTrue(model.openMappingLab())
        model.mappingLab.injectSimulatedState(makeState(timestamp: 10_000_000), at: 10_000_000)
        model.mappingLab.injectSimulatedState(
            makeState(timestamp: 20_000_000, left: (true, false, 0, 28_000)),
            at: 20_000_000
        )

        for (scheme, reduceTransparency, reduceMotion) in [
            (ColorScheme.dark, false, false),
            (ColorScheme.light, true, true),
        ] {
            let host = NSHostingView(
                rootView: MappingLabView(model: model)
                    .environment(\.colorScheme, scheme)
                    .environment(\._accessibilityReduceTransparency, reduceTransparency)
                    .environment(\._accessibilityReduceMotion, reduceMotion)
                    .environment(\.accessibilityEnabled, true)
            )
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 780, height: 720),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.contentView = host
            host.frame = NSRect(x: 0, y: 0, width: 780, height: 720)
            window.orderFront(nil)
            for _ in 0 ..< 8 {
                host.layoutSubtreeIfNeeded()
                await Task.yield()
            }
            XCTAssertGreaterThan(host.fittingSize.width, 0)
            XCTAssertGreaterThan(host.fittingSize.height, 0)
            let summary = try XCTUnwrap(findAccessibilityElement(in: host, identifier: "paddr.lab.summary"))
            let value = accessibilityText(summary, "accessibilityValue")
                ?? accessibilityText(summary, "accessibilityTitle")
                ?? ""
            XCTAssertTrue(value.contains("Draft only, no input sent to macOS."), "Unexpected AX summary: \(value)")
            XCTAssertTrue(value.contains("would send w"), "Unexpected AX summary: \(value)")
        }

        model.closeMappingLab()
        XCTAssertFalse(model.mappingLab.isPresented)
    }

    func testMappingLabBlocksOpeningWhileOutputIsReleasingAndReportsPermissionAndLiveBlockersToVoiceOver() async throws {
        var doc = ConfigurationProfileDocument.default
        var custom = PaddrConfiguration.default
        custom.gyro.enabled = true
        let editable = try doc.createProfile(named: "SafetyLab", configuration: custom)
        try doc.activateProfile(id: editable.id)
        let loadedDoc = doc

        let model = PaddrMenuModel(dependencies: MenuDependencies(
            session: LabFixtureSession(),
            loadProfiles: { ConfigurationProfileLoadResult(document: loadedDoc) },
            saveProfiles: { _ in },
            probeReceiver: { "Fake puck" },
            accessibilityTrusted: { _ in true },
            inputMonitoringAccess: { _ in .denied },
            openPrivacySettings: { _ in },
            sleep: { _ in throw CancellationError() }
        ))
        let initialized = await waitUntil { model.isInitialized }
        XCTAssertTrue(initialized)

        // With Input Monitoring denied, VoiceOver summary explains permission requirement directly.
        XCTAssertTrue(model.openMappingLab())
        XCTAssertTrue(
            model.mappingLab.accessibilityLiveSummary.contains("Input Monitoring is needed to read your controller.")
        )

        // When armed with gyro enabled and calibration needed, VoiceOver summary includes live gyro guidance.
        model.mappingLab.setInputMonitoringGranted(true)
        let motion = TritonMotionSample(
            angularVelocity: .zero,
            acceleration: SIMD3(0, 9.81, 0),
            sensorTimestamp: .microseconds(10_000),
            timestampNanoseconds: 10_000_000
        )
        model.mappingLab.injectSimulatedState(
            TritonControllerState(
                pads: TrackpadPair(
                    left: TrackpadSample(isTouched: false, isClicked: false, x: 0, y: 0, pressure: 0, timestampNanoseconds: 10_000_000),
                    right: TrackpadSample(isTouched: false, isClicked: false, x: 0, y: 0, pressure: 0, timestampNanoseconds: 10_000_000)
                ),
                rearButtons: TritonRearButtonState(),
                grips: TritonGripState(),
                motion: motion
            ),
            at: 10_000_000
        )
        XCTAssertTrue(
            model.mappingLab.accessibilityLiveSummary.contains("calibrate lab gyro to preview aiming")
        )
        model.closeMappingLab()

        // While output is releasing after disabling an active session, Live Mapping Lab must not open.
        let releasingSession = LabFixtureSession()
        let releasingModel = PaddrMenuModel(dependencies: MenuDependencies(
            session: releasingSession,
            loadProfiles: { ConfigurationProfileLoadResult(document: loadedDoc) },
            saveProfiles: { _ in },
            probeReceiver: { "Fake puck" },
            accessibilityTrusted: { _ in true },
            inputMonitoringAccess: { _ in .granted },
            openPrivacySettings: { _ in },
            sleep: { _ in throw CancellationError() }
        ))
        let ready = await waitUntil { releasingModel.isInitialized && releasingModel.controllerConnected }
        XCTAssertTrue(ready)

        releasingModel.isEnabled = true
        releasingModel.isEnabled = false
        XCTAssertEqual(releasingModel.readiness.output, .releasing)
        XCTAssertFalse(
            releasingModel.canOpenMappingLab,
            "Must not open lab while real macOS outputs are still releasing"
        )
        XCTAssertFalse(releasingModel.openMappingLab())

        // Also block opening Mapping Lab while a replaced session's stop() is blocked,
        // even after Restore Defaults overwrites status with .defaultsRestored.
        var editableDoc = ConfigurationProfileDocument.default
        let blockedProfile = try editableDoc.createProfile(named: "BlockedStopLab")
        try editableDoc.activateProfile(id: blockedProfile.id)
        let savedDoc = editableDoc
        let blockedSession = BlockingStopLabSession()
        let blockedModel = PaddrMenuModel(dependencies: MenuDependencies(
            session: blockedSession,
            loadProfiles: { ConfigurationProfileLoadResult(document: savedDoc) },
            saveProfiles: { _ in },
            probeReceiver: { "Valve 0x28DE:0x1304" },
            accessibilityTrusted: { _ in true },
            inputMonitoringAccess: { _ in .granted },
            openPrivacySettings: { _ in },
            sleep: { _ in throw CancellationError() }
        ))
        let blockedReady = await waitUntil { blockedModel.isInitialized && blockedModel.controllerConnected }
        XCTAssertTrue(blockedReady)
        blockedModel.isEnabled = true
        await blockedSession.armOutput()
        let becameActive = await waitUntil { blockedModel.status == .active }
        XCTAssertTrue(becameActive)

        blockedModel.configuration.left.sensitivity = 3
        blockedModel.saveAndApply()
        await blockedSession.waitForBlockedStop()

        blockedModel.isEnabled = false
        XCTAssertEqual(blockedModel.readiness.output, .releasing)
        XCTAssertFalse(blockedModel.canOpenMappingLab)

        XCTAssertTrue(blockedModel.restoreDefaults(discardChanges: true))
        XCTAssertEqual(blockedModel.status, .defaultsRestored)
        XCTAssertEqual(blockedModel.readiness.output, .releasing)
        XCTAssertFalse(blockedModel.canOpenMappingLab)
        XCTAssertFalse(blockedModel.openMappingLab())

        await blockedSession.releaseStop()
        let becameIdle = await waitUntil { blockedModel.readiness.output == .idle }
        XCTAssertTrue(becameIdle)
        XCTAssertTrue(blockedModel.canOpenMappingLab)
        XCTAssertTrue(blockedModel.openMappingLab())
        blockedModel.closeMappingLab()

        // L2 same-turn race: switching profiles and disabling output in the same
        // main-actor turn must keep Mapping Lab blocked before the stop task starts.
        var switchDoc = ConfigurationProfileDocument.default
        let firstProfile = try switchDoc.createProfile(named: "LabSwitchFirst")
        let secondProfile = try switchDoc.createProfile(named: "LabSwitchSecond")
        try switchDoc.activateProfile(id: firstProfile.id)
        let loadedSwitchDoc = switchDoc
        let switchSession = BlockingStopLabSession()
        let switchModel = PaddrMenuModel(dependencies: MenuDependencies(
            session: switchSession,
            loadProfiles: { ConfigurationProfileLoadResult(document: loadedSwitchDoc) },
            saveProfiles: { _ in },
            probeReceiver: { "Valve 0x28DE:0x1304" },
            accessibilityTrusted: { _ in true },
            inputMonitoringAccess: { _ in .granted },
            openPrivacySettings: { _ in },
            sleep: { _ in throw CancellationError() }
        ))
        let switchReady = await waitUntil { switchModel.isInitialized && switchModel.controllerConnected }
        XCTAssertTrue(switchReady)
        switchModel.isEnabled = true
        await switchSession.armOutput()
        let switchActive = await waitUntil { switchModel.status == .active }
        XCTAssertTrue(switchActive)

        XCTAssertEqual(switchModel.requestProfileSelection(id: secondProfile.id, source: .configurationWindow), .accepted)
        switchModel.isEnabled = false
        XCTAssertEqual(switchModel.readiness.output, .releasing)
        XCTAssertFalse(switchModel.canOpenMappingLab)
        XCTAssertFalse(switchModel.openMappingLab())

        // M1(b): if stop() returns .failed, Mapping Lab stays blocked until a subsequent release succeeds.
        await switchSession.setStopOutcome(.failed("Could not release held outputs"))
        await switchSession.releaseStop()
        let switchFinished = await waitUntil { !switchModel.hasPendingConfigurationPersistence }
        XCTAssertTrue(switchFinished)
        XCTAssertEqual(switchModel.readiness.output, .releasing)
        XCTAssertFalse(switchModel.canOpenMappingLab)
        XCTAssertFalse(switchModel.openMappingLab())

        let switchRestarted = await waitUntil { await switchSession.startCount == 2 }
        XCTAssertTrue(switchRestarted)
        await switchSession.emitOutputReleased(revision: 1)
        let recoveredIdle = await waitUntil { switchModel.readiness.output == .idle }
        XCTAssertTrue(recoveredIdle)
        XCTAssertTrue(switchModel.canOpenMappingLab)
    }

    func testRapidCloseReopenIsolatesEpochsAndThrottlesClockOverlap() async throws {
        let tap = LiveControllerReportTap()
        let clock = Mutex<UInt64>(100_000_000)
        let controller = MappingLabController(
            reportTap: tap,
            publishIntervalNanoseconds: 50_000_000,
            uptimeNanoseconds: { clock.withLock { $0 } }
        )

        var draft = PaddrConfiguration.default
        draft.left.mode = .dpad
        draft.left.dpadKeys.up = "w"

        controller.open(draft: draft, controllerConnected: true)
        tap.emit(makeState(timestamp: 100_000_000), at: 100_000_000)
        let firstPublish = await waitUntil { controller.publishedUpdateCount == 1 }
        XCTAssertTrue(firstPublish)

        // Clock advances on MainActor (lastPublishUptime == 100_000_000); emit a report whose
        // HID timestamp is slightly earlier (99_900_000) -> must still honor throttle instead of flushing at 0 delay.
        tap.emit(makeState(timestamp: 99_900_000, left: (true, false, 0, 28_000)), at: 99_900_000)
        // Immediately close and reopen before the 50ms flush fires.
        controller.close()
        controller.open(draft: draft, controllerConnected: true)
        let updatesAtReopen = controller.publishedUpdateCount

        // Wait past the 50ms flush window from Session 1: stale Session 1 flush must NOT publish into Session 2.
        try? await Task.sleep(for: .milliseconds(70))
        XCTAssertEqual(
            controller.publishedUpdateCount,
            updatesAtReopen,
            "Cancelled Session 1 flush must not publish or disturb Session 2"
        )
        XCTAssertFalse(controller.snapshot.isArmed)
        controller.close()
    }

    private func accessibilityText(_ object: AnyObject, _ attribute: String) -> String? {
        guard let object = object as? NSObject else { return nil }
        let selector = NSSelectorFromString(attribute)
        guard object.responds(to: selector) else { return nil }
        let value = object.perform(selector)?.takeUnretainedValue()
        return (value as? NSAttributedString)?.string ?? value as? String
    }

    private func makeState(
        timestamp: UInt64,
        left: (Bool, Bool, Int16, Int16) = (false, false, 0, 0),
        right: (Bool, Bool, Int16, Int16) = (false, false, 0, 0)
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
            rearButtons: TritonRearButtonState(),
            grips: TritonGripState(),
            motion: nil
        )
    }

    private func findAccessibilityElement(in root: AnyObject, identifier: String) -> AnyObject? {
        var queue: [AnyObject] = [root]
        var visited: Set<ObjectIdentifier> = []
        while !queue.isEmpty {
            let current = queue.removeFirst()
            let key = ObjectIdentifier(current)
            guard visited.insert(key).inserted else { continue }
            if current.accessibilityIdentifier?() == identifier { return current }
            if let children = current.accessibilityChildren?() as? [AnyObject] {
                queue.append(contentsOf: children)
            }
            if let view = current as? NSView {
                queue.append(contentsOf: view.subviews)
            }
        }
        return nil
    }
}

private actor LabFixtureSession: TrackpadSessionControlling {
    private var continuation: AsyncStream<TrackpadSessionEvent>.Continuation?

    func start(
        configuration: PaddrConfiguration,
        observeOnly: Bool,
        outputGate: OutputGate?
    ) async -> AsyncStream<TrackpadSessionEvent> {
        let (stream, continuation) = AsyncStream<TrackpadSessionEvent>.makeStream()
        self.continuation = continuation
        continuation.yield(.waitingForController("Fake puck"))
        continuation.yield(.controllerConnected)
        return stream
    }

    @discardableResult
    func stop() async -> TrackpadSessionStopOutcome {
        continuation?.finish()
        continuation = nil
        return .clean
    }
}

private actor BlockingStopLabSession: TrackpadSessionControlling {
    private var continuation: AsyncStream<TrackpadSessionEvent>.Continuation?
    private(set) var startCount = 0
    private var stopOutcome: TrackpadSessionStopOutcome = .clean
    private var stopBlocked = false
    private var stopStartedWaiters: [CheckedContinuation<Void, Never>] = []
    private var stopReleaseContinuation: CheckedContinuation<Void, Never>?
    private var stopAlreadyReleased = false

    func start(
        configuration: PaddrConfiguration,
        observeOnly: Bool,
        outputGate: OutputGate?
    ) async -> AsyncStream<TrackpadSessionEvent> {
        startCount += 1
        let (stream, continuation) = AsyncStream<TrackpadSessionEvent>.makeStream()
        self.continuation = continuation
        continuation.yield(.waitingForController("Fake puck"))
        continuation.yield(.controllerConnected)
        return stream
    }

    func armOutput() {
        continuation?.yield(.outputArmed)
    }

    func emitOutputReleased(revision: UInt64) {
        continuation?.yield(.outputReleased(revision: revision))
    }

    func setStopOutcome(_ outcome: TrackpadSessionStopOutcome) {
        stopOutcome = outcome
    }

    @discardableResult
    func stop() async -> TrackpadSessionStopOutcome {
        if !stopAlreadyReleased {
            stopBlocked = true
            let waiters = stopStartedWaiters
            stopStartedWaiters.removeAll()
            for waiter in waiters { waiter.resume() }
            await withCheckedContinuation { continuation in
                if stopAlreadyReleased {
                    continuation.resume()
                } else {
                    stopReleaseContinuation = continuation
                }
            }
        }
        continuation?.finish()
        continuation = nil
        return stopOutcome
    }

    func waitForBlockedStop() async {
        if stopBlocked { return }
        await withCheckedContinuation { continuation in
            if stopBlocked {
                continuation.resume()
            } else {
                stopStartedWaiters.append(continuation)
            }
        }
    }

    func releaseStop() {
        stopAlreadyReleased = true
        stopReleaseContinuation?.resume()
        stopReleaseContinuation = nil
    }
}
