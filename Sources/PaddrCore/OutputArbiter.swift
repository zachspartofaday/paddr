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
    /// continuously held regardless of source order, while surviving button edges, taps,
    /// and continuous motion preserve their exact relative source ordering.
    public mutating func processFrame(
        _ sourceActions: [(OutputSource, [TrackpadOutputAction])]
    ) -> [TrackpadOutputAction] {
        enum FrameItem {
            case transition(HeldOutput, isPressed: Bool, TrackpadOutputAction)
            case tap(HeldOutput, TrackpadOutputAction, TrackpadOutputAction)
            case continuous(TrackpadOutputAction)
        }

        let initiallyHeld = Set(owners.keys)
        var orderedItems: [FrameItem] = []
        var finalReleaseIndices: [HeldOutput: Int] = [:]

        // Pass 1: resolve end-of-frame ownership across all sources while recording
        // items in their exact original order.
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
                    orderedItems.append(.tap(press.output, action, actions[nextIndex]))
                    index = actions.index(after: nextIndex)
                    continue
                }

                guard let transition = transition(for: action) else {
                    orderedItems.append(.continuous(action))
                    index = nextIndex
                    continue
                }

                var currentOwners = owners[transition.output, default: []]
                if transition.isPressed {
                    if currentOwners.insert(source).inserted {
                        owners[transition.output] = currentOwners
                        orderedItems.append(.transition(transition.output, isPressed: true, action))
                    }
                } else {
                    if currentOwners.remove(source) != nil {
                        if currentOwners.isEmpty {
                            owners.removeValue(forKey: transition.output)
                            finalReleaseIndices[transition.output] = orderedItems.count
                        } else {
                            owners[transition.output] = currentOwners
                        }
                        orderedItems.append(.transition(transition.output, isPressed: false, action))
                    }
                }
                index = nextIndex
            }
        }

        // Pass 2: emit only edges that change physical held state, preserving exact
        // relative ordering between motion, taps, and unrelated button transitions.
        var emitted: [TrackpadOutputAction] = []
        var physicallyHeld = initiallyHeld
        for (itemIndex, item) in orderedItems.enumerated() {
            switch item {
            case let .transition(output, isPressed, action):
                if isPressed {
                    if !physicallyHeld.contains(output), owners[output] != nil {
                        physicallyHeld.insert(output)
                        emitted.append(action)
                    }
                } else {
                    if physicallyHeld.contains(output),
                       owners[output] == nil,
                       finalReleaseIndices[output] == itemIndex {
                        physicallyHeld.remove(output)
                        emitted.append(action)
                    }
                }
            case let .tap(output, down, up):
                if !physicallyHeld.contains(output), owners[output] == nil {
                    emitted.append(down)
                    emitted.append(up)
                }
            case let .continuous(action):
                emitted.append(action)
            }
        }
        return emitted
    }

    public mutating func releaseAll() -> [TrackpadOutputAction] {
        let releases = owners.keys.sorted(by: Self.isOrderedBefore).map(Self.releaseAction)
        owners.removeAll(keepingCapacity: true)
        return releases
    }

    var heldOutputs: [HeldOutput] {
        owners.keys.sorted(by: Self.isOrderedBefore)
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
