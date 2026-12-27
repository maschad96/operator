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
        VStack(spacing: 14) {
            ZStack {
                if let before = beforeImage, let after = afterImage {
                    compareStage(before: before, after: after)
                } else if isLoading {
                    VStack(spacing: 10) {
                        ProgressView().tint(OpTheme.mint)
                        Text("Loading Before / After comparison…")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(OpTheme.muted)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let loadError {
                    VStack(spacing: 10) {
                        Image(systemName: "photo.badge.exclamationmark")
                            .font(.system(size: 28))
                            .foregroundStyle(OpTheme.amber)
                        Text(loadError)
                            .font(.system(size: 12.5))
                            .foregroundStyle(OpTheme.muted)
                            .multilineTextAlignment(.center)
                        Button("Retry") {
                            Task { await loadImagesIfNeeded(force: true) }
                        }
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(OpTheme.mint)
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ProgressView().tint(OpTheme.mint)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            quickToggleBar
        }
        .padding(14)
        .background(OpTheme.canvas)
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

                    // Corner labels
                    HStack {
                        if splitRatio >= 0.08 {
                            labelBadge(beforeLabel, tint: OpTheme.amber)
                        }
                        Spacer()
                        if splitRatio <= 0.92 {
                            labelBadge(afterLabel, tint: OpTheme.mint)
                        }
                    }
                    .padding(10)

                    // Crisp glowing divider line
                    Rectangle()
                        .fill(Color.white)
                        .frame(width: 2.5, height: fitted.height)
                        .shadow(color: OpTheme.mint.opacity(0.85), radius: 6, x: 0, y: 0)
                        .position(x: dividerX, y: fitted.height / 2)

                    // Draggable thumb handle
                    ZStack {
                        Circle()
                            .fill(OpTheme.canvas.opacity(0.92))
                            .frame(width: 38, height: 38)
                            .overlay(
                                Circle()
                                    .strokeBorder(OpTheme.mint, lineWidth: 2)
                            )
                            .shadow(color: OpTheme.mint.opacity(0.45), radius: 8, x: 0, y: 0)

                        Image(systemName: "arrow.left.and.right")
                            .font(.system(size: 13, weight: .black))
                            .foregroundStyle(OpTheme.mint)
                    }
                    .position(x: dividerX, y: fitted.height / 2)
                }
                .frame(width: fitted.width, height: fitted.height)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(OpTheme.hairline, lineWidth: 1)
                )
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .local)
                        .onChanged { value in
                            guard fitted.width > 0 else { return }
                            splitRatio = min(1.0, max(0.0, value.location.x / fitted.width))
                        }
                )
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    private func labelBadge(_ text: String, tint: Color) -> some View {
        Text(text.uppercased())
            .font(.system(size: 10, weight: .black, design: .monospaced))
            .foregroundStyle(OpTheme.canvas)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(tint.opacity(0.94), in: Capsule())
            .shadow(color: .black.opacity(0.4), radius: 3, x: 0, y: 1)
    }

    private var quickToggleBar: some View {
        HStack(spacing: 8) {
            quickButton(title: beforeLabel, targetRatio: 1.0, tint: OpTheme.amber)
            quickButton(title: "50-50", targetRatio: 0.5, tint: OpTheme.sky)
            quickButton(title: afterLabel, targetRatio: 0.0, tint: OpTheme.mint)
        }
        .padding(4)
        .background(OpTheme.surface, in: Capsule())
        .overlay(Capsule().strokeBorder(OpTheme.hairline, lineWidth: 1))
    }

    private func quickButton(title: String, targetRatio: CGFloat, tint: Color) -> some View {
        let isActive = abs(splitRatio - targetRatio) < 0.03
        return Button {
            withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                splitRatio = targetRatio
            }
            Haptics.tap()
        } label: {
            Text(title)
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .foregroundStyle(isActive ? OpTheme.canvas : OpTheme.ink)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(isActive ? tint : Color.clear, in: Capsule())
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
