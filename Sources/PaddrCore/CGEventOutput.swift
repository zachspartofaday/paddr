#if canImport(ApplicationServices)
import ApplicationServices
#endif
#if canImport(CoreGraphics)
import CoreGraphics
#endif
#if canImport(IOKit)
import IOKit.hid
#endif
import Synchronization

public enum Permissions {
    public static func accessibilityTrusted(prompt: Bool) -> Bool {
        #if canImport(ApplicationServices)
        let options = ["AXTrustedCheckOptionPrompt": prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
        #else
        return false
        #endif
    }

    /// Input Monitoring (TCC ListenEvent) covers receiving puck HID reports. The native system
    /// prompt exists only while the state is undetermined; once denied, only System Settings can
    /// re-enable it, so callers must route a denied request to Settings instead of re-prompting.
    public static func inputMonitoringAccess(requestingIfUndetermined request: Bool) -> InputMonitoringAccess {
        #if canImport(IOKit)
        switch IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) {
        case kIOHIDAccessTypeGranted:
            return .granted
        case kIOHIDAccessTypeDenied:
            return .denied
        default:
            guard request else { return .undetermined }
            // The prompt is asynchronous: a false return means "answer pending", not denied.
            return IOHIDRequestAccess(kIOHIDRequestTypeListenEvent) ? .granted : .undetermined
        }
        #else
        return .denied
        #endif
    }
}

public enum InputMonitoringAccess: Equatable, Sendable {
    case granted
    case denied
    case undetermined
}

public protocol TrackpadOutputDispatching: Sendable {
    /// For a singleton input, throws before posting that action. A successful singleton return
    /// means the action was posted. Callers that need partial-batch accounting dispatch singly.
    func dispatch(_ actions: [TrackpadOutputAction]) throws
    /// Dispatches a single action only while `shouldAdmit()` remains true immediately before
    /// posting. Returns `false` if admission was revoked before posting so callers do not
    /// record unposted obligations.
    func dispatch(_ action: TrackpadOutputAction, shouldAdmit: () -> Bool) throws -> Bool
    /// Forget subpoint motion at an output/controller epoch boundary.
    func resetMouseMotion()
}

public extension TrackpadOutputDispatching {
    func dispatch(_ action: TrackpadOutputAction, shouldAdmit: () -> Bool) throws -> Bool {
        guard shouldAdmit() else { return false }
        try dispatch([action])
        return true
    }

    func resetMouseMotion() {}
}

#if canImport(CoreGraphics)
enum CGEventRequest: Equatable, Sendable {
    enum MouseKind: Equatable, Sendable {
        case moved
        case leftDragged
        case rightDragged
        case leftDown
        case leftUp
        case rightDown
        case rightUp
    }

    case mouse(
        kind: MouseKind, button: MouseButtonBinding, x: Double, y: Double,
        deltaX: Int64 = 0, deltaY: Int64 = 0
    )
    case scroll(horizontal: Int32, vertical: Int32)
    case key(code: UInt16, isPressed: Bool)
}
#endif

public final class CGEventOutput: TrackpadOutputDispatching, Sendable {
    private struct MouseState: Sendable {
        var heldButtons: Set<MouseButtonBinding> = []
        var deltaRemainder = SIMD2<Double>(repeating: 0)
    }

    private let mouseState = Mutex(MouseState())
    #if canImport(CoreGraphics)
    private let currentMouseLocation: @Sendable () -> CGPoint?
    private let postEvent: @Sendable (CGEventRequest) throws -> Void
    #endif

    public init() {
        #if canImport(CoreGraphics)
        currentMouseLocation = { CGEvent(source: nil)?.location }
        postEvent = Self.postLiveEvent
        #endif
    }

    #if canImport(CoreGraphics)
    init(currentMouseLocation: @escaping @Sendable () -> CGPoint?) {
        self.currentMouseLocation = currentMouseLocation
        postEvent = Self.postLiveEvent
    }

