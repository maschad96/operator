import SwiftUI
import UIKit

public struct AnnotationCanvasView: View {
    @Environment(\.dismiss) private var dismiss

    public let baseImage: UIImage
    public let title: String
    public let onSubmit: (_ prompt: String, _ imageBase64: String, _ annotations: [AnnotationPin]) async throws -> Void

    @State private var tool: AnnotationTool = .draw
    @State private var selectedColor: StrokeColorOption = .crimson
    @State private var strokes: [AnnotationStroke] = []
    @State private var activeStrokePoints: [CGPoint] = []
    @State private var pins: [AnnotationPin] = []
    @State private var history: [HistoryAction] = []
    @State private var selectedPinID: String?
    @State private var promptText: String = ""
    @State private var isSubmitting = false
    @State private var errorMessage: String?
    @FocusState private var promptFocused: Bool
    @FocusState private var focusedPinID: String?
    @ScaledMetric(relativeTo: .body) private var noteHeight = OpSpace.hit

    public init(
        baseImage: UIImage,
        title: String = "Circle & Send Back",
        onSubmit: @escaping (_ prompt: String, _ imageBase64: String, _ annotations: [AnnotationPin]) async throws -> Void
    ) {
        self.baseImage = baseImage
        self.title = title
        self.onSubmit = onSubmit
    }

    private var hasMarkings: Bool {
        !strokes.isEmpty || !pins.isEmpty
    }

