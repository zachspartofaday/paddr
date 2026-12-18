import PaddrAppSupport
import PaddrCore
import SwiftUI

/// Interactive sandbox for testing an unsaved mapping draft with live controller
/// input while real macOS output remains off. Never sends CGEvents or saves profiles.
struct MappingLabView: View {
    @Bindable var model: PaddrMenuModel

    private var controller: MappingLabController { model.mappingLab }
    private var snapshot: MappingLabSnapshot { controller.snapshot }

    var body: some View {
        PaddrAppearanceReader { appearance in
            VStack(alignment: .leading, spacing: PaddrStyle.Spacing.s4) {
                headerBanner(appearance: appearance)
                statusBanner(appearance: appearance)
                ScrollView {
                    VStack(alignment: .leading, spacing: PaddrStyle.Spacing.s4) {
                        HStack(alignment: .top, spacing: PaddrStyle.Spacing.s4) {
                            MappingLabPadCanvas(
                                title: "Left trackpad",
                                pad: snapshot.leftPad,
                                configuration: controller.draftConfiguration.left,
                                appearance: appearance
                            )
                            MappingLabPadCanvas(
                                title: "Right trackpad",
                                pad: snapshot.rightPad,
                                configuration: controller.draftConfiguration.right,
                                appearance: appearance
                            )
                        }
                        .frame(maxWidth: .infinity)

                        MappingLabTargetArena(
                            pointer: snapshot.pointer,
                            appearance: appearance,
                            onReset: { controller.resetTarget() }
                        )

                        hardwareAndHeldSection(appearance: appearance)
                        actionFeedSection(appearance: appearance)
                    }
                    .padding(.vertical, PaddrStyle.Spacing.s1)
                }
            }
            .padding(PaddrStyle.Inset.window)
            .frame(minWidth: 680, idealWidth: 780, minHeight: 620, idealHeight: 720)
            .background(PanelBackgroundView())
            .paddrTypography(.rowLabel)
            .foregroundStyle(PaddrStyle.textPrimary)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Live Mapping Lab")
        }
    }