    init(
        currentMouseLocation: @escaping @Sendable () -> CGPoint?,
        postEvent: @escaping @Sendable (CGEventRequest) throws -> Void
    ) {
        self.currentMouseLocation = currentMouseLocation
        self.postEvent = postEvent
    }
    #endif

    public func dispatch(_ actions: [TrackpadOutputAction]) throws {
        try mouseState.withLock { state in
            for action in actions {
                _ = try dispatchAction(action, state: &state, shouldAdmit: { true })
            }
        }
    }

    public func dispatch(
        _ action: TrackpadOutputAction,
        shouldAdmit: () -> Bool
    ) throws -> Bool {
        try mouseState.withLock { state in
            try dispatchAction(action, state: &state, shouldAdmit: shouldAdmit)
        }
    }

    private func dispatchAction(
        _ action: TrackpadOutputAction,
        state: inout MouseState,
        shouldAdmit: () -> Bool
    ) throws -> Bool {
        switch action {
        case let .mouseMove(dx, dy):
            return try postMouseMove(dx: dx, dy: dy, state: &state, shouldAdmit: shouldAdmit)
        case let .mouseButton(button, isPressed):
            guard try postMouseButton(button, isPressed: isPressed, shouldAdmit: shouldAdmit) else {
                return false
            }
            if isPressed {
                state.heldButtons.insert(button)
            } else {
                state.heldButtons.remove(button)
            }
            return true
        case let .scroll(dx, dy):
            return try postScroll(dx: dx, dy: dy, shouldAdmit: shouldAdmit)
        case let .key(key, isPressed):
            return try postKey(key, isPressed: isPressed, shouldAdmit: shouldAdmit)
        }
    }

    public func resetMouseMotion() {
        mouseState.withLock { $0.deltaRemainder = .zero }
    }

    private func postMouseButton(
        _ button: MouseButtonBinding,
        isPressed: Bool,
        shouldAdmit: () -> Bool
    ) throws -> Bool {
        #if canImport(CoreGraphics)
        let location = currentMouseLocation()
        guard shouldAdmit() else { return false }
        guard let location else {
            let transition = isPressed ? "down" : "up"
            throw PaddrError.output(
                "Could not determine the mouse location for a \(button.rawValue) mouse-button \(transition) event."
            )
        }
        let kind: CGEventRequest.MouseKind
        switch (button, isPressed) {
        case (.left, true): kind = .leftDown
        case (.left, false): kind = .leftUp
        case (.right, true): kind = .rightDown
        case (.right, false): kind = .rightUp
        }
        try postEvent(.mouse(
            kind: kind,
            button: button,
            x: location.x,
            y: location.y
        ))
        return true
        #else
        throw PaddrError.output("CoreGraphics output is unavailable.")
        #endif
    }

    private func postMouseMove(
        dx: Double,
        dy: Double,
        state: inout MouseState,
        shouldAdmit: () -> Bool
    ) throws -> Bool {
        #if canImport(CoreGraphics)
        guard dx.isFinite, dy.isFinite,
              abs(dx) < Double(Int64.max) / 2, abs(dy) < Double(Int64.max) / 2 else {
            throw PaddrError.output("Mouse movement must be finite and within the supported range.")
        }
        guard dx != 0 || dy != 0 else { return shouldAdmit() }
        let current = currentMouseLocation()
        guard shouldAdmit() else { return false }
        guard let current else { return true }
        let destination = CGPoint(x: current.x + dx, y: current.y + dy)
        guard destination.x.isFinite, destination.y.isFinite else {
            throw PaddrError.output("Mouse destination must be finite.")
        }
        let accumulated = state.deltaRemainder + SIMD2(dx, dy)
        let deltaX = Int64(accumulated.x.rounded(.towardZero))
        let deltaY = Int64(accumulated.y.rounded(.towardZero))
        let kind = Self.mouseMovementKind(heldButtons: state.heldButtons)
        let button: MouseButtonBinding = state.heldButtons.contains(.right) && !state.heldButtons.contains(.left)
            ? .right
            : .left
        try postEvent(.mouse(
            kind: kind,
            button: button,
            x: destination.x,
            y: destination.y,
            deltaX: deltaX,
            deltaY: deltaY
        ))
        state.deltaRemainder = accumulated - SIMD2(Double(deltaX), Double(deltaY))
        return true
        #else
        throw PaddrError.output("CoreGraphics output is unavailable.")
        #endif
    }

