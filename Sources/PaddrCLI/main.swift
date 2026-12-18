import Darwin
import Foundation
import PaddrCLIKit
import PaddrCore

private struct CLIOptions {
    var configuration = PaddrConfiguration.default
    var configurationURL: URL?
    var profileStoreURL: URL?
    var profileStore: ConfigurationProfileStoreClient?
    var profileDocument: ConfigurationProfileDocument?
    var writeConfigurationURL: URL?
    var listProfiles = false
    var selectProfile: String?
    var duration: CLIDuration?
    var dryRun = false
    var observeOnly = false
    var verbose = false
    var showConfiguration = false
    var showHelp = false
}

private func help() -> String {
    """
    Paddr — Steam Controller 2 trackpads for native macOS games

    Usage:
      scripts/paddr.sh [options]
      swift run PaddrCLI -- [options]

    Pad modes:
      disabled | mouse | scroll | dpad

    Main options:
      --profile-store PATH          Use a canonical profile document at PATH instead of the default.
      --list-profiles               List profile names and stable IDs, then exit.
      --select-profile ID|NAME      Persistently select a profile by stable ID or exact name, then exit.
      --config PATH                 Safely load a legacy raw configuration or canonical profile document.
                                    This compatibility input cannot be combined with profile operations.
      --write-config PATH           Write the effective configuration as a canonical profile document.
      --show-config                 Print the effective active configuration and exit.
      --left-mode MODE              Set the left pad mode.
      --right-mode MODE             Set the right pad mode.
      --left-sensitivity N          Left pointer sensitivity, 0.1...20.
      --right-sensitivity N         Right pointer sensitivity, 0.1...20.
      --left-mouse-acceleration N   Left pointer acceleration, 0...1.
      --right-mouse-acceleration N  Right pointer acceleration, 0...1.
      --left-pointer-smoothing on|off
                                    Enable left adaptive pointer smoothing; likewise --right-pointer-smoothing.
      --left-smoothing-strength N   Left smoothing strength, 0...1; likewise --right-smoothing-strength.
      --left-scroll-sensitivity N   Left scroll sensitivity, 0...1.
      --right-scroll-sensitivity N  Right scroll sensitivity, 0...1.
      --left-tap ACTION|none        Tap a key, mouse-left, or mouse-right; likewise --right-tap.
      --left-mouse-deadzone N       Center tap radius from 0...1; likewise --right-mouse-deadzone.
      --left-center-tap-tracking MODE
                                    Left coupled uses the radius as a dead zone; decoupled tracks inside it.
      --right-center-tap-tracking MODE
                                    Right coupled uses the radius as a dead zone; decoupled tracks inside it.
      --left-tap-stabilization on|off
                                    Hold the cursor steady for left touch taps; likewise --right-tap-stabilization.
      --left-tap-tolerance N        Left stabilization tolerance, 1...24 points; likewise --right-tap-tolerance.
      --left-up ACTION              Left D-pad up-zone action; likewise --left-right/--left-down/--left-left.
      --right-up ACTION             Right D-pad up-zone action; likewise --right-right/--right-down/--right-left.
      --left-deadzone N             Left D-pad center deadzone from 0..<1.
      --right-deadzone N            Right D-pad center deadzone from 0..<1.
      --left-layout LAYOUT          radial-four, four-corners, horizontal-two, vertical-two, or grid-nine.
      --right-layout LAYOUT         Set the right button-zone layout.
      --gyro on|off                 Enable gyro-to-mouse aiming (off by default).
      --gyro-activation MODE        right-grip, left-grip, either-grip, either-pad, or always.
      --gyro-sensitivity N          Mouse points per degree, 0.1...40.
      --gyro-vertical-scale N       Vertical sensitivity multiplier, 0.1...4.
      --gyro-horizontal-scale N     Horizontal sensitivity multiplier, 0.1...8 (default 2.5).
      --gyro-holding-angle N        Controller pitch: 0° flat through 90° upright.
      --gyro-horizontal-tilt on|off Use side-to-side tilt instead of turning for horizontal aiming.
      --gyro-invert-horizontal on|off
      --gyro-invert-vertical on|off  Reverse the corresponding gyro mouse direction.
      --gyro-smoothing N            Gyro smoothing strength, 0...1.
      --gyro-noise-threshold N      Stationary noise cutoff in degrees/second, 0...5.
      --left-grip ACTION|none       Hold a key or mouse button on left grip contact.
      --right-grip ACTION|none      Likewise for the right grip (contact, not squeeze force).
      --left-grid-POSITION ACTION   Set a 3×3 action: top-left, top, top-right, left, center,
                                    right, bottom-left, bottom, or bottom-right. Right side also supported.
      --tap-max-ms N                Tap duration for both pads, 1...5000 ms.
      --tap-max-movement N          Tap movement for both pads, 0...100000 raw units.
      --duration SECONDS            Stop after a finite duration; otherwise run until Control-C.
      --observe-only                Parse/log actions without posting mouse, scroll, or key events.
      --verbose                     Print resolved actions.
      --dry-run                     Show permissions, device, and configuration without opening HID.
      -h, --help                    Show this help.

    Keys:
      Letters, digits, up/down/left/right, space, return, tab, escape, delete, shift,
      control, option, command, F1–F4, or a raw macOS virtual key code written as code:N.
      Any button zone, assigned rear button, or grip can instead use mouse-left or mouse-right.
      Rear bindings are configured through rearButtons.l4/l5/r4/r5 in --config or saved
      profiles. Missing/null bindings mean None; assigned outputs are held until release.

    Examples:
      scripts/paddr.sh
      scripts/paddr.sh --left-mode dpad --left-up w --left-right d --left-down s --left-left a
      scripts/paddr.sh --left-mode dpad --left-up mouse-left --left-down mouse-right
      scripts/paddr.sh --right-mode mouse --right-sensitivity 1.5 --right-tap space
      scripts/paddr.sh --gyro on --gyro-activation right-grip --left-grip mouse-right

    Safety:
      Puck/dongle mode only. Paddr opens IOHID without seizing it and has no feature-report API;
      it never changes lizard mode, IMU, haptics, rumble, firmware, or Apple's native gamepad mapping.
      Gyro requires fresh motion reports already available from the puck. Hold still for
      calibration, then release and retouch the activation input. Game acceptance varies.
    """
}

