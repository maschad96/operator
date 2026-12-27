import SwiftUI

public struct ModuleBrowserView: View {
    public let module: ModuleMeta
    public let client: HubClient
    public let onActionResult: ((ModuleActionResult) -> Void)?

    @State private var detail: ModuleDetailResponse?
    @State private var searchText: String = ""
    @State private var selectedFacets: [String: String] = [:]
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var selectedItem: ModuleItem?
    @State private var searchDebounceTask: Task<Void, Never>?

    public init(
        module: ModuleMeta,
        client: HubClient = .shared,
        onActionResult: ((ModuleActionResult) -> Void)? = nil
    ) {
        self.module = module
        self.client = client
        self.onActionResult = onActionResult
    }

    private var accentColor: Color {
        toneColor(module.accent)
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let detail {
                    if !detail.cards.isEmpty {
                        cardsGrid(detail.cards)
                    }

                    let facets = detail.facetGroups.filter { !$0.options.isEmpty }
                    if !facets.isEmpty {
                        facetFiltersSection(facets)
                    }

                    itemsSection(detail.items)
                } else if isLoading {
                    HStack(spacing: 10) {
                        ProgressView().tint(accentColor)
                        Text("Loading \(module.title)…")
                            .font(.system(size: 13, design: .monospaced))
                            .foregroundStyle(OpTheme.muted)
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .opCard(radius: 16)
                } else if let errorMessage {
                    VStack(alignment: .leading, spacing: 10) {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(OpTheme.crimson)
                        Button("Retry") {
                            Task { await loadModule() }
                        }
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(OpTheme.mint)
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .opCard(radius: 16)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(OpTheme.canvas)
        .navigationTitle(module.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .searchable(text: $searchText, prompt: "Search \(module.title)…")
        .onChange(of: searchText) { _, _ in
            searchDebounceTask?.cancel()
            searchDebounceTask = Task {
                try? await Task.sleep(for: .milliseconds(250))
                if !Task.isCancelled {
                    await loadModule()
                }
            }
        }
        .onSubmit(of: .search) {
            searchDebounceTask?.cancel()
            Task { await loadModule() }
        }
        .refreshable {
            await loadModule()
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if isLoading && detail != nil {
                    ProgressView().controlSize(.small).tint(accentColor)
                } else {
                    Button {
                        Task { await loadModule() }
                        Haptics.tap()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
        }
        .sheet(item: $selectedItem) { item in
            ModuleDetailSheet(
                module: detail?.meta ?? module,
                item: item,
                client: client
            ) { result in
                onActionResult?(result)
                Task { await loadModule() }
            }
        }
        .task {
            await loadModule()
        }
    }

    // MARK: - KPI Cards

    private func cardsGrid(_ cards: [ModuleCard]) -> some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
            ForEach(cards) { card in
                let tint = toneColor(card.tone)
                VStack(alignment: .leading, spacing: 5) {
                    Text(card.label.uppercased())
                        .font(.system(size: 10, weight: .black, design: .monospaced))
                        .foregroundStyle(OpTheme.muted)
                        .lineLimit(1)
                    Text(card.value)
                        .font(.system(size: 19, weight: .bold, design: .monospaced))
                        .foregroundStyle(tint)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                .padding(13)
                .frame(maxWidth: .infinity, alignment: .leading)
                .opCard(radius: 15, stroke: tint.opacity(0.24))
            }
        }
    }

    // MARK: - Multi-Facet Filters

    private func facetFiltersSection(_ facets: [ModuleFacet]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("FILTERS")
                    .font(.system(size: 10.5, weight: .black, design: .monospaced))
                    .foregroundStyle(OpTheme.muted)
                Spacer()
                if !selectedFacets.isEmpty {
                    Button("Clear") {
                        selectedFacets.removeAll()
                        Haptics.tap()
                        Task { await loadModule() }
                    }
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundStyle(OpTheme.mint)
                }
            }

            ForEach(facets) { facet in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Text(facet.label.uppercased())
                            .font(.system(size: 9.5, weight: .black, design: .monospaced))
                            .foregroundStyle(OpTheme.muted)
                            .padding(.trailing, 2)

                        ForEach(facet.options) { option in
                            let isSelected = selectedFacets[facet.key] == option.value
                            Button {
                                if isSelected {
                                    selectedFacets.removeValue(forKey: facet.key)
                                } else {
                                    selectedFacets[facet.key] = option.value
                                }
                                Haptics.tap()
                                Task { await loadModule() }
                            } label: {
                                Text(option.label)
                                    .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                                    .foregroundStyle(isSelected ? OpTheme.canvas : OpTheme.ink)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5.5)
                                    .background(isSelected ? accentColor : OpTheme.surface, in: Capsule())
                                    .overlay(
                                        Capsule().strokeBorder(isSelected ? accentColor : OpTheme.hairline, lineWidth: 1)
                                    )
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Items List

    private func itemsSection(_ items: [ModuleItem]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("ITEMS (\(items.count))")
                    .font(.system(size: 10.5, weight: .black, design: .monospaced))
                    .foregroundStyle(OpTheme.muted)
                Spacer()
                if !module.subtitle.isEmpty {
                    Text(module.subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(OpTheme.muted)
                        .lineLimit(1)
                }
            }

            if items.isEmpty {
                ContentUnavailableView(
                    "No matching items",
                    systemImage: module.icon.isEmpty ? "tray" : module.icon,
                    description: Text("Try clearing filters or changing your search query.")
                )
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity)
                .opCard(radius: 16)
            } else {
                VStack(spacing: 10) {
                    ForEach(items) { item in
                        Button {
                            selectedItem = item
                            Haptics.tap()
                        } label: {
                            moduleItemRow(item)
                        }
                    }
                }
            }
        }
    }

    private func moduleItemRow(_ item: ModuleItem) -> some View {
        let tint = toneColor(item.tone)
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title)
                    .font(.system(size: 14.5, weight: .bold))
                    .foregroundStyle(OpTheme.ink)
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)

                if !item.subtitle.isEmpty {
                    Text(item.subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(OpTheme.muted)
                        .multilineTextAlignment(.leading)
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 8)

            if !item.badge.isEmpty {
                Text(item.badge)
                    .font(.system(size: 10.5, weight: .black, design: .monospaced))
                    .foregroundStyle(tint)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(tint.opacity(0.15), in: Capsule())
            }

            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(OpTheme.muted.opacity(0.6))
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .opCard(radius: 15, stroke: tint.opacity(0.18))
    }

    // MARK: - Networking

    private func loadModule() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            detail = try await client.fetchModule(
                moduleId: module.id,
                search: searchText,
                facets: selectedFacets
            )
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Detail Sheet

private struct ModuleDetailSheet: View {
    @Environment(\.dismiss) private var dismiss

    let module: ModuleMeta
    let item: ModuleItem
    let client: HubClient
    let onActionCompleted: (ModuleActionResult) -> Void

    @State private var currentMarkdown: String
    @State private var runningActionID: String?
    @State private var pendingConfirmAction: ModuleAction?
    @State private var actionFeedback: String?
    @State private var actionError: String?

    init(
        module: ModuleMeta,
        item: ModuleItem,
        client: HubClient,
        onActionCompleted: @escaping (ModuleActionResult) -> Void
    ) {
        self.module = module
        self.item = item
        self.client = client
        self.onActionCompleted = onActionCompleted
        _currentMarkdown = State(initialValue: item.detail_markdown)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    headerCard

                    if !currentMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(Array(currentMarkdown.components(separatedBy: .newlines).enumerated()), id: \.offset) { _, line in
                                markdownLine(line)
                            }
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .opCard(radius: 16)
                    }

                    if let actionFeedback, !actionFeedback.isEmpty {
                        Label(actionFeedback, systemImage: "checkmark.circle.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(OpTheme.mint)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .opCard(radius: 14, stroke: OpTheme.mint.opacity(0.35))
                    }

                    if let actionError, !actionError.isEmpty {
                        Label(actionError, systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(OpTheme.crimson)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .opCard(radius: 14, stroke: OpTheme.crimson.opacity(0.35))
                    }

                    if !item.actions.isEmpty {
                        VStack(spacing: 10) {
                            ForEach(item.actions) { action in
                                actionButton(action)
                            }
                        }
                    }
                }
                .padding(16)
            }
            .background(OpTheme.canvas)
            .navigationTitle(module.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .confirmationDialog(
                pendingConfirmAction?.label ?? "Confirm Action",
                isPresented: Binding(
                    get: { pendingConfirmAction != nil },
                    set: { if !$0 { pendingConfirmAction = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let action = pendingConfirmAction {
                    Button(action.label, role: action.style == "destructive" || action.style == "danger" ? .destructive : nil) {
                        Task { await runAction(action) }
                    }
                }
                Button("Cancel", role: .cancel) {
                    pendingConfirmAction = nil
                }
            } message: {
                if let msg = pendingConfirmAction?.confirm_text {
                    Text(msg)
                }
            }
        }
    }

    private var headerCard: some View {
        let tint = toneColor(item.tone)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                Text(item.title)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(OpTheme.ink)
                Spacer()
                if !item.badge.isEmpty {
                    Text(item.badge)
                        .font(.system(size: 11, weight: .black, design: .monospaced))
                        .foregroundStyle(tint)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(tint.opacity(0.16), in: Capsule())
                }
            }
            if !item.subtitle.isEmpty {
                Text(item.subtitle)
                    .font(.system(size: 13))
                    .foregroundStyle(OpTheme.muted)
            }
            if !item.facets.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(item.facets.sorted(by: { $0.key < $1.key }), id: \.key) { key, val in
                            Text("\(key): \(val)")
                                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(OpTheme.sky)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(OpTheme.elevated, in: Capsule())
                        }
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .opCard(radius: 16, stroke: tint.opacity(0.25))
    }

    @ViewBuilder
    private func markdownLine(_ line: String) -> some View {
        if line.hasPrefix("### ") {
            inlineMarkdown(String(line.dropFirst(4)), size: 15, weight: .bold)
                .padding(.top, 4)
        } else if line.hasPrefix("## ") {
            inlineMarkdown(String(line.dropFirst(3)), size: 16, weight: .bold)
                .padding(.top, 5)
        } else if line.hasPrefix("# ") {
            inlineMarkdown(String(line.dropFirst(2)), size: 17, weight: .bold)
                .padding(.top, 6)
        } else if line.isEmpty {
            Spacer().frame(height: 2)
        } else {
            inlineMarkdown(line, size: 14, weight: .regular)
        }
    }

    private func inlineMarkdown(_ text: String, size: CGFloat, weight: Font.Weight) -> some View {
        let attr = (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
        return Text(attr)
            .font(.system(size: size, weight: weight))
            .foregroundStyle(OpTheme.ink)
            .textSelection(.enabled)
    }

    private func actionButton(_ action: ModuleAction) -> some View {
        let isRunning = runningActionID == action.id
        let isDestructive = action.style == "destructive" || action.style == "danger"
        let isPrimary = action.style == "primary" || action.style == "mint"
        let fillColor: Color = isDestructive ? OpTheme.crimson : (isPrimary ? OpTheme.mint : OpTheme.elevated)
        let textColor: Color = (isDestructive || isPrimary) ? OpTheme.canvas : OpTheme.ink

        return Button {
            if let confirm = action.confirm_text, !confirm.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                pendingConfirmAction = action
            } else {
                Task { await runAction(action) }
            }
        } label: {
            HStack(spacing: 8) {
                if isRunning {
                    ProgressView().controlSize(.small).tint(textColor)
                }
                Text(action.label)
                    .font(.system(size: 14.5, weight: .bold))
            }
            .foregroundStyle(textColor)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(fillColor, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(isDestructive || isPrimary ? Color.clear : OpTheme.hairline, lineWidth: 1)
            )
        }
        .disabled(runningActionID != nil)
    }

    private func runAction(_ action: ModuleAction) async {
        runningActionID = action.id
        actionFeedback = nil
        actionError = nil
        defer { runningActionID = nil }
        Haptics.firm()

        do {
            let result = try await client.performModuleAction(
                moduleId: module.id,
                actionId: action.id,
                itemId: item.id
            )
            if let updatedMd = result.detail_markdown, !updatedMd.isEmpty {
                currentMarkdown = updatedMd
            }
            if result.ok {
                actionFeedback = result.message ?? "Action completed."
                Haptics.success()
                onActionCompleted(result)
            } else {
                actionError = result.message ?? "Action failed."
                Haptics.error()
            }
        } catch {
            actionError = error.localizedDescription
            Haptics.error()
        }
    }
}

private func toneColor(_ tone: String?) -> Color {
    switch (tone ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
    case "mint", "green", "ok", "good", "success", "accent":
        return OpTheme.mint
    case "amber", "yellow", "warn", "warning":
        return OpTheme.amber
    case "crimson", "red", "error", "danger", "critical":
        return OpTheme.crimson
    case "cyan":
        return .cyan
    case "sky", "blue", "info":
        return OpTheme.sky
    default:
        return OpTheme.muted
    }
}