    private func postScroll(
        dx: Double,
        dy: Double,
        shouldAdmit: () -> Bool
    ) throws -> Bool {
        #if canImport(CoreGraphics)
        guard dx.isFinite, dy.isFinite else {
            throw PaddrError.output("Scroll output must be finite.")
        }
        guard dx != 0 || dy != 0 else { return shouldAdmit() }
        guard shouldAdmit() else { return false }
        try postEvent(.scroll(
            horizontal: Self.clampedScrollValue(dx),
            vertical: Self.clampedScrollValue(dy)
        ))
        return true
        #else
        throw PaddrError.output("CoreGraphics output is unavailable.")
        #endif
    }

    public static func clampedScrollValue(_ value: Double) -> Int32 {
        guard value.isFinite else { return 0 }
        let rounded = value.rounded()
        if rounded >= Double(Int32.max) { return Int32.max }
        if rounded <= Double(Int32.min) { return Int32.min }
        return Int32(rounded)
    }

    private func postKey(
        _ key: KeyBinding,
        isPressed: Bool,
        shouldAdmit: () -> Bool
    ) throws -> Bool {
        #if canImport(CoreGraphics)
        guard shouldAdmit() else { return false }
        try postEvent(.key(code: key.keyCode, isPressed: isPressed))
        return true
        #else
        throw PaddrError.output("CoreGraphics output is unavailable.")
        #endif
    }

    #if canImport(CoreGraphics)
    static func mouseMovementKind(
        heldButtons: Set<MouseButtonBinding>
    ) -> CGEventRequest.MouseKind {
        if heldButtons.contains(.left) { return .leftDragged }
        if heldButtons.contains(.right) { return .rightDragged }
        return .moved
    }

    private static func postLiveEvent(_ request: CGEventRequest) throws {
        let event = try makeLiveEvent(request)
        event.post(tap: .cghidEventTap)
    }

    /// The same event construction used for live output, exposed internally for field tests.
    static func makeLiveEvent(_ request: CGEventRequest) throws -> CGEvent {
        let source = CGEventSource(stateID: .hidSystemState)
        let event: CGEvent?
        switch request {
        case let .mouse(kind, button, x, y, deltaX, deltaY):
            let eventType: CGEventType
            switch kind {
            case .moved: eventType = .mouseMoved
            case .leftDragged: eventType = .leftMouseDragged
            case .rightDragged: eventType = .rightMouseDragged
            case .leftDown: eventType = .leftMouseDown
            case .leftUp: eventType = .leftMouseUp
            case .rightDown: eventType = .rightMouseDown
            case .rightUp: eventType = .rightMouseUp
            }
            event = CGEvent(
                mouseEventSource: source,
                mouseType: eventType,
                mouseCursorPosition: CGPoint(x: x, y: y),
                mouseButton: button == .left ? .left : .right
            )
            // Preserve absolute desktop placement while captured mouse consumers read
            // device-relative deltas, even at screen edges or after game recentering.
            event?.setIntegerValueField(.mouseEventDeltaX, value: deltaX)
            event?.setIntegerValueField(.mouseEventDeltaY, value: deltaY)
        case let .scroll(horizontal, vertical):
            event = CGEvent(
                scrollWheelEvent2Source: source,
                units: .pixel,
                wheelCount: 2,
                wheel1: vertical,
                wheel2: horizontal,
                wheel3: 0
            )
        case let .key(code, isPressed):
            event = CGEvent(
                keyboardEventSource: source,
                virtualKey: CGKeyCode(code),
                keyDown: isPressed
            )
        }
        guard let event else { throw PaddrError.output("Could not create a CGEvent output event.") }
        return event
    }
    #endif
}