private func parse(_ rawArguments: [String]) throws -> CLIOptions {
    let parsed = try CLICommandLineParser.parse(rawArguments)
    if parsed.showHelp {
        var options = CLIOptions()
        options.showHelp = true
        return options
    }

    let profileStore = ConfigurationProfileStoreClient(
        url: parsed.configurationURL ?? parsed.profileStoreURL
    )
    let baseConfiguration: PaddrConfiguration
    let profileDocument: ConfigurationProfileDocument?
    if parsed.configurationURL != nil {
        let loaded = try profileStore.loadInput()
        baseConfiguration = loaded.configuration
        profileDocument = loaded.profileDocument
    } else {
        let loaded = try profileStore.load()
        profileDocument = loaded.document
        baseConfiguration = loaded.document.activeProfile?.configuration ?? .default
        if let diagnostic = loaded.diagnostic {
            fputs("Warning: \(diagnostic)\n", stderr)
        }
    }

    var options = CLIOptions(
        configuration: try parsed.applyingOverrides(to: baseConfiguration)
    )
    options.configurationURL = parsed.configurationURL
    options.profileStoreURL = parsed.profileStoreURL
    options.profileStore = profileStore
    options.profileDocument = profileDocument
    options.writeConfigurationURL = parsed.writeConfigurationURL
    options.listProfiles = parsed.listProfiles
    options.selectProfile = parsed.selectProfile
    options.duration = parsed.duration
    options.dryRun = parsed.dryRun
    options.observeOnly = parsed.observeOnly
    options.verbose = parsed.verbose
    options.showConfiguration = parsed.showConfiguration
    return options
}

private func printConfiguration(_ configuration: PaddrConfiguration) throws {
    FileHandle.standardOutput.write(try ConfigurationStore.encoded(configuration))
}

private func printProfiles(_ document: ConfigurationProfileDocument) {
    for profile in document.profiles {
        let marker = profile.id == document.activeProfileID ? "*" : " "
        print("\(marker)\t\(profile.name)\t\(profile.id.rawValue)")
    }
}

