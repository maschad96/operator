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
        toneSignal(module.accent)?.tint ?? OpTheme.muted
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: OpSpace.xl) {
                if let errorMessage {
                    loadError(errorMessage)
                }

                if let detail {
                    if !module.subtitle.isEmpty {
                        HStack(spacing: OpSpace.md) {
                            OpIconBadge(module.icon.isEmpty ? "square.grid.2x2" : module.icon,
                                        signal: toneSignal(module.accent))
                            Text(module.subtitle)
                                .font(OpFont.body)
                                .foregroundStyle(OpTheme.inkSecondary)
                        }
                    }
                    if !detail.cards.isEmpty {
                        metrics(detail.cards)
                    }
                    let facets = detail.facetGroups.filter { !$0.options.isEmpty }
                    if !facets.isEmpty || !selectedFacets.isEmpty {
                        facetFiltersSection(facets)
                    }
                    itemsSection(detail.items)
                } else if isLoading {
                    ProgressView("Loading \(module.title)…")
                        .tint(accentColor)
                        .font(OpFont.caption)
                        .foregroundStyle(OpTheme.muted)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, OpSpace.xxl)
                }
            }
            .padding(.horizontal, OpSpace.lg)
            .padding(.vertical, OpSpace.md)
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
                        .accessibilityLabel("Refreshing \(module.title)")
                } else {
                    Button {
                        Task { await loadModule() }
                        Haptics.tap()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .frame(minWidth: OpSpace.hit, minHeight: OpSpace.hit)
                    }
                    .accessibilityLabel("Refresh \(module.title)")
                }
            }
        }
        .sheet(item: $selectedItem) { item in
            ModuleDetailSheet(
                module: detail?.meta ?? module,
                item: item,
                client: client
            ) { result in
                // Pulse provides success feedback when it shows the server message.
                if onActionResult == nil || (result.message ?? "").isEmpty {
                    Haptics.success()
                }
                onActionResult?(result)
                Task { await loadModule() }
            }
            .presentationBackground(OpTheme.canvas)
            .presentationCornerRadius(OpRadius.sheet)
        }
        .task { await loadModule() }
    }

    private func loadError(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: OpSpace.xs) {
            Label(message, systemImage: "exclamationmark.triangle")
                .font(OpFont.label)
                .foregroundStyle(OpTheme.crimson)
            Button("Retry") {
                Haptics.tap()
                Task { await loadModule() }
            }
            .buttonStyle(OpGhostButtonStyle(tint: OpTheme.mint))
        }
        .opInsetRow()
        .background(OpTheme.crimsonSoft)
    }

    // MARK: - Module readings

    private func metrics(_ cards: [ModuleCard]) -> some View {
        OpPanel {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .lastTextBaseline, spacing: OpSpace.lg) {
                    ForEach(cards) { card in
                        metric(card)
                            .fixedSize(horizontal: true, vertical: false)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if cards.count > 2 {
                    // The gaps flex so each column can keep its widest reading intact.
                    Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: OpSpace.md) {
                        ForEach(Array(stride(from: 0, to: cards.count, by: 2)), id: \.self) { index in
                            GridRow(alignment: .lastTextBaseline) {
                                metric(cards[index]).fixedSize(horizontal: true, vertical: false)
                                Spacer(minLength: OpSpace.lg)
                                if index + 1 < cards.count {
                                    metric(cards[index + 1]).fixedSize(horizontal: true, vertical: false)
                                }
                                Spacer(minLength: 0)
                            }
                        }
                    }
                }
                VStack(alignment: .leading, spacing: OpSpace.md) {
                    ForEach(cards) { card in metric(card) }
                }
            }
            .opInsetRow(vertical: OpSpace.lg)
        }
    }

    private func metric(_ card: ModuleCard) -> some View {
        OpMetricTile(card.label, value: card.value, signal: toneSignal(card.tone))
    }

    // MARK: - Facets

    private func facetFiltersSection(_ facets: [ModuleFacet]) -> some View {
        VStack(alignment: .leading, spacing: OpSpace.sm) {
            OpSectionHeader("Filters") {
                if !selectedFacets.isEmpty {
                    Button("Clear") {
                        selectedFacets.removeAll()
                        Haptics.selection()
                        Task { await loadModule() }
                    }
                    .buttonStyle(OpGhostButtonStyle(tint: OpTheme.mint))
                    .accessibilityLabel("Clear all filters")
                }
            }

            if !facets.isEmpty {
                OpPanel(fill: OpTheme.rail, specular: false) {
                    ForEach(Array(facets.enumerated()), id: \.element.id) { index, facet in
                        if index > 0 { OpDivider(inset: OpSpace.lg) }
                        facetMenu(facet)
                    }
                }
            }
        }
    }

    private func facetMenu(_ facet: ModuleFacet) -> some View {
        let selected = selectedFacets[facet.key]
        let value = facet.options.first { $0.value == selected }?.label ?? selected ?? "All"
        return Menu {
            Button {
                setFacet(facet.key, value: nil)
            } label: {
                if selected == nil {
                    Label("All", systemImage: "checkmark")
                } else {
                    Text("All")
                }
            }
            .accessibilityAddTraits(selected == nil ? .isSelected : [])
            ForEach(facet.options) { option in
                let isSelected = selected == option.value
                Button {
                    setFacet(facet.key, value: isSelected ? nil : option.value)
                } label: {
                    if isSelected {
                        Label(option.label, systemImage: "checkmark")
                    } else {
                        Text(option.label)
                    }
                }
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        } label: {
            HStack(spacing: OpSpace.sm) {
                OpKeyValueRow(facet.label, value: value, signal: selected == nil ? nil : .ready)
                Image(systemName: "chevron.up.chevron.down")
                    .font(OpFont.caption)
                    .foregroundStyle(OpTheme.inkSecondary)
                    .accessibilityHidden(true)
            }
            .multilineTextAlignment(.leading)
            .padding(.trailing, OpSpace.lg)
            .contentShape(Rectangle())
        }
        .buttonStyle(OpPressStyle())
        .accessibilityLabel(facet.label)
        .accessibilityValue(value)
    }

    private func setFacet(_ key: String, value: String?) {
        guard selectedFacets[key] != value else { return }
        selectedFacets[key] = value
        Haptics.selection()
        Task { await loadModule() }
    }

    // MARK: - Results

    private func itemsSection(_ items: [ModuleItem]) -> some View {
        VStack(alignment: .leading, spacing: OpSpace.sm) {
            OpSectionHeader("Items") {
                Text("\(items.count)").opTabular()
                    .accessibilityLabel("\(items.count) items")
            }
            if items.isEmpty {
                ContentUnavailableView(
                    "No matching items",
                    systemImage: module.icon.isEmpty ? "tray" : module.icon,
                    description: Text("Try clearing filters or changing your search query.")
                )
                .foregroundStyle(OpTheme.inkSecondary)
                .padding(.vertical, OpSpace.xxl)
            } else {
                OpPanel {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { OpDivider(inset: OpSpace.lg) }
                        Button {
                            selectedItem = item
                            Haptics.tap()
                        } label: {
                            HStack(spacing: OpSpace.sm) {
                                ModuleItemHeading(item: item, isDetail: false)
                                Image(systemName: "chevron.right")
                                    .font(OpFont.caption.weight(.semibold))
                                    .foregroundStyle(OpTheme.muted)
                                    .accessibilityHidden(true)
                            }
                            .opInsetRow()
                            .accessibilityElement(children: .combine)
                        }
                        .buttonStyle(OpPressStyle())
                        .accessibilityHint("Shows item details")
                    }
                }
            }
        }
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

private struct ModuleItemHeading: View {
    let item: ModuleItem
    let isDetail: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: OpSpace.xs) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: OpSpace.sm) {
                    title
                    Spacer(minLength: 0)
                    badge
                }
                VStack(alignment: .leading, spacing: OpSpace.xs) {
                    title
                    badge
                }
            }
            if !item.subtitle.isEmpty {
                Text(item.subtitle)
                    .font(isDetail ? OpFont.body : OpFont.caption)
                    .foregroundStyle(isDetail ? OpTheme.inkSecondary : OpTheme.muted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .multilineTextAlignment(.leading)
    }

    private var title: some View {
        Text(item.title)
            .font(isDetail ? OpFont.display : OpFont.label)
            .foregroundStyle(OpTheme.ink)
            .accessibilityAddTraits(isDetail ? .isHeader : [])
    }

    @ViewBuilder
    private var badge: some View {
        if !item.badge.isEmpty {
            Text(item.badge)
                .font(OpFont.caption.weight(.semibold)).opTabular()
                .foregroundStyle(toneSignal(item.tone)?.tint ?? OpTheme.inkSecondary)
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
                VStack(alignment: .leading, spacing: OpSpace.lg) {
                    ModuleItemHeading(item: item, isDetail: true)
                    if !item.facets.isEmpty {
                        Text(item.facets.sorted(by: { $0.key < $1.key })
                            .map { "\($0.key): \($0.value)" }.joined(separator: " · "))
                            .font(OpFont.caption).opTabular()
                            .foregroundStyle(OpTheme.muted)
                    }

                    if !currentMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        OpDivider()
                        VStack(alignment: .leading, spacing: OpSpace.sm) {
                            ForEach(Array(currentMarkdown.components(separatedBy: .newlines).enumerated()), id: \.offset) { _, line in
                                markdownLine(line)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    if let actionFeedback, !actionFeedback.isEmpty {
                        outcome(actionFeedback, signal: .ready, systemImage: "checkmark.circle.fill")
                    } else if let actionError, !actionError.isEmpty {
                        outcome(actionError, signal: .blocked, systemImage: "exclamationmark.triangle.fill")
                    }

                    if !item.actions.isEmpty {
                        VStack(spacing: OpSpace.sm) {
                            ForEach(item.actions) { action in
                                actionButton(action)
                            }
                        }
                        .disabled(runningActionID != nil)
                    }
                }
                .padding(OpSpace.lg)
            }
            .background(OpTheme.canvas)
            .navigationTitle(module.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .buttonStyle(OpGhostButtonStyle(tint: OpTheme.mint))
                }
            }
            .confirmationDialog(
                pendingConfirmAction?.label ?? "Confirm action",
                isPresented: Binding(
                    get: { pendingConfirmAction != nil },
                    set: { if !$0 { pendingConfirmAction = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let action = pendingConfirmAction {
                    Button(action.label, role: action.isDestructive ? .destructive : nil) {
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

    @ViewBuilder
    private func markdownLine(_ line: String) -> some View {
        if line.hasPrefix("### ") {
            inlineMarkdown(String(line.dropFirst(4)))
                .font(OpFont.label)
                .padding(.top, OpSpace.xs)
                .accessibilityAddTraits(.isHeader)
        } else if line.hasPrefix("## ") {
            inlineMarkdown(String(line.dropFirst(3)))
                .font(OpFont.section)
                .padding(.top, OpSpace.sm)
                .accessibilityAddTraits(.isHeader)
        } else if line.hasPrefix("# ") {
            inlineMarkdown(String(line.dropFirst(2)))
                .font(OpFont.section.bold())
                .padding(.top, OpSpace.md)
                .accessibilityAddTraits(.isHeader)
        } else if line.isEmpty {
            Spacer(minLength: OpSpace.xxs)
        } else {
            inlineMarkdown(line).font(OpFont.body)
        }
    }

    private func inlineMarkdown(_ text: String) -> some View {
        let attr = (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
        return Text(attr)
            .foregroundStyle(OpTheme.ink)
            .textSelection(.enabled)
    }

    private func outcome(_ message: String, signal: OpSignal, systemImage: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: OpSpace.sm) {
            Image(systemName: systemImage).accessibilityHidden(true)
            Text(message).font(OpFont.label)
        }
        .foregroundStyle(signal.tint)
        .opInsetRow()
        .background(signal.soft)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(signal == .ready ? "Success, \(message)" : "Error, \(message)")
    }

    @ViewBuilder
    private func actionButton(_ action: ModuleAction) -> some View {
        let isRunning = runningActionID == action.id
        if action.isDestructive {
            Button(role: .destructive) {
                requestAction(action)
            } label: {
                actionLabel(action)
            }
            .buttonStyle(OpHairlineButtonStyle(tint: OpTheme.crimson))
            .accessibilityHint("Destructive action")
        } else if action.id == item.actions.first(where: { $0.style == "primary" || $0.style == "mint" })?.id {
            OpPrimaryButton(action.label, isLoading: isRunning) {
                requestAction(action)
            }
        } else if action.style == "ghost" {
            Button { requestAction(action) } label: { actionLabel(action) }
                .buttonStyle(OpGhostButtonStyle())
        } else {
            Button { requestAction(action) } label: { actionLabel(action) }
                .buttonStyle(OpHairlineButtonStyle())
        }
    }

    private func actionLabel(_ action: ModuleAction) -> some View {
        let isRunning = runningActionID == action.id
        return HStack(spacing: OpSpace.sm) {
            if isRunning {
                ProgressView().controlSize(.small).tint(OpTheme.inkSecondary).accessibilityHidden(true)
            } else if action.isDestructive {
                Image(systemName: "exclamationmark.triangle").accessibilityHidden(true)
            }
            Text(action.label)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityValue(isRunning ? "In progress" : "")
    }

    private func requestAction(_ action: ModuleAction) {
        guard runningActionID == nil else { return }
        if let confirm = action.confirm_text, !confirm.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            pendingConfirmAction = action
        } else {
            Task { await runAction(action) }
        }
    }

    private func runAction(_ action: ModuleAction) async {
        guard runningActionID == nil else { return }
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
            let message = result.message ?? ""
            if result.ok {
                actionFeedback = message.isEmpty ? "Action completed." : message
                onActionCompleted(result)
            } else {
                actionError = message.isEmpty ? "Action failed." : message
                Haptics.error()
            }
        } catch {
            actionError = error.localizedDescription
            Haptics.error()
        }
    }
}

private extension ModuleAction {
    var isDestructive: Bool { style == "destructive" || style == "danger" }
}

private func toneSignal(_ tone: String?) -> OpSignal? {
    switch (tone ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
    case "mint", "green", "ok", "good", "success", "accent":
        return .ready
    case "amber", "yellow", "warn", "warning":
        return .pending
    case "crimson", "red", "error", "danger", "critical":
        return .blocked
    case "cyan", "sky", "blue", "info":
        return .active
    default:
        return nil
    }
}
