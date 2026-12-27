import SwiftUI
import UIKit
import UniformTypeIdentifiers

@objc(ShareViewController)
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(OpTheme.canvas)

        let root = ShareExtensionView(
            extensionContext: extensionContext,
            onClose: { [weak self] in
                self?.extensionContext?.completeRequest(returningItems: [], completionHandler: nil)
            }
        )
        let host = UIHostingController(rootView: root)
        addChild(host)
        host.view.backgroundColor = view.backgroundColor
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        host.didMove(toParent: self)
    }
}

struct ShareExtensionView: View {
    let extensionContext: NSExtensionContext?
    let onClose: () -> Void
    private let hubConfigured = OperatorConfig.isConfigured

    @Environment(\.displayScale) private var displayScale
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var sharedURL: String?
    @State private var sharedText: String = ""
    @State private var imageBase64: String?
    @State private var thumbnail: UIImage?
    @State private var isLoading = true
    @State private var statusText: String?
    @State private var resultText: String?
    @State private var isBusy = false
    @State private var isError = false

    private var hasContent: Bool {
        sharedURL != nil || !sharedText.isEmpty || imageBase64 != nil
    }

    private var thumbnailSide: CGFloat { OpSpace.section * 2 }

    var body: some View {
        VStack(spacing: 0) {
            topRail.dynamicTypeSize(...DynamicTypeSize.accessibility2)
            OpDivider()
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: OpSpace.lg) {
                        preview
                        if let statusText {
                            outcome(statusText)
                                .id("outcome")
                        }
                        if let resultText {
                            Text(resultText)
                                .font(OpFont.body)
                                .foregroundStyle(OpTheme.ink)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            actions
                        }
                    }
                    .padding(OpSpace.lg)
                }
                .onChange(of: statusText) { _, message in
                    if message != nil { scroll.scrollTo("outcome") }
                }
            }
            if let resultText {
                OpDivider()
                resultControls(resultText)
                    .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            }
        }
        .background(OpTheme.canvas.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .task {
            await loadItems()
            isLoading = false
        }
    }

    private var topRail: some View {
        HStack(spacing: OpSpace.md) {
            if !typeSize.isAccessibilitySize {
                Text("OP")
                    .opTelemetry()
                    .fontWeight(.bold)
                    .foregroundStyle(OpTheme.canvas)
                    .frame(width: OpSpace.section, height: OpSpace.section)
                    .background(OpTheme.mint, in: RoundedRectangle(cornerRadius: OpRadius.badge, style: .continuous))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: OpSpace.xxs) {
                Text(typeSize.isAccessibilitySize ? "Operator" : "Send to Operator")
                    .font(OpFont.section)
                    .foregroundStyle(OpTheme.ink)
                    .accessibilityAddTraits(.isHeader)
                Text(hubConfigured ? "Hub configured" : "Pair the hub in Operator")
                    .font(OpFont.caption)
                    .foregroundStyle(hubConfigured ? OpTheme.muted : OpSignal.pending.tint)
            }
            Spacer(minLength: 0)
            Button(action: onClose) {
                if statusText != nil && !isBusy && !isError && resultText == nil {
                    Text("Done")
                } else {
                    Image(systemName: "xmark")
                        .accessibilityLabel("Close")
                }
            }
            .buttonStyle(OpGhostButtonStyle())
            .layoutPriority(1)
        }
        .padding(.leading, OpSpace.lg)
        .padding(.trailing, OpSpace.sm)
        .padding(.vertical, OpSpace.sm)
        .background(OpTheme.rail)
    }

    private var preview: some View {
        OpPanel {
            if isLoading {
                HStack(spacing: OpSpace.md) {
                    ProgressView().tint(OpSignal.active.tint)
                    Text("Reading shared items…")
                }
                .opInsetRow()
            } else if !hasContent {
                Label("No preview available. Share a link, text, or an image.", systemImage: "square.and.arrow.up")
                    .opInsetRow()
            } else {
                if let sharedURL {
                    HStack(alignment: .firstTextBaseline, spacing: OpSpace.sm) {
                        Image(systemName: "link")
                            .foregroundStyle(OpSignal.active.tint)
                            .accessibilityHidden(true)
                        Text(sharedURL)
                            .opTelemetry()
                            .lineLimit(2)
                            .truncationMode(.middle)
                    }
                    .opInsetRow()
                }
                if !sharedText.isEmpty && sharedText != sharedURL {
                    if sharedURL != nil { OpDivider(inset: OpSpace.lg) }
                    Text(sharedText)
                        .font(OpFont.body)
                        .foregroundStyle(OpTheme.ink)
                        .lineLimit(3)
                        .opInsetRow()
                }
                if imageBase64 != nil {
                    if sharedURL != nil || !sharedText.isEmpty { OpDivider(inset: OpSpace.lg) }
                    imagePreview
                }
            }
        }
        .font(OpFont.label)
        .foregroundStyle(OpTheme.inkSecondary)
    }

    private var imagePreview: some View {
        HStack(spacing: OpSpace.md) {
            if let thumbnail {
                Image(uiImage: thumbnail)
                    .resizable()
                    .scaledToFit()
                    .frame(width: thumbnailSide, height: thumbnailSide)
                    .clipShape(RoundedRectangle(cornerRadius: OpRadius.badge, style: .continuous))
                    .opCard(radius: OpRadius.badge, fill: OpTheme.canvasDeep)
                    .accessibilityHidden(true)
            } else {
                OpIconBadge("photo")
            }
            VStack(alignment: .leading, spacing: OpSpace.xxs) {
                Text("Image attached").font(OpFont.label).foregroundStyle(OpTheme.ink)
                Text("Read-only").font(OpFont.caption).foregroundStyle(OpTheme.muted)
            }
        }
        .opInsetRow()
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: OpSpace.sm) {
            OpSectionHeader("Actions")
            OpPanel {
                actionRow(icon: "link", title: "Distill URL") {
                    await runBrain(playbook: "distill_url", prompt: sharedText.isEmpty ? "Distill this link into executive signal and B2B SaaS takeaways." : sharedText)
                }
                actionDivider
                actionRow(icon: "building.2.crop.circle", title: "Build lead dossier") {
                    await runBrain(playbook: "lead_dossier", prompt: sharedText.isEmpty ? "Build a target dossier for this company." : sharedText)
                }
                actionDivider
                actionRow(icon: "paperplane.fill", title: "Draft cold reply") {
                    await runBrain(playbook: "cold_reply", prompt: sharedText.isEmpty ? "Draft a crisp reply to this." : sharedText)
                }
                actionDivider
                actionRow(icon: "tray.and.arrow.down", title: "Save to vault") {
                    await saveNote()
                }
                actionDivider
                actionRow(icon: "viewfinder", title: "Audit screenshot") {
                    await runBrain(playbook: "audit_shot", prompt: sharedText.isEmpty ? "Audit this screenshot and give the top 3 fixes." : sharedText)
                }
                actionDivider
                actionRow(icon: "terminal", title: "Run agent", detail: "Plan only") {
                    await dispatchAgent()
                }
            }
            .disabled(isLoading || isBusy)
        }
    }

    private var actionDivider: some View {
        OpDivider(inset: OpSpace.lg + OpSpace.section + OpSpace.md)
    }

    private func actionRow(icon: String, title: String, detail: String? = nil,
                           action: @escaping @MainActor () async -> Void) -> some View {
        Button {
            Task {
                guard !isBusy else { return }
                Haptics.tap()
                await action()
                if isError { Haptics.error() } else { Haptics.success() }
            }
        } label: {
            HStack(spacing: OpSpace.md) {
                OpIconBadge(icon)
                VStack(alignment: .leading, spacing: OpSpace.xxs) {
                    Text(title).font(OpFont.label).foregroundStyle(OpTheme.ink)
                    if let detail {
                        Text(detail).font(OpFont.caption).foregroundStyle(OpTheme.muted)
                    }
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if !typeSize.isAccessibilitySize {
                    Image(systemName: "arrow.right")
                        .font(OpFont.caption)
                        .foregroundStyle(OpTheme.muted)
                        .accessibilityHidden(true)
                }
            }
            .opInsetRow(vertical: OpSpace.sm)
        }
        .buttonStyle(OpPressStyle())
    }

    private func outcome(_ message: String) -> some View {
        let signal: OpSignal = isBusy ? .active : (isError ? .blocked : .ready)
        return OpPanel(fill: signal.soft, stroke: signal.border, specular: false) {
            HStack(alignment: .top, spacing: OpSpace.sm) {
                if isBusy {
                    ProgressView().controlSize(.small).tint(signal.tint)
                } else {
                    Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(signal.tint)
                        .accessibilityLabel(isError ? "Error" : "Success")
                }
                Text(message)
                    .font(OpFont.label)
                    .foregroundStyle(OpTheme.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .opInsetRow()
            .accessibilityElement(children: .combine)
        }
    }

    private func resultControls(_ result: String) -> some View {
        HStack(spacing: OpSpace.md) {
            Button {
                UIPasteboard.general.string = result
                statusText = "Copied!"
                Haptics.tap()
            } label: {
                Group {
                    if typeSize.isAccessibilitySize {
                        Text("Copy")
                    } else {
                        Label("Copy", systemImage: "doc.on.doc")
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(OpHairlineButtonStyle())

            Button("Done", action: onClose)
                .buttonStyle(OpPrimaryButtonStyle())
        }
        .padding(.horizontal, OpSpace.lg)
        .padding(.vertical, OpSpace.md)
        .background(OpTheme.rail)
    }

    private func loadItems() async {
        guard let items = extensionContext?.inputItems as? [NSExtensionItem] else { return }
        for item in items {
            for provider in item.attachments ?? [] {
                if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
                   let url = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL {
                    sharedURL = url.absoluteString
                } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
                          let text = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) as? String {
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://"), sharedURL == nil {
                        sharedURL = trimmed
                    } else {
                        sharedText = trimmed
                    }
                } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                    if let imgURL = try? await provider.loadItem(forTypeIdentifier: UTType.image.identifier) as? URL,
                       let data = try? Data(contentsOf: imgURL),
                       let img = UIImage(data: data) {
                        attachImage(img)
                    } else if let img = try? await provider.loadItem(forTypeIdentifier: UTType.image.identifier) as? UIImage {
                        attachImage(img)
                    }
                }
            }
        }
    }

    private func attachImage(_ image: UIImage) {
        imageBase64 = compressImage(image)
        let side = thumbnailSide * displayScale
        thumbnail = image.preparingThumbnail(of: CGSize(width: side, height: side))
    }

    private func compressImage(_ image: UIImage) -> String? {
        let maxSide: CGFloat = 1280
        let scale = min(1.0, maxSide / max(image.size.width, image.size.height))
        let newSize = CGSize(width: max(1, image.size.width * scale), height: max(1, image.size.height * scale))
        let renderer = UIGraphicsImageRenderer(size: newSize)
        let resized = renderer.image { _ in image.draw(in: CGRect(origin: .zero, size: newSize)) }
        return resized.jpegData(compressionQuality: 0.78)?.base64EncodedString()
    }

    private func runBrain(playbook: String, prompt: String) async {
        isBusy = true
        isError = false
        statusText = "Running \(playbook.replacingOccurrences(of: "_", with: " "))…"
        defer { isBusy = false }
        do {
            let resp = try await HubClient.shared.brainSync(
                prompt: prompt,
                model: OperatorConfig.defaultModel,
                playbook: playbook,
                useVault: true,
                url: sharedURL,
                imageBase64: imageBase64
            )
            resultText = resp.text
            statusText = "Done · saved to Runs"
        } catch {
            isError = true
            statusText = error.localizedDescription
        }
    }

    private func saveNote() async {
        isBusy = true
        isError = false
        statusText = "Saving to vault…"
        defer { isBusy = false }
        do {
            let title = sharedURL.flatMap { URL(string: $0)?.host } ?? String((sharedText.isEmpty ? "Mobile Capture" : sharedText).prefix(50))
            let body = sharedText.isEmpty ? (sharedURL ?? "Captured from Share Sheet") : sharedText
            let resp = try await HubClient.shared.captureVault(title: title, body: body, sourceURL: sharedURL, tags: ["share"])
            statusText = "Saved to \(resp.path)"
        } catch {
            isError = true
            statusText = error.localizedDescription
        }
    }

    private func dispatchAgent() async {
        isBusy = true
        isError = false
        statusText = "Dispatching \(OperatorConfig.defaultAgent.uppercased())…"
        defer { isBusy = false }
        do {
            var task = sharedText.isEmpty ? "Review and extract actionable insights from this shared item." : sharedText
            if let u = sharedURL { task += "\nSource URL: \(u)" }
            let run = try await HubClient.shared.startAgentRun(
                agent: OperatorConfig.defaultAgent,
                prompt: task,
                workspace: OperatorConfig.defaultWorkspace,
                mode: "plan"
            )
            statusText = "Started run \(run.id) in \(run.repo_name)"
        } catch {
            isError = true
            statusText = error.localizedDescription
        }
    }
}
