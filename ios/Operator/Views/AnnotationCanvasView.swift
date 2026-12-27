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

                Divider().overlay(OpTheme.hairline)

                canvasStage
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black.opacity(0.92))

                Divider().overlay(OpTheme.hairline)

                bottomComposer
            }
            .background(OpTheme.canvas)
            .navigationTitle(title)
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
                    HStack(spacing: 14) {
                        Button {
                            undoLast()
                        } label: {
                            Image(systemName: "arrow.uturn.backward")
                                .font(.system(size: 14, weight: .semibold))
                        }
                        .disabled(history.isEmpty || isSubmitting)
                        .accessibilityLabel("Undo")

                        Button {
                            clearAll()
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 14, weight: .semibold))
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
        HStack(spacing: 10) {
            HStack(spacing: 2) {
                toolPill(mode: .draw, label: "Draw", icon: "pencil.tip")
                toolPill(mode: .pin, label: "Pin", icon: "mappin.and.ellipse")
            }
            .padding(3)
            .background(OpTheme.surface, in: Capsule())
            .overlay(Capsule().strokeBorder(OpTheme.hairline, lineWidth: 1))

            Spacer()

            HStack(spacing: 8) {
                ForEach(StrokeColorOption.allCases) { option in
                    Button {
                        selectedColor = option
                        Haptics.tap()
                    } label: {
                        Circle()
                            .fill(option.swiftUIColor)
                            .frame(width: 22, height: 22)
                            .overlay(
                                Circle()
                                    .strokeBorder(.white, lineWidth: selectedColor == option ? 2.5 : 0)
                            )
                            .scaleEffect(selectedColor == option ? 1.12 : 1.0)
                    }
                    .accessibilityLabel(option.accessibilityName)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(OpTheme.canvas)
    }

    private func toolPill(mode: AnnotationTool, label: String, icon: String) -> some View {
        let active = tool == mode
        return Button {
            tool = mode
            Haptics.tap()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .bold))
                Text(label)
                    .font(.system(size: 11.5, weight: .black, design: .monospaced))
            }
            .foregroundStyle(active ? OpTheme.canvas : OpTheme.muted)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(active ? OpTheme.mint : Color.clear, in: Capsule())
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
                        strokePath(points: stroke.points, size: fitted)
                            .stroke(
                                stroke.color.swiftUIColor,
                                style: StrokeStyle(lineWidth: 4.5, lineCap: .round, lineJoin: .round)
                            )
                            .shadow(color: .black.opacity(0.45), radius: 2, x: 0, y: 1)
                    }

                    // Active in-flight stroke
                    if activeStrokePoints.count > 1 {
                        strokePath(points: activeStrokePoints, size: fitted)
                            .stroke(
                                selectedColor.swiftUIColor,
                                style: StrokeStyle(lineWidth: 4.5, lineCap: .round, lineJoin: .round)
                            )
                            .shadow(color: .black.opacity(0.45), radius: 2, x: 0, y: 1)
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
                            ZStack {
                                Circle()
                                    .fill(selectedColor.swiftUIColor)
                                    .frame(width: 28, height: 28)
                                    .overlay(
                                        Circle()
                                            .strokeBorder(.white, lineWidth: isSelected ? 3 : 2)
                                    )
                                    .shadow(color: .black.opacity(0.55), radius: 4, x: 0, y: 2)
                                Text(pin.label ?? "\(idx + 1)")
                                    .font(.system(size: 12, weight: .black, design: .monospaced))
                                    .foregroundStyle(.white)
                            }
                            .scaleEffect(isSelected ? 1.15 : 1.0)
                        }
                        .position(x: px, y: py)
                    }
                }
                .frame(width: fitted.width, height: fitted.height)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(OpTheme.hairline, lineWidth: 1)
                )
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
        .padding(10)
    }

    // MARK: - Pin Notes & Prompt Composer

    private var bottomComposer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !pins.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(pins.enumerated()), id: \.element.id) { idx, pin in
                            pinNoteChip(index: idx, pin: pin)
                        }
                    }
                    .padding(.horizontal, 14)
                }
            } else {
                Text(tool == .draw
                     ? "Draw circles or arrows directly on the preview, or switch to Pin to drop numbered notes."
                     : "Tap anywhere on the preview to drop a numbered pin.")
                .font(.system(size: 11.5))
                .foregroundStyle(OpTheme.muted)
                .padding(.horizontal, 14)
            }

            if let errorMessage, !errorMessage.isEmpty {
                Text(errorMessage)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(OpTheme.crimson)
                    .padding(.horizontal, 14)
            }

            HStack(alignment: .bottom, spacing: 8) {
                TextField("What should the agent fix?", text: $promptText, axis: .vertical)
                    .lineLimit(1...4)
                    .focused($promptFocused)
                    .font(.system(size: 14.5))
                    .foregroundStyle(OpTheme.ink)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(OpTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(OpTheme.hairline, lineWidth: 1)
                    )

                Button {
                    Task { await submitAnnotatedImage() }
                } label: {
                    HStack(spacing: 6) {
                        if isSubmitting {
                            ProgressView()
                                .controlSize(.small)
                                .tint(OpTheme.canvas)
                        } else {
                            Image(systemName: "paperplane.fill")
                                .font(.system(size: 12, weight: .bold))
                        }
                        Text("Send Back to Agent")
                            .font(.system(size: 13, weight: .bold))
                    }
                    .foregroundStyle(canSubmit ? OpTheme.canvas : OpTheme.muted)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(canSubmit ? OpTheme.mint : OpTheme.elevated, in: Capsule())
                }
                .disabled(!canSubmit)
            }
            .padding(.horizontal, 14)
        }
        .padding(.vertical, 10)
        .background(OpTheme.canvas)
    }

    private func pinNoteChip(index: Int, pin: AnnotationPin) -> some View {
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

        return HStack(spacing: 6) {
            Text("#\(pin.label ?? "\(index + 1)")")
                .font(.system(size: 11, weight: .black, design: .monospaced))
                .foregroundStyle(.white)
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(selectedColor.swiftUIColor, in: Capsule())

            TextField("Note for #\(index + 1)…", text: noteBinding)
                .font(.system(size: 12.5))
                .foregroundStyle(OpTheme.ink)
                .frame(width: 150)

            Button {
                removePin(id: pin.id)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(OpTheme.muted)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(OpTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(isSelected ? OpTheme.mint : OpTheme.hairline, lineWidth: 1)
        )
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
        let composited = renderer.image { ctx in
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
            let cg = ctx.cgContext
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

                cg.saveGState()
                cg.setShadow(offset: CGSize(width: 0, height: 2), blur: 5, color: UIColor.black.withAlphaComponent(0.55).cgColor)
                selectedColor.uiColor.setFill()
                UIBezierPath(ovalIn: badgeRect).fill()
                cg.restoreGState()

                UIColor.white.setStroke()
                let ring = UIBezierPath(ovalIn: badgeRect)
                ring.lineWidth = max(2.5, radius * 0.16)
                ring.stroke()

                let label = pin.label ?? "\(idx + 1)"
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.monospacedSystemFont(ofSize: radius * 1.05, weight: .black),
                    .foregroundColor: UIColor.white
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

    var uiColor: UIColor {
        switch self {
        case .crimson: return UIColor(red: 1.0, green: 92/255, blue: 108/255, alpha: 1)
        case .amber: return UIColor(red: 245/255, green: 176/255, blue: 65/255, alpha: 1)
        case .mint: return UIColor(red: 54/255, green: 229/255, blue: 167/255, alpha: 1)
        case .sky: return UIColor(red: 96/255, green: 181/255, blue: 255/255, alpha: 1)
        }
    }
}

private struct AnnotationStroke: Identifiable {
    let id = UUID()
    let points: [CGPoint]
    let color: StrokeColorOption
}
