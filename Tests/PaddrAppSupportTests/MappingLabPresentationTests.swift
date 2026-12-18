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
