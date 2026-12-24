import SwiftUI
import UIKit
import UniformTypeIdentifiers

@objc(ShareViewController)
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 9/255, green: 10/255, blue: 13/255, alpha: 1)

        let root = ShareExtensionView(
            extensionContext: extensionContext,
            onClose: { [weak self] in
                self?.extensionContext?.completeRequest(returningItems: [], completionHandler: nil)
            }
        )
        let host = UIHostingController(rootView: root)
        addChild(host)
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

    @State private var sharedURL: String?
    @State private var sharedText: String = ""
    @State private var imageBase64: String?
    @State private var statusText: String?
    @State private var resultText: String?
    @State private var isBusy = false
    @State private var isError = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("OP")
                    .font(.system(size: 13, weight: .black, design: .monospaced))
                    .foregroundStyle(OpTheme.canvas)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(OpTheme.mint, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                Text("Send to Operator")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(OpTheme.ink)
                Spacer()
                Button("Close", action: onClose)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(OpTheme.muted)
            }

            if let u = sharedURL {
                Label(u, systemImage: "link")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(OpTheme.mint)
                    .lineLimit(2)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .opCard(radius: 12)
            } else if !sharedText.isEmpty {
                Text(sharedText)
                    .font(.system(size: 13))
                    .foregroundStyle(OpTheme.ink)
                    .lineLimit(3)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .opCard(radius: 12)
            } else if imageBase64 != nil {
                Label("Screenshot attached (read-only)", systemImage: "photo")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(OpTheme.mint)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .opCard(radius: 12)
            }

            if let resultText {
                ScrollView {
                    Text(resultText)
                        .font(.system(size: 13.5))
                        .foregroundStyle(OpTheme.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .padding(12)
                .opCard(radius: 14)

                HStack(spacing: 10) {
                    Button {
                        UIPasteboard.general.string = resultText
                        statusText = "Copied!"
                    } label: {
                        Label("Copy", systemImage: "doc.on.doc")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(OpTheme.mint)
                    .foregroundStyle(OpTheme.canvas)

                    Button("Done", action: onClose)
                        .buttonStyle(.bordered)
                }
            } else {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    actionTile(icon: "link", title: "Distill URL") {
                        await runBrain(playbook: "distill_url", prompt: sharedText.isEmpty ? "Distill this link into executive signal and B2B SaaS takeaways." : sharedText)
                    }
                    actionTile(icon: "building.2.crop.circle", title: "Lead Dossier") {
                        await runBrain(playbook: "lead_dossier", prompt: sharedText.isEmpty ? "Build a target dossier for this company." : sharedText)
                    }
                    actionTile(icon: "paperplane.fill", title: "Cold Reply") {
                        await runBrain(playbook: "cold_reply", prompt: sharedText.isEmpty ? "Draft a crisp reply to this." : sharedText)
                    }
                    actionTile(icon: "tray.and.arrow.down", title: "Save Note") {
                        await saveNote()
                    }
                    actionTile(icon: "viewfinder", title: "Audit Shot") {
                        await runBrain(playbook: "audit_shot", prompt: sharedText.isEmpty ? "Audit this screenshot and give the top 3 fixes." : sharedText)
                    }
                    actionTile(icon: "terminal", title: "Run Agent") {
                        await dispatchAgent()
                    }
                }
                .disabled(isBusy)
            }

            if isBusy {
                HStack(spacing: 8) {
                    ProgressView().tint(OpTheme.mint)
                    Text(statusText ?? "Working on your Mac…")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(OpTheme.muted)
                }
            } else if let statusText {
                Text(statusText)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(isError ? OpTheme.crimson : OpTheme.mint)
            }

            Spacer(minLength: 0)
        }
        .padding(16)
        .background(OpTheme.canvas)
        .preferredColorScheme(.dark)
        .task {
            await loadItems()
        }
    }

    private func actionTile(icon: String, title: String, action: @escaping () async -> Void) -> some View {
        Button {
            Task { await action() }
        } label: {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(OpTheme.mint)
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(OpTheme.ink)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .opCard(radius: 14)
        }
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
                        imageBase64 = compressImage(img)
                    } else if let img = try? await provider.loadItem(forTypeIdentifier: UTType.image.identifier) as? UIImage {
                        imageBase64 = compressImage(img)
                    }
                }
            }
        }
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