private func canonicalDocument(
    for configuration: PaddrConfiguration,
    preserving source: ConfigurationProfileDocument?
) throws -> ConfigurationProfileDocument {
    var document = source ?? .default
    if source == nil, configuration == PaddrConfiguration.formerCoupledDefault {
        document.builtInDefaultCenterTapTrackingMode = .coupled
    }
    guard let builtInDefaultConfiguration = document.profile(id: .default)?.configuration else {
        throw PaddrError.configuration("The built-in Default profile is unavailable.")
    }
    if document.activeProfileID == .default, configuration != builtInDefaultConfiguration {
        var candidate = "CLI configuration"
        var suffix = 2
        while document.profile(matching: candidate) != nil {
            candidate = "CLI configuration \(suffix)"
            suffix += 1
        }
        let profile = try document.createProfile(named: candidate, configuration: configuration)
        document.activeProfileID = profile.id
    } else {
        try document.replaceConfiguration(for: document.activeProfileID, with: configuration)
    }
    return document
}

private func run(_ options: CLIOptions) throws {
    let inputMonitoringGranted = Permissions.inputMonitoringAccess(requestingIfUndetermined: false) == .granted
    let accessibilityTrusted = Permissions.accessibilityTrusted(prompt: false)
    let lines = try CLIExecution.dryRunLines(
        configuration: options.configuration,
        inputMonitoringGranted: inputMonitoringGranted,
        accessibilityTrusted: accessibilityTrusted,
        probeDevice: { TritonHIDDevice.probe() }
    )
    if options.dryRun {
        for line in lines { print(line) }
        return
    }
    for line in lines.dropLast() { print(line) }
    if !options.observeOnly, !Permissions.accessibilityTrusted(prompt: true) {
        throw PaddrError.permission("Accessibility is required for mouse, scroll, and keyboard output. Grant it, then rerun.")
    }

    let stop = TrackpadStopToken()
    signal(SIGINT, SIG_IGN)
    signal(SIGTERM, SIG_IGN)
    let interruptSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
    let terminationSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
    interruptSource.setEventHandler { stop.requestStop() }
    terminationSource.setEventHandler { stop.requestStop() }
    interruptSource.resume()
    terminationSource.resume()
    defer {
        interruptSource.cancel()
        terminationSource.cancel()
    }

    print(options.observeOnly ? "Observing until stopped." : "Output enabled; press Control-C to stop.")
    let verbose = options.verbose
    let result = try CLIExecution.run(
        configuration: options.configuration,
        observeOnly: options.observeOnly,
        stopToken: stop,
        duration: options.duration,
        onAction: { action in
            if verbose { print("- \(action)") }
        },
        onCleanupDiagnostic: { diagnostic in
            FileHandle.standardError.write(Data("\(diagnostic)\n".utf8))
        }
    )
    let summary = result.summary
    print("Summary: reports=\(summary.reportCount), actions=\(summary.actionCount), featureReports=0")
}

do {
    let options = try parse(Array(CommandLine.arguments.dropFirst()))
    if options.showHelp {
        print(help())
        exit(0)
    }
    if options.listProfiles {
        guard let document = options.profileDocument else {
            throw PaddrError.configuration("Profile storage is unavailable.")
        }
        printProfiles(document)
        exit(0)
    }
    if let selector = options.selectProfile {
        guard var document = options.profileDocument, let store = options.profileStore else {
            throw PaddrError.configuration("Profile storage is unavailable.")
        }
        guard let profile = document.profile(matching: selector) else {
            throw PaddrError.configuration(
                "No profile matches \(selector). Use --list-profiles to see names and stable IDs."
            )
        }
        try document.activateProfile(id: profile.id)
        try store.save(document)
        print("Selected profile: \(profile.name) (\(profile.id.rawValue))")
        exit(0)
    }
    if let destination = options.writeConfigurationURL {
        guard let store = options.profileStore else {
            throw PaddrError.configuration("Profile storage is unavailable.")
        }
        let document = try canonicalDocument(
            for: options.configuration,
            preserving: options.profileDocument
        )
        try store.save(document, to: destination)
        print("Wrote profile document: \(destination.path)")
        exit(0)
    }
    if options.showConfiguration {
        try printConfiguration(options.configuration)
        exit(0)
    }
    try run(options)
} catch {
    fputs("Error: \(error)\n\n\(help())\n", stderr)
    exit(2)
}
