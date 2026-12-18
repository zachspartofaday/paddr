import Foundation
import PaddrCore

package struct ParsedCLIRequest: Sendable {
    package var showHelp = false
    package var configurationURL: URL?
    package var profileStoreURL: URL?
    package var writeConfigurationURL: URL?
    package var listProfiles = false
    package var selectProfile: String?
    package var duration: CLIDuration?
    package var dryRun = false
    package var observeOnly = false
    package var verbose = false
    package var showConfiguration = false
    package var overrides: [@Sendable (inout PaddrConfiguration) -> Void] = []

    package init(showHelp: Bool = false) {
        self.showHelp = showHelp
    }

    package func applyingOverrides(to base: PaddrConfiguration) throws -> PaddrConfiguration {
        var configuration = base
        for override in overrides {
            override(&configuration)
        }
        return try configuration.validated()
    }
}

package enum CLICommandLineParser {
    package static func parse(_ rawArguments: [String]) throws -> ParsedCLIRequest {
        var args = rawArguments
        if args.first == "--" { args.removeFirst() }

        var request = ParsedCLIRequest()
        var hasRuntimeOrMappingOption = false
        var seenOptions: Set<String> = []

        func url(_ path: String) -> URL {
            URL(fileURLWithPath: NSString(string: path).expandingTildeInPath)
        }

        func parseDouble(_ raw: String, option: String) throws -> Double {
            guard let value = Double(raw), value.isFinite else {
                throw PaddrError.configuration("\(option) requires a finite number.")
            }
            return value
        }

        func parseToggle(_ raw: String, option: String) throws -> Bool {
            switch raw.lowercased() {
            case "on": true
            case "off": false
            default: throw PaddrError.configuration("\(option) requires on or off.")
            }
        }

        func recordOption(_ option: String) throws {
            guard seenOptions.insert(option).inserted else {
                throw PaddrError.configuration("\(option) may only be specified once.")
            }
        }

        func addPadOverride(_ side: PadSide, _ update: @escaping @Sendable (inout PadConfiguration) -> Void) {
            hasRuntimeOrMappingOption = true
            request.overrides.append { configuration in
                if side == .left { update(&configuration.left) }
                else { update(&configuration.right) }
            }
        }

        var index = 0
        while index < args.count {
            let argument = args[index]
            func nextValue() throws -> String {
                index += 1
                guard index < args.count else {
                    throw PaddrError.configuration("\(argument) requires a value.")
                }
                return args[index]
            }

            if argument == "-h" || argument == "--help" {
                return ParsedCLIRequest(showHelp: true)
            }
            try recordOption(argument)

            switch argument {
            case "--dry-run":
                hasRuntimeOrMappingOption = true
                request.dryRun = true
            case "--observe-only":
                hasRuntimeOrMappingOption = true
                request.observeOnly = true
            case "--verbose":
                hasRuntimeOrMappingOption = true
                request.verbose = true
            case "--show-config":
                hasRuntimeOrMappingOption = true
                request.showConfiguration = true
            case "--list-profiles":
                request.listProfiles = true
            case "--select-profile":
                request.selectProfile = try nextValue()
            case "--profile-store":
                request.profileStoreURL = url(try nextValue())
            case "--config":
                request.configurationURL = url(try nextValue())
            case "--write-config":
                hasRuntimeOrMappingOption = true
                request.writeConfigurationURL = url(try nextValue())
            case "--duration":
                hasRuntimeOrMappingOption = true
                request.duration = try CLIDuration(argument: nextValue())
            case "--tap-max-ms":
                hasRuntimeOrMappingOption = true
                let value = try parseDouble(nextValue(), option: argument)
                request.overrides.append { configuration in
                    configuration.left.tapMaximumMilliseconds = value
                    configuration.right.tapMaximumMilliseconds = value
                }
            case "--tap-max-movement":
                hasRuntimeOrMappingOption = true
                let value = try parseDouble(nextValue(), option: argument)
                request.overrides.append { configuration in
                    configuration.left.tapMaximumMovement = value
                    configuration.right.tapMaximumMovement = value
                }
            case "--gyro":
                hasRuntimeOrMappingOption = true
                let value = try parseToggle(nextValue(), option: argument)
                request.overrides.append { $0.gyro.enabled = value }
            case "--gyro-activation":
                hasRuntimeOrMappingOption = true
                guard let activation = GyroActivation(rawValue: try nextValue()) else {
                    throw PaddrError.configuration(
                        "\(argument) requires right-grip, left-grip, either-grip, either-pad, or always."
                    )
                }
                request.overrides.append { $0.gyro.activation = activation }
            case "--gyro-sensitivity":
                hasRuntimeOrMappingOption = true
                let value = try parseDouble(nextValue(), option: argument)
                request.overrides.append { $0.gyro.sensitivity = value }
            case "--gyro-vertical-scale":
                hasRuntimeOrMappingOption = true
                let value = try parseDouble(nextValue(), option: argument)
                request.overrides.append { $0.gyro.verticalScale = value }
            case "--gyro-horizontal-scale":
                hasRuntimeOrMappingOption = true
                let value = try parseDouble(nextValue(), option: argument)
                request.overrides.append { $0.gyro.horizontalScale = value }
            case "--gyro-holding-angle":
                hasRuntimeOrMappingOption = true
                let value = try parseDouble(nextValue(), option: argument)
                request.overrides.append { $0.gyro.holdingAngleDegrees = value }
            case "--gyro-horizontal-tilt":
                hasRuntimeOrMappingOption = true
                let value = try parseToggle(nextValue(), option: argument)
                request.overrides.append { $0.gyro.horizontalUsesTilt = value }
            case "--gyro-invert-horizontal":
                hasRuntimeOrMappingOption = true
                let value = try parseToggle(nextValue(), option: argument)
                request.overrides.append { $0.gyro.invertHorizontal = value }
            case "--gyro-invert-vertical":
                hasRuntimeOrMappingOption = true
                let value = try parseToggle(nextValue(), option: argument)
                request.overrides.append { $0.gyro.invertVertical = value }
            case "--gyro-smoothing":
                hasRuntimeOrMappingOption = true
                let value = try parseDouble(nextValue(), option: argument)
                request.overrides.append { $0.gyro.smoothing = value }
            case "--gyro-noise-threshold":
                hasRuntimeOrMappingOption = true
                let value = try parseDouble(nextValue(), option: argument)
                request.overrides.append { $0.gyro.noiseThreshold = value }
            case "--left-grip", "--right-grip":
                hasRuntimeOrMappingOption = true
                let raw = try nextValue()
                let binding: String? = raw.lowercased() == "none" ? nil : raw
                let isLeft = argument == "--left-grip"
                request.overrides.append { configuration in
                    if isLeft { configuration.gripTouch.left = binding }
                    else { configuration.gripTouch.right = binding }
                }
            case "--left-mode", "--right-mode":
                let side: PadSide = argument.hasPrefix("--left") ? .left : .right
                guard let mode = PadMode(rawValue: try nextValue()) else {
                    throw PaddrError.configuration("\(argument) requires disabled, mouse, scroll, or dpad.")
                }
                addPadOverride(side) { $0.mode = mode }
            case "--left-sensitivity", "--right-sensitivity":
                let side: PadSide = argument.hasPrefix("--left") ? .left : .right
                let value = try parseDouble(nextValue(), option: argument)
                addPadOverride(side) { $0.sensitivity = value }
            case "--left-mouse-acceleration", "--right-mouse-acceleration":
                let side: PadSide = argument.hasPrefix("--left") ? .left : .right
                let value = try parseDouble(nextValue(), option: argument)
                addPadOverride(side) {
                    $0.mouseAcceleration = value
                    $0.mouseAccelerationEnabled = value > 0
                }
            case "--left-pointer-smoothing", "--right-pointer-smoothing":
                let side: PadSide = argument.hasPrefix("--left") ? .left : .right
                let value = try parseToggle(nextValue(), option: argument)
                addPadOverride(side) { $0.pointerSmoothingEnabled = value }
            case "--left-smoothing-strength", "--right-smoothing-strength":
                let side: PadSide = argument.hasPrefix("--left") ? .left : .right
                let value = try parseDouble(nextValue(), option: argument)
                addPadOverride(side) { $0.pointerSmoothingStrength = value }
            case "--left-scroll-sensitivity", "--right-scroll-sensitivity":
                let side: PadSide = argument.hasPrefix("--left") ? .left : .right
                let value = try parseDouble(nextValue(), option: argument)
                guard ConfigurationLimits.scrollSensitivity.contains(value) else {
                    throw PaddrError.configuration("\(argument) must be between 0 and 1.")
                }
                addPadOverride(side) { $0.scrollSensitivity = value }
            case "--left-mouse-deadzone", "--right-mouse-deadzone":
                let side: PadSide = argument.hasPrefix("--left") ? .left : .right
                let value = try parseDouble(nextValue(), option: argument)
                addPadOverride(side) { $0.mouseDeadzone = value }
            case "--left-center-tap-tracking", "--right-center-tap-tracking":
                let side: PadSide = argument.hasPrefix("--left") ? .left : .right
                guard let mode = CenterTapTrackingMode(rawValue: try nextValue()) else {
                    throw PaddrError.configuration(
                        "\(argument) requires coupled or decoupled. Use coupled to make the tap radius a pointer dead zone, or decoupled to track inside it."
                    )
                }
                addPadOverride(side) { $0.centerTapTrackingMode = mode }
            case "--left-tap-stabilization", "--right-tap-stabilization":
                let side: PadSide = argument.hasPrefix("--left") ? .left : .right
                let value = try parseToggle(nextValue(), option: argument)
                addPadOverride(side) { $0.tapStabilizationEnabled = value }
            case "--left-tap-tolerance", "--right-tap-tolerance":
                let side: PadSide = argument.hasPrefix("--left") ? .left : .right
                let value = try parseDouble(nextValue(), option: argument)
                addPadOverride(side) { $0.tapStabilizationThresholdPoints = value }
            case "--left-deadzone", "--right-deadzone":
                let side: PadSide = argument.hasPrefix("--left") ? .left : .right
                let value = try parseDouble(nextValue(), option: argument)
                addPadOverride(side) { $0.dpadDeadzone = value }
            case "--left-layout", "--right-layout":
                let side: PadSide = argument.hasPrefix("--left") ? .left : .right
                guard let layout = PadZoneLayout(rawValue: try nextValue()) else {
                    throw PaddrError.configuration(
                        "\(argument) requires radial-four, four-corners, horizontal-two, vertical-two, or grid-nine."
                    )
                }
                addPadOverride(side) { $0.zoneLayout = layout }
            case "--left-tap", "--right-tap":
                let side: PadSide = argument.hasPrefix("--left") ? .left : .right
                let key = try nextValue()
                let resolved: String? = key.lowercased() == "none" ? nil : key
                addPadOverride(side) { $0.tapKey = resolved }
            case "--left-up", "--left-right", "--left-down", "--left-left",
                 "--right-up", "--right-right", "--right-down", "--right-left":
                let side: PadSide = argument.hasPrefix("--left") ? .left : .right
                let direction = argument.split(separator: "-").last.map(String.init) ?? ""
                let key = try nextValue()
                addPadOverride(side) { pad in
                    switch direction {
                    case "up": pad.dpadKeys.up = key
                    case "right": pad.dpadKeys.right = key
                    case "down": pad.dpadKeys.down = key
                    default: pad.dpadKeys.left = key
                    }
                }
            case "--left-grid-top-left", "--left-grid-top", "--left-grid-top-right",
                 "--left-grid-left", "--left-grid-center", "--left-grid-right",
                 "--left-grid-bottom-left", "--left-grid-bottom", "--left-grid-bottom-right",
                 "--right-grid-top-left", "--right-grid-top", "--right-grid-top-right",
                 "--right-grid-left", "--right-grid-center", "--right-grid-right",
                 "--right-grid-bottom-left", "--right-grid-bottom", "--right-grid-bottom-right":
                let side: PadSide = argument.hasPrefix("--left") ? .left : .right
                let prefix = side == .left ? "--left-grid-" : "--right-grid-"
                let position = String(argument.dropFirst(prefix.count))
                let key = try nextValue()
                addPadOverride(side) { pad in
                    switch position {
                    case "top-left": pad.gridKeys.topLeft = key
                    case "top": pad.gridKeys.top = key
                    case "top-right": pad.gridKeys.topRight = key
                    case "left": pad.gridKeys.left = key
                    case "center": pad.gridKeys.center = key
                    case "right": pad.gridKeys.right = key
                    case "bottom-left": pad.gridKeys.bottomLeft = key
                    case "bottom": pad.gridKeys.bottom = key
                    default: pad.gridKeys.bottomRight = key
                    }
                }
            default:
                throw PaddrError.configuration("Unknown option: \(argument)")
            }
            index += 1
        }

        if request.listProfiles, request.selectProfile != nil {
            throw PaddrError.configuration(
                "--list-profiles and --select-profile are mutually exclusive."
            )
        }
        let isProfileOperation = request.listProfiles || request.selectProfile != nil
        if isProfileOperation {
            guard request.configurationURL == nil else {
                throw PaddrError.configuration(
                    "--config cannot be combined with profile operations; use --profile-store for canonical storage."
                )
            }
            guard !hasRuntimeOrMappingOption else {
                throw PaddrError.configuration(
                    "Profile list/select operations cannot be combined with runtime or mapping options."
                )
            }
        }
        if request.configurationURL != nil, request.profileStoreURL != nil {
            throw PaddrError.configuration(
                "--config and --profile-store cannot be combined."
            )
        }
        if request.dryRun, request.writeConfigurationURL != nil {
            throw PaddrError.configuration(
                "--dry-run and --write-config cannot be combined."
            )
        }
        if request.dryRun, request.showConfiguration {
            throw PaddrError.configuration(
                "--dry-run and --show-config cannot be combined."
            )
        }
        if request.writeConfigurationURL != nil, request.showConfiguration {
            throw PaddrError.configuration(
                "--write-config and --show-config cannot be combined."
            )
        }
        if request.writeConfigurationURL != nil,
           request.observeOnly || request.duration != nil || request.verbose {
            throw PaddrError.configuration(
                "--write-config cannot be combined with runtime execution options."
            )
        }

        return request
    }
}