    private func headerBanner(appearance: PaddrAppearance) -> some View {
        HStack(alignment: .center, spacing: PaddrStyle.Spacing.s4) {
            VStack(alignment: .leading, spacing: PaddrStyle.Spacing.s1) {
                HStack(spacing: PaddrStyle.Spacing.s2) {
                    Image(systemName: "shield.lefthalf.filled")
                        .foregroundStyle(PaddrStyle.action)
                        .accessibilityHidden(true)
                    Text("Live Mapping Lab")
                        .paddrTypography(.cardTitle)
                    Text("Draft Only · No Input Sent to macOS")
                        .paddrTypography(.caption)
                        .foregroundStyle(PaddrStyle.controlForeground)
                        .padding(.horizontal, PaddrStyle.Spacing.s2)
                        .padding(.vertical, 2)
                        .background(
                            Capsule(style: .continuous)
                                .fill(PaddrStyle.controlTint)
                        )
                        .paddrAccessibilityID("lab", "draft-badge")
                }
                Text(
                    model.hasUnsavedChanges
                        ? "Testing unsaved draft of \(model.activeProfile.name)"
                        : "Testing \(model.activeProfile.name)"
                )
                .paddrTypography(.caption)
                .foregroundStyle(PaddrStyle.textSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: PaddrStyle.Spacing.s2) {
                Button("Reset") { controller.resetTarget() }
                    .paddrActionButton(.secondary)
                    .paddrAccessibilityID("lab", "reset")
                Button("Done") { model.closeMappingLab() }
                    .paddrActionButton(.primary)
                    .keyboardShortcut(.cancelAction)
                    .paddrAccessibilityID("lab", "done")
            }
        }
        .padding(.horizontal, PaddrStyle.Inset.card)
        .padding(.vertical, PaddrStyle.Spacing.s3)
        .modifier(LabSurfaceStyle(appearance: appearance, usesGlass: true))
    }

    @ViewBuilder
    private func statusBanner(appearance: PaddrAppearance) -> some View {
        let info = statusSummary
        HStack(alignment: .center, spacing: PaddrStyle.Spacing.s3) {
            Label {
                Text(info.message)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: info.systemImage)
                    .accessibilityHidden(true)
            }
            .paddrTypography(.caption)
            .foregroundStyle(info.color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel("Live Mapping Lab summary")
            .accessibilityValue(Text(verbatim: controller.accessibilityLiveSummary))
            .paddrAccessibilityID("lab", "summary")
            if snapshot.blockers.contains(.gyroCalibrationNeeded), snapshot.isArmed {
                Button("Calibrate Lab Gyro") {
                    controller.requestGyroCalibration()
                }
                .paddrActionButton(.secondary)
                .fixedSize()
                .paddrAccessibilityID("lab", "calibrate-gyro")
            }
        }
        .padding(.horizontal, PaddrStyle.Inset.card)
        .padding(.vertical, PaddrStyle.Spacing.s2)
        .modifier(LabSurfaceStyle(appearance: appearance, usesGlass: false))
    }

    private var statusSummary: (systemImage: String, color: Color, message: LocalizedStringResource) {
        if !model.inputMonitoringGranted {
            return (
                "exclamationmark.shield",
                PaddrStyle.warningText,
                "Input Monitoring is needed to read your controller."
            )
        }
        if !controller.isControllerConnected, snapshot.reportCount == 0 {
            return (
                "gamecontroller",
                PaddrStyle.textSecondary,
                "Connect your controller through its puck to test live input."
            )
        }
        if let invalid = snapshot.blockers.first(where: {
            if case .invalidConfiguration = $0 { return true }
            return false
        }) {
            return (
                "exclamationmark.triangle.fill",
                PaddrStyle.errorText,
                "\(MappingLabController.blockerDescription(invalid))"
            )
        }
        if !snapshot.isArmed {
            let reasons = snapshot.blockers
                .filter(\.blocksArming)
                .map(MappingLabController.blockerDescription)
                .joined(separator: ", ")
            if reasons.isEmpty {
                return (
                    "hand.raised.fill",
                    PaddrStyle.warningText,
                    "Waiting for neutral controls before previewing output."
                )
            }
            return (
                "hand.raised.fill",
                PaddrStyle.warningText,
                "Waiting for neutral: \(reasons)."
            )
        }
        if let liveBlocker = snapshot.blockers.first {
            let symbol: String
            let color: Color
            switch liveBlocker {
            case .gyroCalibrating, .gyroAwaitingActivationRelease:
                symbol = "gyroscope"
                color = PaddrStyle.warningText
            case .gyroCalibrationNeeded, .gyroMotionUnavailable:
                symbol = "gyroscope"
                color = PaddrStyle.textSecondary
            default:
                symbol = "circle.dashed"
                color = PaddrStyle.textSecondary
            }
            return (symbol, color, "\(MappingLabController.blockerDescription(liveBlocker)).")
        }
        return (
            "checkmark.circle.fill",
            PaddrStyle.activeText,
            "Ready — touch pads, press rear buttons, touch grips, or move gyro to preview."
        )
    }

    private func hardwareAndHeldSection(appearance: PaddrAppearance) -> some View {
        VStack(alignment: .leading, spacing: PaddrStyle.Spacing.s3) {
            HStack(alignment: .top, spacing: PaddrStyle.Spacing.s4) {
                VStack(alignment: .leading, spacing: PaddrStyle.Spacing.s2) {
                    Text("Rear buttons & grips")
                        .paddrTypography(.sectionLabel)
                    PaddrWrappingHStack(
                        horizontalSpacing: PaddrStyle.Spacing.s2,
                        verticalSpacing: PaddrStyle.Spacing.s2
                    ) {
                        ForEach(RearButton.allCases, id: \.self) { button in
                            let pressed = snapshot.pressedRearButtons.contains(button)
                            let binding = controller.draftConfiguration.rearButtons[button]
                            labPill(
                                label: button.rawValue.uppercased(),
                                detail: binding,
                                active: pressed,
                                appearance: appearance
                            )
                        }
                        labPill(
                            label: "L Grip",
                            detail: controller.draftConfiguration.gripTouch.left,
                            active: snapshot.grips.leftTouched,
                            appearance: appearance
                        )
                        labPill(
                            label: "R Grip",
                            detail: controller.draftConfiguration.gripTouch.right,
                            active: snapshot.grips.rightTouched,
                            appearance: appearance
                        )
                        labPill(
                            label: "Gyro",
                            detail: gyroStatusLabel,
                            active: snapshot.gyroStatus == .active,
                            appearance: appearance
                        )
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: PaddrStyle.Spacing.s2) {
                    Text("Currently held (simulated)")
                        .paddrTypography(.sectionLabel)
                    if snapshot.heldOutputs.isEmpty {
                        Text("None")
                            .paddrTypography(.caption)
                            .foregroundStyle(PaddrStyle.textSecondary)
                            .paddrAccessibilityID("lab", "held-none")
                    } else {
                        PaddrWrappingHStack(
                            horizontalSpacing: PaddrStyle.Spacing.s2,
                            verticalSpacing: PaddrStyle.Spacing.s2
                        ) {
                            ForEach(snapshot.heldOutputs, id: \.self) { output in
                                Text(verbatim: output)
                                    .paddrTypography(.bindingPlate)
                                    .foregroundStyle(PaddrStyle.selectedZoneCaptionForeground)
                                    .padding(.horizontal, PaddrStyle.Spacing.s2)
                                    .padding(.vertical, 4)
                                    .background(
                                        RoundedRectangle(
                                            cornerRadius: PaddrStyle.Control.bindingPlateRadius,
                                            style: .continuous
                                        )
                                        .fill(PaddrStyle.selectedZoneCaptionFill)
                                    )
                            }
                        }
                        .paddrAccessibilityID("lab", "held-outputs")
                    }
                }
                .frame(minWidth: 180, alignment: .leading)
            }
        }
        .padding(PaddrStyle.Inset.card)
        .modifier(LabSurfaceStyle(appearance: appearance, usesGlass: false))
    }

    private func labPill(
        label: String,
        detail: String?,
        active: Bool,
        appearance: PaddrAppearance
    ) -> some View {
        HStack(spacing: PaddrStyle.Spacing.s1) {
            if active, appearance.usesShapeDifferentiation {
                Image(systemName: "circle.fill")
                    .font(.system(size: 6))
                    .accessibilityHidden(true)
            }
            Text(verbatim: label)
                .paddrTypography(.bindingPlate)
            if let detail {
                Text(verbatim: "· \(detail)")
                    .paddrTypography(.caption)
            }
        }
        .foregroundStyle(active ? PaddrStyle.controlForeground : PaddrStyle.textPrimary)
        .padding(.horizontal, PaddrStyle.Spacing.s2)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: PaddrStyle.Radius.control, style: .continuous)
                .fill(active ? PaddrStyle.controlTint : appearance.surface(elevated: true))
        )
        .overlay(
            RoundedRectangle(cornerRadius: PaddrStyle.Radius.control, style: .continuous)
                .strokeBorder(
                    active ? PaddrStyle.controlTint : appearance.surfaceStroke,
                    lineWidth: appearance.strokeWidth
                )
        )
        .accessibilityElement(children: .combine)
        .accessibilityValue(active ? Text("Active") : Text("Inactive"))
    }