    private var canSubmit: Bool {
        !isSubmitting && (hasMarkings || !promptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                toolbarStrip

                OpDivider()

                canvasStage
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(OpTheme.canvasDeep)

                OpDivider()

                bottomComposer
            }
            .background(OpTheme.canvas)
            .navigationTitle(title == "Circle & Send Back" ? "Circle & send back" : title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") {
                        dismiss()
                    }
                    .disabled(isSubmitting)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 0) {
                        Button {
                            undoLast()
                        } label: {
                            Image(systemName: "arrow.uturn.backward")
                                .font(OpFont.label)
                                .frame(minWidth: OpSpace.hit, minHeight: OpSpace.hit)
                        }
                        .disabled(history.isEmpty || isSubmitting)
                        .accessibilityLabel("Undo")

                        Button {
                            clearAll()
                        } label: {
                            Image(systemName: "trash")
                                .font(OpFont.label)
                                .frame(minWidth: OpSpace.hit, minHeight: OpSpace.hit)
                        }
                        .disabled(!hasMarkings || isSubmitting)
                        .accessibilityLabel("Clear annotations")
                    }
                }
            }
        }
    }

    // MARK: - Tool & Color Bar

    private var toolbarStrip: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: OpSpace.sm) {
                toolSelector
                Spacer(minLength: 0)
                swatches
            }
            VStack(spacing: OpSpace.xs) {
                toolSelector
                swatches
            }
        }
        .padding(.horizontal, OpSpace.lg)
        .padding(.vertical, OpSpace.sm)
        .background(OpTheme.rail)
    }

    private var toolSelector: some View {
        RunChoiceRail {
            ForEach([AnnotationTool.draw, .pin], id: \.self) { mode in
                RunChoice(title: mode == .draw ? "Draw" : "Pin", selected: tool == mode) {
                    guard tool != mode else { return }
                    tool = mode
                    Haptics.selection()
                }
            }
        }
    }

    private var swatches: some View {
        HStack(spacing: 0) {
            ForEach(StrokeColorOption.allCases) { option in
                let selected = selectedColor == option
                Button {
                    guard !selected else { return }
                    selectedColor = option
                    Haptics.selection()
                } label: {
                    Circle()
                        .fill(option.swiftUIColor)
                        .frame(width: OpSpace.xxl, height: OpSpace.xxl)
                        .padding(OpSpace.xs)
                        .overlay(Circle().strokeBorder(selected ? OpTheme.ink : .clear, lineWidth: 2))
                        .frame(width: OpSpace.hit, height: OpSpace.hit)
                        .contentShape(Rectangle())
                }
                .buttonStyle(OpPressStyle())
                .accessibilityLabel(option.accessibilityName)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    // MARK: - Interactive Canvas Stage

    private var canvasStage: some View {
        GeometryReader { geo in
            let fitted = fittedImageSize(in: geo.size)
            ZStack {
                ZStack(alignment: .topLeading) {
                    Image(uiImage: baseImage)
                        .resizable()
                        .frame(width: fitted.width, height: fitted.height)

                    // Committed vector strokes
                    ForEach(strokes) { stroke in
                        previewStroke(stroke.points, color: stroke.color, size: fitted)
                    }
                    if activeStrokePoints.count > 1 {
                        previewStroke(activeStrokePoints, color: selectedColor, size: fitted)
                    }

                    // Numbered pins
                    ForEach(Array(pins.enumerated()), id: \.element.id) { idx, pin in
                        let isSelected = selectedPinID == pin.id
                        let px = CGFloat(pin.x) * fitted.width
                        let py = CGFloat(pin.y) * fitted.height
                        Button {
                            selectedPinID = pin.id
                            Haptics.tap()
                        } label: {
                            Text(pin.label ?? "\(idx + 1)")
                                .font(OpFont.caption.bold()).opTabular()
                                .foregroundStyle(OpTheme.canvas)
                                .frame(width: 30, height: 30)
                                .background(selectedColor.swiftUIColor, in: Circle())
                                .overlay(Circle().stroke(OpTheme.canvas, lineWidth: 2.5))
                                .padding(OpSpace.xs)
                                .overlay(Circle().stroke(isSelected ? OpTheme.ink : .clear, lineWidth: 2))
                                .frame(width: OpSpace.hit, height: OpSpace.hit)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(OpPressStyle())
                        .accessibilityLabel("Pin \(idx + 1)")
                        .accessibilityValue(pin.note ?? "")
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                        .position(x: px, y: py)
                    }
                }
                .frame(width: fitted.width, height: fitted.height)
                .clipped()
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .local)
                        .onChanged { value in
                            guard tool == .draw, fitted.width > 0, fitted.height > 0 else { return }
                            let nx = min(1, max(0, value.location.x / fitted.width))
                            let ny = min(1, max(0, value.location.y / fitted.height))
                            activeStrokePoints.append(CGPoint(x: nx, y: ny))
                        }
                        .onEnded { value in
                            guard fitted.width > 0, fitted.height > 0 else { return }
                            let nx = min(1, max(0, value.location.x / fitted.width))
                            let ny = min(1, max(0, value.location.y / fitted.height))
                            if tool == .draw {
                                if activeStrokePoints.count == 1 {
                                    activeStrokePoints.append(CGPoint(x: nx, y: ny))
                                }
                                if !activeStrokePoints.isEmpty {
                                    strokes.append(AnnotationStroke(points: activeStrokePoints, color: selectedColor))
                                    history.append(.stroke)
                                    activeStrokePoints.removeAll()
                                    Haptics.tap()
                                }
                            } else {
                                dropPin(atNormalizedX: nx, y: ny)
                            }
                        }
                )
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .padding(OpSpace.sm)
    }

    private func previewStroke(_ points: [CGPoint], color: StrokeColorOption, size: CGSize) -> some View {
        let path = strokePath(points: points, size: size)
        return ZStack {
            path.stroke(Color.black.opacity(0.45), style: StrokeStyle(lineWidth: 7.5, lineCap: .round, lineJoin: .round))
            path.stroke(color.swiftUIColor, style: StrokeStyle(lineWidth: 4.5, lineCap: .round, lineJoin: .round))
        }
        .accessibilityHidden(true)
    }

    // MARK: - Pin Notes & Prompt Composer

    private var bottomComposer: some View {
        VStack(alignment: .leading, spacing: OpSpace.sm) {
            if !pins.isEmpty {
                OpPanel(specular: false) {
                    ScrollViewReader { reader in
                        ScrollView {
                            VStack(spacing: 0) {
                                ForEach(Array(pins.enumerated()), id: \.element.id) { idx, pin in
                                    if idx > 0 { OpDivider(inset: OpSpace.lg) }
                                    pinNoteRow(index: idx, pin: pin).id(pin.id)
                                }
                            }
                        }
                        .scrollBounceBehavior(.basedOnSize)
                        .frame(height: max(OpSpace.hit, noteHeight) * CGFloat(min(2, pins.count)))
                        .onChange(of: selectedPinID) { _, id in
                            if let id { reader.scrollTo(id, anchor: .center) }
                        }
                        .onChange(of: focusedPinID) { _, id in
                            if let id { selectedPinID = id }
                        }
                    }
                }
            } else {
                Text(tool == .draw ? "Draw on the image or choose Pin to add a note." : "Tap the image to place a numbered pin.")
                    .font(OpFont.caption).foregroundStyle(OpTheme.muted)
            }

            if let errorMessage, !errorMessage.isEmpty {
                Text(errorMessage).font(OpFont.caption).foregroundStyle(OpTheme.crimson)
            }

            HStack(alignment: .bottom, spacing: OpSpace.sm) {
                TextField("What should the agent fix?", text: $promptText, axis: .vertical)
                    .lineLimit(1...4)
                    .focused($promptFocused)
                    .font(OpFont.body)
                    .foregroundStyle(OpTheme.ink)
                    .padding(.horizontal, OpSpace.md)
                    .padding(.vertical, OpSpace.sm)
                    .frame(minHeight: 48)
                    .background(OpTheme.recessed, in: RoundedRectangle(cornerRadius: OpRadius.control))

                OpPrimaryButton("Send", systemImage: "paperplane.fill", isLoading: isSubmitting) {
                    Task { await submitAnnotatedImage() }
                }
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityLabel("Send back to agent")
                .disabled(!canSubmit)
            }
        }
        .padding(.horizontal, OpSpace.lg)
        .padding(.vertical, OpSpace.sm)
        .background(OpTheme.rail)
    }

    private func pinNoteRow(index: Int, pin: AnnotationPin) -> some View {
        let isSelected = selectedPinID == pin.id
        let noteBinding = Binding<String>(
            get: { pins.indices.contains(index) ? (pins[index].note ?? "") : "" },
            set: { newValue in
                guard pins.indices.contains(index) else { return }
                let existing = pins[index]
                pins[index] = AnnotationPin(
                    id: existing.id,
                    x: existing.x,
                    y: existing.y,
                    label: existing.label,
                    note: newValue
                )
            }
        )

        return HStack(spacing: OpSpace.xs) {
            Button {
                selectedPinID = pin.id
                focusedPinID = pin.id
            } label: {
                Text("#\(pin.label ?? "\(index + 1)")")
                    .opTelemetry().foregroundStyle(selectedColor.swiftUIColor)
                    .frame(minWidth: OpSpace.hit, minHeight: OpSpace.hit)
                    .contentShape(Rectangle())
            }
            .buttonStyle(OpPressStyle())
            .accessibilityLabel("Edit pin \(index + 1)")
            .accessibilityAddTraits(isSelected ? .isSelected : [])

            TextField("Note for pin \(index + 1)", text: noteBinding)
                .focused($focusedPinID, equals: pin.id)
                .font(OpFont.body).foregroundStyle(OpTheme.ink)
                .frame(minHeight: OpSpace.hit)

            Button(role: .destructive) {
                removePin(id: pin.id)
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(OpGhostButtonStyle(tint: OpTheme.crimson))
            .accessibilityLabel("Delete pin \(index + 1)")
        }
        .frame(minHeight: max(OpSpace.hit, noteHeight))
        .padding(.horizontal, OpSpace.xs)
        .background(isSelected ? OpTheme.subtleFill : .clear)
    }

    // MARK: - Actions & Geometry

    private func fittedImageSize(in container: CGSize) -> CGSize {
        let imgW = max(1, baseImage.size.width)
        let imgH = max(1, baseImage.size.height)
        let contW = max(1, container.width)
        let contH = max(1, container.height)
        let scale = min(contW / imgW, contH / imgH)
        return CGSize(width: imgW * scale, height: imgH * scale)
    }

    private func strokePath(points: [CGPoint], size: CGSize) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: CGPoint(x: first.x * size.width, y: first.y * size.height))
        for pt in points.dropFirst() {
            path.addLine(to: CGPoint(x: pt.x * size.width, y: pt.y * size.height))
        }
        return path
    }

    private func dropPin(atNormalizedX x: Double, y: Double) {
        let number = pins.count + 1
        let pin = AnnotationPin(
            id: UUID().uuidString,
            x: x,
            y: y,
            label: "\(number)",
            note: ""
        )
        pins.append(pin)
        history.append(.pin)
        selectedPinID = pin.id
        Haptics.firm()
    }

    private func removePin(id: String) {
        pins.removeAll { $0.id == id }
        renumberPins()
        if selectedPinID == id { selectedPinID = pins.last?.id }
        Haptics.tap()
    }

    private func renumberPins() {
        pins = pins.enumerated().map { idx, pin in
            AnnotationPin(
                id: pin.id,
                x: pin.x,
                y: pin.y,
                label: "\(idx + 1)",
                note: pin.note
            )
        }
    }

    private func undoLast() {
        guard let last = history.popLast() else { return }
        switch last {
        case .stroke:
            if !strokes.isEmpty { strokes.removeLast() }
        case .pin:
            if !pins.isEmpty {
                let removed = pins.removeLast()
                if selectedPinID == removed.id {
                    selectedPinID = pins.last?.id
                }
            }
        }
        Haptics.tap()
    }

    private func clearAll() {
        strokes.removeAll()
        activeStrokePoints.removeAll()
        pins.removeAll()
        history.removeAll()
        selectedPinID = nil
        Haptics.tap()
    }

    private func submitAnnotatedImage() async {
        promptFocused = false
        focusedPinID = nil
        errorMessage = nil
        isSubmitting = true
        defer { isSubmitting = false }

        guard let pngData = renderCompositedPNG() else {
            errorMessage = "Could not render annotated image."
            Haptics.error()
            return
        }

        let trimmedPrompt = promptText.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalPrompt = trimmedPrompt.isEmpty
            ? "Please inspect the circled and pinned areas in this screenshot and apply the requested UI fixes."
            : trimmedPrompt

        do {
            try await onSubmit(finalPrompt, pngData.base64EncodedString(), pins)
            Haptics.success()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
            Haptics.error()
        }
    }

    private func renderCompositedPNG() -> Data? {
        let origW = max(1, baseImage.size.width)
        let origH = max(1, baseImage.size.height)
        let maxDim: CGFloat = 2048
        let downscale = min(1.0, maxDim / max(origW, origH))
        let targetSize = CGSize(width: round(origW * downscale), height: round(origH * downscale))

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true

        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        let composited = renderer.image { _ in
            let rect = CGRect(origin: .zero, size: targetSize)
            baseImage.draw(in: rect)

            let strokeWidth = max(4.0, targetSize.width * 0.0065)

            for stroke in strokes where stroke.points.count >= 2 {
                let path = UIBezierPath()
                path.lineCapStyle = .round
                path.lineJoinStyle = .round

                let first = CGPoint(
                    x: stroke.points[0].x * targetSize.width,
                    y: stroke.points[0].y * targetSize.height
                )
                path.move(to: first)
                for pt in stroke.points.dropFirst() {
                    path.addLine(to: CGPoint(x: pt.x * targetSize.width, y: pt.y * targetSize.height))
                }

                // Subtle outer casing for contrast on both light and dark backgrounds
                UIColor.black.withAlphaComponent(0.45).setStroke()
                path.lineWidth = strokeWidth + 3.0
                path.stroke()

                stroke.color.uiColor.setStroke()
                path.lineWidth = strokeWidth
                path.stroke()
            }

            let radius = max(15.0, min(28.0, targetSize.width * 0.022))
            for (idx, pin) in pins.enumerated() {
                let center = CGPoint(
                    x: CGFloat(pin.x) * targetSize.width,
                    y: CGFloat(pin.y) * targetSize.height
                )
                let badgeRect = CGRect(
                    x: center.x - radius,
                    y: center.y - radius,
                    width: radius * 2,
                    height: radius * 2
                )

                selectedColor.uiColor.setFill()
                UIBezierPath(ovalIn: badgeRect).fill()

                UIColor(OpTheme.canvas).setStroke()
                let ring = UIBezierPath(ovalIn: badgeRect)
                ring.lineWidth = max(2.5, radius * 0.16)
                ring.stroke()

                let label = pin.label ?? "\(idx + 1)"
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.monospacedSystemFont(ofSize: radius * 1.05, weight: .black),
                    .foregroundColor: UIColor(OpTheme.canvas)
                ]
                let textSize = label.size(withAttributes: attrs)
                let textRect = CGRect(
                    x: center.x - textSize.width / 2,
                    y: center.y - textSize.height / 2,
                    width: textSize.width,
                    height: textSize.height
                )
                label.draw(in: textRect, withAttributes: attrs)
            }
        }

        return composited.pngData()
    }
}

private enum AnnotationTool {
    case draw
    case pin
}

private enum HistoryAction {
    case stroke
    case pin
}

private enum StrokeColorOption: String, CaseIterable, Identifiable {
    case crimson
    case amber
    case mint
    case sky

    var id: String { rawValue }

    var accessibilityName: String {
        switch self {
        case .crimson: return "Red"
        case .amber: return "Amber"
        case .mint: return "Mint"
        case .sky: return "Blue"
        }
    }

    var swiftUIColor: Color {
        switch self {
        case .crimson: return OpTheme.crimson
        case .amber: return OpTheme.amber
        case .mint: return OpTheme.mint
        case .sky: return OpTheme.sky
        }
    }

    var uiColor: UIColor { UIColor(swiftUIColor) }
}

private struct AnnotationStroke: Identifiable {
    let id = UUID()
    let points: [CGPoint]
    let color: StrokeColorOption
}
