public enum OutputSource: String, CaseIterable, Hashable, Sendable {
    case leftPad
    case rightPad
    case rearL4, rearL5, rearR4, rearR5
    case leftGrip, rightGrip
    case gyro
}

public enum HeldOutput: Hashable, Sendable {
    case key(KeyBinding)
    case mouseButton(MouseButtonBinding)

    public static func == (lhs: HeldOutput, rhs: HeldOutput) -> Bool {
        switch (lhs, rhs) {
        case let (.key(left), .key(right)):
            left.keyCode == right.keyCode
        case let (.mouseButton(left), .mouseButton(right)):
            left == right
        case (.key, .mouseButton), (.mouseButton, .key):
            false
        }
    }

    public func hash(into hasher: inout Hasher) {
        switch self {
        case let .key(key):
            hasher.combine(0)
            hasher.combine(key.keyCode)
        case let .mouseButton(button):
            hasher.combine(1)
            hasher.combine(button)
        }
    }
}

public struct OutputArbiter: Sendable {
    private var owners: [HeldOutput: Set<OutputSource>] = [:]

    public init() {}

    public mutating func process(
        _ actions: [TrackpadOutputAction],
        from source: OutputSource
    ) -> [TrackpadOutputAction] {
        processFrame([(source, actions)])
    }

    /// Resolves one controller report as a single atomic ownership update across every
    /// input source. Shared bindings handed off between controls in the same frame stay
    /// continuously held regardless of source order, while distinct releases still precede
    /// distinct presses and real taps/motion remain intact.
    public mutating func processFrame(
        _ sourceActions: [(OutputSource, [TrackpadOutputAction])]
    ) -> [TrackpadOutputAction] {
        let initiallyHeld = Set(owners.keys)
        var releaseOrder: [HeldOutput] = []
        var releaseActions: [HeldOutput: TrackpadOutputAction] = [:]
        var pressOrder: [HeldOutput] = []
        var pressActions: [HeldOutput: TrackpadOutputAction] = [:]
        var taps: [(output: HeldOutput, down: TrackpadOutputAction, up: TrackpadOutputAction)] = []
        var continuousActions: [TrackpadOutputAction] = []

        for (source, actions) in sourceActions {
            var index = actions.startIndex
            while index < actions.endIndex {
                let action = actions[index]
                let nextIndex = actions.index(after: index)
                if let release = transition(for: action), !release.isPressed,
                   nextIndex < actions.endIndex,
                   let press = transition(for: actions[nextIndex]),
                   press.isPressed,
                   press.output == release.output,
                   owners[release.output, default: []].contains(source) {
                    index = actions.index(after: nextIndex)
                    continue
                }
                if let press = transition(for: action), press.isPressed,
                   nextIndex < actions.endIndex,
                   let release = transition(for: actions[nextIndex]),
                   !release.isPressed,
                   release.output == press.output {
                    taps.append((press.output, action, actions[nextIndex]))
                    index = actions.index(after: nextIndex)
                    continue
                }

                guard let transition = transition(for: action) else {
                    continuousActions.append(action)
                    index = nextIndex
                    continue
                }

                var currentOwners = owners[transition.output, default: []]
                if transition.isPressed {
                    if currentOwners.insert(source).inserted {
                        owners[transition.output] = currentOwners
                        if pressActions[transition.output] == nil {
                            pressOrder.append(transition.output)
                            pressActions[transition.output] = action
                        }
                    }
                } else {
                    if currentOwners.remove(source) != nil {
                        if currentOwners.isEmpty {
                            owners.removeValue(forKey: transition.output)
                        } else {
                            owners[transition.output] = currentOwners
                        }
                        if releaseActions[transition.output] == nil {
                            releaseOrder.append(transition.output)
                            releaseActions[transition.output] = action
                        }
                    }
                }
                index = nextIndex
            }
        }

        var emitted: [TrackpadOutputAction] = []
        for output in releaseOrder where initiallyHeld.contains(output) && owners[output] == nil {
            if let action = releaseActions[output] {
                emitted.append(action)
            }
        }
        for output in pressOrder where !initiallyHeld.contains(output) && owners[output] != nil {
            if let action = pressActions[output] {
                emitted.append(action)
            }
        }
        for tap in taps where !initiallyHeld.contains(tap.output) && owners[tap.output] == nil {
            emitted.append(tap.down)
            emitted.append(tap.up)
        }
        emitted.append(contentsOf: continuousActions)
        return emitted
    }

    public mutating func releaseAll() -> [TrackpadOutputAction] {
        let releases = owners.keys.sorted(by: Self.isOrderedBefore).map(Self.releaseAction)
        owners.removeAll(keepingCapacity: true)
        return releases
    }

    private func transition(for action: TrackpadOutputAction) -> (output: HeldOutput, isPressed: Bool)? {
        switch action {
        case let .key(key, isPressed): return (.key(key), isPressed)
        case let .mouseButton(button, isPressed): return (.mouseButton(button), isPressed)
        case .mouseMove, .scroll: return nil
        }
    }

    private static func releaseAction(for output: HeldOutput) -> TrackpadOutputAction {
        switch output {
        case let .key(key): return .key(key, isPressed: false)
        case let .mouseButton(button): return .mouseButton(button, isPressed: false)
        }
    }

    private static func isOrderedBefore(_ lhs: HeldOutput, _ rhs: HeldOutput) -> Bool {
        sortKey(lhs) < sortKey(rhs)
    }

    private static func sortKey(_ output: HeldOutput) -> String {
        switch output {
        case let .key(key): return "key:\(key.keyCode)"
        case let .mouseButton(button): return "mouse:\(button.rawValue)"
        }
    }
}
