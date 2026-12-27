import SwiftUI
import UIKit

public struct BeforeAfterCompareView: View {
    public let beforeLabel: String
    public let afterLabel: String

    private let runId: String?
    private let artifactIndex: Int?
    private let client: HubClient

    @State private var beforeImage: UIImage?
    @State private var afterImage: UIImage?
    @State private var isLoading = false
    @State private var loadError: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var splitRatio: CGFloat = 0.5

    public init(
        beforeImage: UIImage,
        afterImage: UIImage,
        beforeLabel: String = "Before",
        afterLabel: String = "After"
    ) {
        self.beforeLabel = beforeLabel
        self.afterLabel = afterLabel
        self.runId = nil
        self.artifactIndex = nil
        self.client = .shared
        _beforeImage = State(initialValue: beforeImage)
        _afterImage = State(initialValue: afterImage)
    }

    public init(
        runId: String,
        artifactIndex: Int,
        afterImage: UIImage? = nil,
        client: HubClient = .shared,
        beforeLabel: String = "Before",
        afterLabel: String = "After"
    ) {
        self.beforeLabel = beforeLabel
        self.afterLabel = afterLabel
        self.runId = runId
        self.artifactIndex = artifactIndex
        self.client = client
        _beforeImage = State(initialValue: nil)
        _afterImage = State(initialValue: afterImage)
    }

    public var body: some View {
        VStack(spacing: OpSpace.md) {
            ZStack {
                if let before = beforeImage, let after = afterImage {
                    compareStage(before: before, after: after)
                } else if isLoading {
                    VStack(spacing: OpSpace.sm) {
                        ProgressView().tint(OpTheme.mint)
                        Text("Loading comparison…")
                            .font(OpFont.caption)
                            .foregroundStyle(OpTheme.muted)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let loadError {
                    VStack(spacing: OpSpace.sm) {
                        Image(systemName: "photo.badge.exclamationmark")
                            .font(OpFont.display).accessibilityHidden(true)
                            .foregroundStyle(OpTheme.amber)
                        Text(loadError)
                            .font(OpFont.body)
                            .foregroundStyle(OpTheme.muted)
                            .multilineTextAlignment(.center)
                        Button("Retry") {
                            Task { await loadImagesIfNeeded(force: true) }
                        }
                        .buttonStyle(OpHairlineButtonStyle(tint: OpTheme.mint))
                    }
                    .padding(OpSpace.xl)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ProgressView().tint(OpTheme.mint)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            quickToggleBar
        }
        .padding(OpSpace.lg)
        .background(OpTheme.canvasDeep)
        .task {
            await loadImagesIfNeeded(force: false)
        }
    }

    private func compareStage(before: UIImage, after: UIImage) -> some View {
        GeometryReader { geo in
            let fitted = fittedSize(for: after.size, in: geo.size)
            let dividerX = fitted.width * splitRatio

            ZStack {
                ZStack(alignment: .topLeading) {
                    Image(uiImage: after)
                        .resizable()
                        .frame(width: fitted.width, height: fitted.height)

                    Image(uiImage: before)
                        .resizable()
                        .frame(width: fitted.width, height: fitted.height)
                        .clipShape(HorizontalSplitClip(ratio: splitRatio))

                    Rectangle()
                        .fill(OpTheme.canvasDeep)
                        .frame(width: 4, height: fitted.height)
                        .overlay(Rectangle().fill(OpTheme.ink).frame(width: 2))
                        .position(x: dividerX, y: fitted.height / 2)

                    // Draw captions above the seam so they remain readable near the ends.
                    HStack {
                        if splitRatio >= 0.08 { labelBadge(beforeLabel) }
                        Spacer(minLength: 0)
                        if splitRatio <= 0.92 { labelBadge(afterLabel) }
                    }
                    .padding(OpSpace.sm)

                    let half = min(OpSpace.hit / 2, fitted.width / 2)
                    Image(systemName: "chevron.left.chevron.right")
                        .font(OpFont.label)
                        .foregroundStyle(OpTheme.ink)
                        .frame(width: 36, height: 36)
                        .background(OpTheme.rail, in: Circle())
                        .overlay(Circle().strokeBorder(OpTheme.ink, lineWidth: 2))
                        .frame(width: OpSpace.hit, height: OpSpace.hit)
                        .position(x: max(half, min(fitted.width - half, dividerX)), y: fitted.height / 2)
                }
                .frame(width: fitted.width, height: fitted.height)
                .clipped()
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .local)
                        .onChanged { value in
                            guard fitted.width > 0 else { return }
                            splitRatio = min(1.0, max(0.0, value.location.x / fitted.width))
                        }
                )
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Comparison split")
                .accessibilityValue("\(beforeLabel) \(Int((splitRatio * 100).rounded()))%, \(afterLabel) \(Int(((1 - splitRatio) * 100).rounded()))%")
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: splitRatio = min(1, splitRatio + 0.1)
                    case .decrement: splitRatio = max(0, splitRatio - 0.1)
                    @unknown default: break
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    private func labelBadge(_ text: String) -> some View {
        Text(text)
            .font(OpFont.label)
            .foregroundStyle(OpTheme.ink)
            .padding(.horizontal, OpSpace.sm)
            .padding(.vertical, OpSpace.xs)
            .background(OpTheme.canvasDeep.opacity(0.82), in: RoundedRectangle(cornerRadius: OpRadius.badge))
    }

    private var quickToggleBar: some View {
        RunChoiceRail {
            quickButton(title: beforeLabel, targetRatio: 1)
            quickButton(title: "50–50", targetRatio: 0.5)
            quickButton(title: afterLabel, targetRatio: 0)
        }
    }

    private func quickButton(title: String, targetRatio: CGFloat) -> some View {
        RunChoice(title: title, selected: abs(splitRatio - targetRatio) < 0.03) {
            withAnimation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.85)) {
                splitRatio = targetRatio
            }
            Haptics.selection()
        }
    }

    private func fittedSize(for imageSize: CGSize, in container: CGSize) -> CGSize {
        let imgW = max(1, imageSize.width)
        let imgH = max(1, imageSize.height)
        let contW = max(1, container.width)
        let contH = max(1, container.height)
        let scale = min(contW / imgW, contH / imgH)
        return CGSize(width: imgW * scale, height: imgH * scale)
    }

    private func loadImagesIfNeeded(force: Bool) async {
        guard let runId, let artifactIndex else { return }
        if !force && beforeImage != nil && afterImage != nil { return }

        isLoading = true
        loadError = nil
        defer { isLoading = false }

        do {
            async let beforeDataTask = client.fetchArtifactBeforeImage(runId: runId, index: artifactIndex)
            let afterData: Data?
            if afterImage == nil || force {
                afterData = try await client.fetchArtifactData(runID: runId, index: artifactIndex)
            } else {
                afterData = nil
            }
            let beforeData = try await beforeDataTask

            guard let bImg = UIImage(data: beforeData) else {
                loadError = "Invalid Before screenshot data."
                return
            }
            beforeImage = bImg

            if let afterData {
                guard let aImg = UIImage(data: afterData) else {
                    loadError = "Invalid After screenshot data."
                    return
                }
                afterImage = aImg
            }
        } catch {
            loadError = error.localizedDescription
        }
    }
}

private struct HorizontalSplitClip: Shape {
    var ratio: CGFloat

    var animatableData: CGFloat {
        get { ratio }
        set { ratio = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let clippedWidth = max(0, min(rect.width, rect.width * ratio))
        return Path(CGRect(x: 0, y: 0, width: clippedWidth, height: rect.height))
    }
}
