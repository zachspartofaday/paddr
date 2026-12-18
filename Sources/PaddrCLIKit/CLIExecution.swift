import Foundation
import PaddrCore

package enum CLIExecution {
    package typealias Runtime = @Sendable (
        PaddrConfiguration,
        Bool,
        TrackpadStopToken,
        Duration?,
        @escaping @Sendable (String) -> Void
    ) throws -> TrackpadRunResult

    package static func run(
        configuration: PaddrConfiguration,
        observeOnly: Bool,
        stopToken: TrackpadStopToken,
        duration: CLIDuration?,
        onAction: @escaping @Sendable (String) -> Void,
        runtime: Runtime = liveRuntime,
        onCleanupDiagnostic: @Sendable (String) -> Void = { _ in },
        waitBeforeCleanupRetry: @Sendable () -> Void = { Thread.sleep(forTimeInterval: 0.25) }
    ) throws -> TrackpadRunResult {
        let result = Result {
            try runtime(configuration, observeOnly, stopToken, duration?.runtimeValue, onAction)
        }
        // Signals request runtime shutdown, not abandonment of successfully posted downs.
        // Keep the token (and its output sink) alive through permission/allocation recovery.
        var reportedPendingRelease = false
        while let diagnostic = stopToken.retryPendingOutputRelease() {
            if !reportedPendingRelease {
                onCleanupDiagnostic(
                    "Waiting to release held input: \(diagnostic). "
                        + "Keep PaddrCLI running; restore Accessibility access if needed. "
                        + "Cleanup will retry automatically."
                )
                reportedPendingRelease = true
            }
            waitBeforeCleanupRetry()
        }
        if reportedPendingRelease { onCleanupDiagnostic("Held input released; shutdown can finish.") }
        return try result.get()
    }

    /// Formats the diagnostic summary for `--dry-run` using metadata-only device discovery
    /// without opening any HID device handle or posting output events.
    package static func dryRunLines(
        configuration: PaddrConfiguration,
        inputMonitoringGranted: Bool,
        accessibilityTrusted: Bool,
        probeDevice: () -> TritonDeviceSummary?
    ) throws -> [String] {
        guard let deviceSummary = probeDevice() else {
            throw PaddrError.device("No Steam Controller 2 puck interface was found.")
        }
        return [
            "Input monitoring: \(inputMonitoringGranted ? "granted" : "needed to receive puck reports")",
            "Accessibility: \(accessibilityTrusted ? "granted" : "needed for live output")",
            "Selected device: \(deviceSummary.description)",
            "Left pad: \(padSummary(configuration.left))",
            "Right pad: \(padSummary(configuration.right))",
            "Rear buttons: " + RearButton.allCases.map {
                "\($0.rawValue.uppercased())=\(configuration.rearButtons[$0] ?? "none")"
            }.joined(separator: ", "),
            "Gyro mouse: \(configuration.gyro.enabled ? "on" : "off"), "
                + "activation \(configuration.gyro.activation.rawValue), "
                + "\(configuration.gyro.sensitivity) points/degree, "
                + "holding angle \(configuration.gyro.holdingAngleDegrees)°, "
                + "horizontal gain \(configuration.gyro.horizontalScale)×, "
                + "horizontal \(configuration.gyro.horizontalUsesTilt ? "tilt" : "turn")",
            "Grip touch: left=\(configuration.gripTouch.left ?? "none"), "
                + "right=\(configuration.gripTouch.right ?? "none")",
            "Controller feature reports: unavailable by design",
            "Dry run complete: HID was not opened and no CGEvents were posted.",
        ]
    }

    package static func padSummary(_ configuration: PadConfiguration) -> String {
        "\(configuration.mode.rawValue), pointer sensitivity \(configuration.sensitivity), "
            + "pointer acceleration \(configuration.mouseAccelerationEnabled ? "on" : "off") at \(configuration.mouseAcceleration), pointer smoothing "
            + "\(configuration.pointerSmoothingEnabled ? "on" : "off") at "
            + "\(configuration.pointerSmoothingStrength), scroll sensitivity "
            + "\(configuration.scrollSensitivity), center tap tracking "
            + "\(configuration.centerTapTrackingMode.rawValue), tap "
            + "\(configuration.tapKey ?? "none"), tap stabilization "
            + "\(configuration.tapStabilizationEnabled ? "on" : "off") at "
            + "\(configuration.tapStabilizationThresholdPoints) points"
    }

    private static func liveRuntime(
        configuration: PaddrConfiguration,
        observeOnly: Bool,
        stopToken: TrackpadStopToken,
        duration: Duration?,
        onAction: @escaping @Sendable (String) -> Void
    ) throws -> TrackpadRunResult {
        try TrackpadRuntime.run(
            configuration: configuration,
            observeOnly: observeOnly,
            gyroCalibrationMode: .whenStationary,
            stopToken: stopToken,
            duration: duration,
            onEvent: { event in
                guard case let .sensorsUpdated(status) = event else { return }
                func contact(_ touched: Bool?) -> String {
                    guard let touched else { return "unavailable" }
                    return touched ? "touched" : "released"
                }
                onAction("Sensors: motion=\(status.motionAvailable ? "available" : "unavailable"), "
                    + "gyro=\(status.gyroStatus), "
                    + "left grip=\(contact(status.grips?.leftTouched)), "
                    + "right grip=\(contact(status.grips?.rightTouched))")
            },
            onAction: onAction
        )
    }
}