    private var gyroStatusLabel: String {
        switch snapshot.gyroStatus {
        case .off: "Off"
        case .unavailable: "Unavailable"
        case .calibrationNeeded: "Needs calibration"
        case .calibrating: "Calibrating"
        case .ready: "Ready"
        case .active: "Aiming"
        }
    }

    private func actionFeedSection(appearance: PaddrAppearance) -> some View {
        VStack(alignment: .leading, spacing: PaddrStyle.Spacing.s2) {
            HStack {
                Text("Recent simulated actions")
                    .paddrTypography(.sectionLabel)
                Spacer()
                Text("Reports: \(snapshot.reportCount) · Actions: \(snapshot.actionCount)")
                    .paddrTypography(.caption)
                    .foregroundStyle(PaddrStyle.textSecondary)
            }

            if snapshot.recentActions.isEmpty {
                Text("No simulated actions yet.")
                    .paddrTypography(.caption)
                    .foregroundStyle(PaddrStyle.textSecondary)
            } else {
                VStack(alignment: .leading, spacing: PaddrStyle.Spacing.s1) {
                    ForEach(snapshot.recentActions.reversed().prefix(8)) { entry in
                        Text(verbatim: entry.description)
                            .paddrTypography(.value)
                            .foregroundStyle(PaddrStyle.textPrimary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .paddrAccessibilityID("lab", "actions")
            }
        }
        .padding(PaddrStyle.Inset.card)
        .modifier(LabSurfaceStyle(appearance: appearance, usesGlass: false))
    }
}

private struct MappingLabPadCanvas: View {
    let title: LocalizedStringResource
    let pad: MappingLabPadState
    let configuration: PadConfiguration
    let appearance: PaddrAppearance

    var body: some View {
        VStack(alignment: .leading, spacing: PaddrStyle.Spacing.s2) {
            HStack {
                Text(title)
                    .paddrTypography(.sectionLabel)
                Spacer()
                Text(modeLabel)
                    .paddrTypography(.caption)
                    .foregroundStyle(PaddrStyle.textSecondary)
            }

            GeometryReader { proxy in
                ZStack {
                    Canvas { context, size in
                        let bounds = CGRect(origin: .zero, size: size)
                        context.fill(Path(bounds), with: .color(appearance.surface(elevated: false)))

                        switch configuration.mode {
                        case .dpad:
                            drawZones(in: bounds, context: &context)
                        case .mouse:
                            drawPointerSurface(in: bounds, context: &context)
                        case .scroll:
                            drawScrollSurface(in: bounds, context: &context)
                        case .disabled:
                            drawDisabledSurface(in: bounds, context: &context)
                        }
                    }
                    .modifier(PaddrPadSurface(appearance: appearance))

                    if pad.isTouched {
                        touchLens
                            .position(touchPoint(in: proxy.size))
                            .animation(
                                appearance.animation(.interactiveSpring(response: 0.08, dampingFraction: 0.9)),
                                value: touchPoint(in: proxy.size)
                            )
                    }
                }
                .clipShape(PaddrPadShape())
            }
            .frame(width: PaddrStyle.Metrics.zoneMapWidth, height: PaddrStyle.Metrics.zoneMapHeight)
            .frame(maxWidth: .infinity)
            .accessibilityHidden(true)

            Text(padCaption)
                .paddrTypography(.caption)
                .foregroundStyle(pad.wouldBeBinding != nil ? PaddrStyle.activeText : PaddrStyle.textSecondary)
                .frame(maxWidth: .infinity, alignment: .center)
        }
        .padding(PaddrStyle.Inset.card)
        .frame(maxWidth: .infinity)
        .modifier(LabSurfaceStyle(appearance: appearance, usesGlass: false))
    }

    @ViewBuilder
    private var touchLens: some View {
        let lensSize: CGFloat = pad.isClicked ? 32 : 26
        ZStack {
            if appearance.usesChromeGlass {
                Circle()
                    .fill(PaddrStyle.action.opacity(0.18))
                    .frame(width: lensSize, height: lensSize)
                    .glassEffect(.regular, in: Circle())
                    .overlay(
                        Circle()
                            .strokeBorder(PaddrStyle.action, lineWidth: 1.5)
                    )
            } else {
                Circle()
                    .fill(PaddrStyle.workspace)
                    .frame(width: lensSize, height: lensSize)
                    .overlay(
                        Circle()
                            .strokeBorder(PaddrStyle.action, lineWidth: 2)
                    )
            }
            Circle()
                .fill(pad.insideDeadzone ? PaddrStyle.warningText : PaddrStyle.action)
                .frame(width: 7, height: 7)
        }
        .allowsHitTesting(false)
    }

    private func touchPoint(in size: CGSize) -> CGPoint {
        let x = CGFloat((pad.normalizedX + 1) * 0.5) * size.width
        let y = CGFloat((1 - pad.normalizedY) * 0.5) * size.height
        return CGPoint(x: x, y: y)
    }

    private var modeLabel: LocalizedStringResource {
        switch configuration.mode {
        case .disabled: "Off"
        case .mouse: "Pointer"
        case .scroll: "Scroll"
        case .dpad: "Zones"
        }
    }

    private var padCaption: LocalizedStringResource {
        guard pad.isTouched else { return "Idle" }
        if pad.insideDeadzone { return "Inside neutral region" }
        if pad.insideCenterTapZone { return "Center tap zone" }
        if let binding = pad.wouldBeBinding {
            return "Would send: \(binding)"
        }
        return pad.isClicked ? "Clicked" : "Touching"
    }

    private func drawZones(in bounds: CGRect, context: inout GraphicsContext) {
        let layout = configuration.zoneLayout
        for zone in layout.zones {
            let zonePath = zonePath(for: zone, layout: layout, in: bounds)
            let isActive = pad.activeZones.contains(zone)
            context.fill(
                zonePath,
                with: .color(isActive ? PaddrStyle.selectedZoneFillTop : appearance.surface(elevated: false))
            )
            context.stroke(
                zonePath,
                with: .color(isActive ? PaddrStyle.selectionBoundary : appearance.surfaceStroke),
                lineWidth: isActive ? 2 : appearance.strokeWidth
            )
            drawZonePlate(for: zone, active: isActive, layout: layout, in: bounds, context: &context)
        }
        if let rect = ZoneMapGeometry.neutralRect(in: bounds, deadzone: configuration.dpadDeadzone, layout: layout) {
            let neutralPath = (layout == .horizontalTwo || layout == .verticalTwo)
                ? Path(rect)
                : Path(ellipseIn: rect)
            context.fill(
                neutralPath,
                with: .color(pad.insideDeadzone ? PaddrStyle.warningText.opacity(0.22) : PaddrStyle.textPrimary.opacity(0.08))
            )
            context.stroke(
                neutralPath,
                with: .color(pad.insideDeadzone ? PaddrStyle.warningText : PaddrStyle.textSecondary.opacity(0.6)),
                style: StrokeStyle(lineWidth: 1, dash: [3, 3])
            )
        }
    }

    private func drawPointerSurface(in bounds: CGRect, context: inout GraphicsContext) {
        let midX = bounds.midX
        let midY = bounds.midY
        var cross = Path()
        cross.move(to: CGPoint(x: bounds.minX + 16, y: midY))
        cross.addLine(to: CGPoint(x: bounds.maxX - 16, y: midY))
        cross.move(to: CGPoint(x: midX, y: bounds.minY + 16))
        cross.addLine(to: CGPoint(x: midX, y: bounds.maxY - 16))
        context.stroke(cross, with: .color(appearance.surfaceStroke.opacity(0.55)), lineWidth: 1)

        if configuration.mouseDeadzone > 0,
           let rect = ZoneMapGeometry.neutralRect(in: bounds, deadzone: configuration.mouseDeadzone, layout: .radialFour) {
            let ring = Path(ellipseIn: rect)
            context.fill(
                ring,
                with: .color(pad.insideDeadzone ? PaddrStyle.selectedTapFill : PaddrStyle.textPrimary.opacity(0.06))
            )
            context.stroke(
                ring,
                with: .color(pad.insideDeadzone ? PaddrStyle.action : PaddrStyle.textSecondary.opacity(0.55)),
                style: StrokeStyle(lineWidth: 1, dash: [3, 3])
            )
        }
    }

    private func drawScrollSurface(in bounds: CGRect, context: inout GraphicsContext) {
        for offset in [-42.0, -21.0, 0.0, 21.0, 42.0] {
            let y = bounds.midY + offset
            var line = Path()
            line.move(to: CGPoint(x: bounds.minX + 26, y: y))
            line.addLine(to: CGPoint(x: bounds.maxX - 26, y: y))
            context.stroke(line, with: .color(appearance.surfaceStroke.opacity(0.6)), lineWidth: 2)
        }
    }

    private func drawDisabledSurface(in bounds: CGRect, context: inout GraphicsContext) {
        let label = Text("Off")
            .font(PaddrTextRole.padGlyph.font)
            .foregroundStyle(PaddrStyle.textSecondary)
        context.draw(label, at: CGPoint(x: bounds.midX, y: bounds.midY))
    }

    private func drawZonePlate(
        for zone: ButtonZone,
        active: Bool,
        layout: PadZoneLayout,
        in bounds: CGRect,
        context: inout GraphicsContext
    ) {
        let clearance = PaddrStyle.Control.bindingPlateClearance
        let plateWidth = ZoneMapGeometry.plateWidth(
            preferred: layout == .gridNine
                ? PaddrStyle.Control.bindingPlateCompactWidth
                : PaddrStyle.Control.bindingPlateWidth,
            plateHeight: PaddrStyle.Control.bindingPlateHeight,
            layout: layout,
            in: bounds,
            clearance: clearance
        )
        let label = OutputBindingText.text(for: configuration[bindingFor: zone])
            .font(PaddrTextRole.bindingPlate.font)
            .foregroundStyle(active ? PaddrStyle.selectedZoneCaptionForeground : PaddrStyle.textSecondary)
        let resolved = context.resolve(label)
        let labelSize = resolved.measure(in: CGSize(width: plateWidth - 4, height: .greatestFiniteMagnitude))
        let plateSize = CGSize(
            width: plateWidth,
            height: max(PaddrStyle.Control.bindingPlateHeight, ceil(labelSize.height) + 4)
        )
        let point = ZoneMapGeometry.plateCenter(
            for: zone,
            plateSize: plateSize,
            layout: layout,
            in: bounds,
            clearance: clearance
        )
        let rect = CGRect(
            x: point.x - plateSize.width / 2,
            y: point.y - plateSize.height / 2,
            width: plateSize.width,
            height: plateSize.height
        )
        let plate = Path(roundedRect: rect, cornerRadius: PaddrStyle.Control.bindingPlateRadius)
        context.fill(
            plate,
            with: .color(active ? PaddrStyle.selectedZoneCaptionFill : appearance.surface(elevated: true))
        )
        if !active {
            context.stroke(plate, with: .color(appearance.surfaceStroke), lineWidth: appearance.strokeWidth)
        }
        context.draw(
            resolved,
            in: CGRect(
                x: point.x - labelSize.width / 2,
                y: point.y - labelSize.height / 2,
                width: labelSize.width,
                height: labelSize.height
            )
        )
    }

    private func zonePath(for zone: ButtonZone, layout: PadZoneLayout, in bounds: CGRect) -> Path {
        let midX = bounds.midX
        let midY = bounds.midY
        switch layout {
        case .radialFour:
            switch zone {
            case .up: return polygon([CGPoint(x: midX, y: midY), bounds.origin, CGPoint(x: bounds.maxX, y: bounds.minY)])
            case .right: return polygon([CGPoint(x: midX, y: midY), CGPoint(x: bounds.maxX, y: bounds.minY), CGPoint(x: bounds.maxX, y: bounds.maxY)])
            case .down: return polygon([CGPoint(x: midX, y: midY), CGPoint(x: bounds.maxX, y: bounds.maxY), CGPoint(x: bounds.minX, y: bounds.maxY)])
            default: return polygon([CGPoint(x: midX, y: midY), CGPoint(x: bounds.minX, y: bounds.maxY), bounds.origin])
            }
        case .fourCorners:
            switch zone {
            case .topLeft: return Path(CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width / 2, height: bounds.height / 2))
            case .topRight: return Path(CGRect(x: midX, y: bounds.minY, width: bounds.width / 2, height: bounds.height / 2))
            case .bottomRight: return Path(CGRect(x: midX, y: midY, width: bounds.width / 2, height: bounds.height / 2))
            default: return Path(CGRect(x: bounds.minX, y: midY, width: bounds.width / 2, height: bounds.height / 2))
            }
        case .horizontalTwo:
            return Path(CGRect(x: zone == .left ? bounds.minX : midX, y: bounds.minY, width: bounds.width / 2, height: bounds.height))
        case .verticalTwo:
            return Path(CGRect(x: bounds.minX, y: zone == .up ? bounds.minY : midY, width: bounds.width, height: bounds.height / 2))
        case .gridNine:
            let index = layout.zones.firstIndex(of: zone) ?? 0
            let column = index % 3
            let row = index / 3
            return Path(CGRect(
                x: bounds.minX + CGFloat(column) * bounds.width / 3,
                y: bounds.minY + CGFloat(row) * bounds.height / 3,
                width: bounds.width / 3,
                height: bounds.height / 3
            ))
        }
    }

    private func polygon(_ points: [CGPoint]) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)
        for point in points.dropFirst() { path.addLine(to: point) }
        path.closeSubpath()
        return path
    }
}

