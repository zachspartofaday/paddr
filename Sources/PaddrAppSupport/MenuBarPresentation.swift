import Foundation

public enum MenuBarTintRole: Equatable, Sendable {
    case active
    case warning
    case none
}

public struct MenuBarPresentation: Equatable, Sendable {
    public let outputSummary: String
    public let controllerSummary: String
    public let puckSummary: String
    public let profileSummary: String
    public let accessibilityLabel: String
    public let symbolName: String
    public let usesTemplateImage: Bool
    public let tintRole: MenuBarTintRole

    public init(
        output: PaddrOutputReadiness,
        controllerConnected: Bool,
        puckConnected: Bool,
        profileName: String
    ) {
        let outputValue: String = switch output {
        case .active: String(localized: "Active")
        case .releasing: String(localized: "Releasing")
        case .waiting: String(localized: "Waiting")
        case .idle: String(localized: "Off")
        }

        let controllerValue = controllerConnected
            ? String(localized: "Connected")
            : String(localized: "Not found")
        let puckValue = puckConnected
            ? String(localized: "Connected")
            : String(localized: "Not found")

        outputSummary = String(
            localized: "Output: \(outputValue)",
            comment: "Status-menu summary for mapped output"
        )
        controllerSummary = String(
            localized: "Controller: \(controllerValue)",
            comment: "Status-menu summary for controller connection"
        )
        puckSummary = String(
            localized: "Puck: \(puckValue)",
            comment: "Status-menu summary for the puck"
        )
        profileSummary = String(
            localized: "Profile: \(profileName)",
            comment: "Status-menu summary for the active profile; the argument is its user-visible name"
        )
        accessibilityLabel = String(
            localized: "Paddr. \(outputSummary). \(controllerSummary). \(puckSummary). \(profileSummary).",
            comment: "Menu-bar status item summary in output, controller, puck, profile order"
        )
        symbolName = switch output {
        case .releasing: "arrow.down.circle.fill"
        case .active: "hand.point.up.left.fill"
        case .waiting: "hourglass.circle.fill"
        case .idle: "hand.point.up.left"
        }
        let isEnabled = output == .active || output == .waiting
        usesTemplateImage = !isEnabled
        tintRole = if !isEnabled {
            .none
        } else if controllerConnected && output == .active {
            .active
        } else {
            .warning
        }
    }

    public init(
        isEnabled: Bool,
        isRunning: Bool,
        isReleasingOutput: Bool,
        controllerConnected: Bool,
        puckConnected: Bool,
        profileName: String
    ) {
        let output: PaddrOutputReadiness = if isRunning {
            .active
        } else if isReleasingOutput {
            .releasing
        } else if isEnabled {
            .waiting
        } else {
            .idle
        }
        self.init(
            output: output,
            controllerConnected: controllerConnected,
            puckConnected: puckConnected,
            profileName: profileName
        )
    }
}

/// Tracks the last applied menu-bar icon presentation and whether the status menu
/// is currently open so background updates do not rebuild icons or closed menus.
public struct MenuBarUpdateState: Equatable, Sendable {
    public private(set) var lastIconPresentation: MenuBarPresentation?
    public private(set) var isMenuOpen = false

    public init() {}

    public mutating func update(
        for presentation: MenuBarPresentation
    ) -> (shouldUpdateIcon: Bool, shouldRebuildMenu: Bool) {
        let shouldUpdateIcon = presentation != lastIconPresentation
        if shouldUpdateIcon {
            lastIconPresentation = presentation
        }
        return (shouldUpdateIcon, isMenuOpen)
    }

    public mutating func menuWillOpen() {
        isMenuOpen = true
    }

    public mutating func menuDidClose() {
        isMenuOpen = false
    }
}