private struct MappingLabTargetArena: View {
    let pointer: MappingLabPointerState
    let appearance: PaddrAppearance
    let onReset: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: PaddrStyle.Spacing.s2) {
            HStack {
                Text("Simulated pointer & scroll target")
                    .paddrTypography(.sectionLabel)
                Spacer()
                if pointer.isDragging {
                    Text("Dragging")
                        .paddrTypography(.caption)
                        .foregroundStyle(PaddrStyle.activeText)
                }
                Text(verbatim: "(\(Int(pointer.cursorX.rounded())), \(Int(pointer.cursorY.rounded())))")
                    .paddrTypography(.value)
                    .foregroundStyle(PaddrStyle.textSecondary)
                Button("Reset Target", action: onReset)
                    .paddrActionButton(.secondary)
                    .paddrAccessibilityID("lab", "reset-target")
            }

            HStack(spacing: PaddrStyle.Spacing.s3) {
                Canvas { context, size in
                    let bounds = CGRect(origin: .zero, size: size)
                    context.fill(Path(bounds), with: .color(appearance.surface(elevated: false)))

                    // Target grid
                    let step: CGFloat = 24
                    var grid = Path()
                    var x = bounds.midX.truncatingRemainder(dividingBy: step)
                    while x < bounds.width {
                        grid.move(to: CGPoint(x: x, y: 0))
                        grid.addLine(to: CGPoint(x: x, y: bounds.height))
                        x += step
                    }
                    var y = bounds.midY.truncatingRemainder(dividingBy: step)
                    while y < bounds.height {
                        grid.move(to: CGPoint(x: 0, y: y))
                        grid.addLine(to: CGPoint(x: bounds.width, y: y))
                        y += step
                    }
                    context.stroke(grid, with: .color(appearance.surfaceStroke.opacity(0.35)), lineWidth: 1)

                    // Simulated cursor
                    let cursorPoint = CGPoint(
                        x: bounds.midX + CGFloat(pointer.cursorX / MappingLabPointerState.cursorHalfWidth) * (bounds.width * 0.44),
                        y: bounds.midY + CGFloat(pointer.cursorY / MappingLabPointerState.cursorHalfHeight) * (bounds.height * 0.42)
                    )
                    if pointer.isDragging {
                        let dragRing = Path(ellipseIn: CGRect(
                            x: cursorPoint.x - 13,
                            y: cursorPoint.y - 13,
                            width: 26,
                            height: 26
                        ))
                        context.stroke(dragRing, with: .color(PaddrStyle.activeText), lineWidth: 2)
                    }
                    let cursorDot = Path(ellipseIn: CGRect(
                        x: cursorPoint.x - 6,
                        y: cursorPoint.y - 6,
                        width: 12,
                        height: 12
                    ))
                    context.fill(cursorDot, with: .color(PaddrStyle.action))
                }
                .frame(height: 128)
                .clipShape(RoundedRectangle(cornerRadius: PaddrStyle.Radius.control, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: PaddrStyle.Radius.control, style: .continuous)
                        .strokeBorder(appearance.surfaceStroke, lineWidth: appearance.strokeWidth)
                )
                .accessibilityHidden(true)

                // Simulated scroll lines preview
                Canvas { context, size in
                    let bounds = CGRect(origin: .zero, size: size)
                    context.fill(Path(bounds), with: .color(appearance.surface(elevated: false)))

                    let spacing: CGFloat = 18
                    let offsetY = CGFloat(pointer.scrollOffsetY * 4).truncatingRemainder(dividingBy: spacing)
                    let offsetX = min(max(CGFloat(pointer.scrollOffsetX * 2), -24), 24)
                    var y = -spacing + offsetY
                    while y < bounds.height + spacing {
                        let bar = Path(roundedRect: CGRect(
                            x: 16 + offsetX,
                            y: y,
                            width: max(20, bounds.width - 32),
                            height: 5
                        ), cornerRadius: 2.5)
                        context.fill(bar, with: .color(appearance.surfaceStroke.opacity(0.65)))
                        y += spacing
                    }
                }
                .frame(width: 136, height: 128)
                .clipShape(RoundedRectangle(cornerRadius: PaddrStyle.Radius.control, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: PaddrStyle.Radius.control, style: .continuous)
                        .strokeBorder(appearance.surfaceStroke, lineWidth: appearance.strokeWidth)
                )
                .accessibilityHidden(true)
            }
        }
        .padding(PaddrStyle.Inset.card)
        .modifier(LabSurfaceStyle(appearance: appearance, usesGlass: false))
    }
}

private struct LabSurfaceStyle: ViewModifier {
    let appearance: PaddrAppearance
    let usesGlass: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: PaddrStyle.Radius.card, style: .continuous)
        if usesGlass, appearance.usesChromeGlass {
            content
                .glassEffect(.regular, in: shape)
        } else {
            content
                .background(shape.fill(appearance.surface(elevated: true)))
                .overlay(
                    shape.strokeBorder(appearance.surfaceStroke, lineWidth: appearance.strokeWidth)
                )
        }
    }
}
