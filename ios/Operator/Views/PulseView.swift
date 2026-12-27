import SwiftUI

struct PulseView: View {
    @EnvironmentObject private var store: OperatorStore
    @State private var showQuickCapture = false
    @State private var handoffBusyProvider: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: OpSpace.xxl) {
                    hostHeroCard
                    shortcutsSection
                    usageLimitsSection
                    modulesSection
                    servicesSection
                    reposSection
                    setupSection
                }
                .padding(.horizontal, OpSpace.lg)
                .padding(.vertical, OpSpace.md)
            }
            .background(OpTheme.canvas)
            .navigationTitle("Pulse")
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        showQuickCapture = true
                        Haptics.tap()
                    } label: {
                        Image(systemName: "square.and.pencil")
                            .frame(minWidth: OpSpace.hit, minHeight: OpSpace.hit)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Quick note to vault")
                    Button {
                        Haptics.tap()
                        Task { await refreshDashboard() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .opPulse(active: store.isRefreshingPulse)
                            .frame(minWidth: OpSpace.hit, minHeight: OpSpace.hit)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Refresh Pulse")
                }
            }
            .refreshable {
                await refreshDashboard()
            }
            .sheet(isPresented: $showQuickCapture) {
                QuickCaptureSheet()
                    .environmentObject(store)
                    .presentationBackground(OpTheme.canvas)
                    .presentationCornerRadius(OpRadius.sheet)
            }
        }
    }

    private func refreshDashboard() async {
        async let p: Void = store.refreshPulse()
        async let u: Void = store.refreshUsage(force: true)
        async let m: Void = store.refreshModules()
        _ = await (p, u, m)
    }

    // MARK: - Hub health

    private var hostHeroCard: some View {
        OpPanel {
            VStack(alignment: .leading, spacing: OpSpace.xs) {
                OpSectionHeader(store.pulse?.host.hostname ?? "Mac Operator Hub") {
                    connectionStatus
                }
                if let chip = store.pulse?.host.chip, !chip.isEmpty {
                    Text(chip).opTelemetry().foregroundStyle(OpTheme.muted)
                }
                if showingSnapshot {
                    Text("Showing cached readings from the last successful refresh.")
                        .font(OpFont.caption).foregroundStyle(OpTheme.inkSecondary)
                }
            }
            .opInsetRow()

            if let host = store.pulse?.host {
                OpDivider(inset: OpSpace.lg)
                hostReadings(host)
            }
            if !store.isRefreshingPulse && !hubConnected {
                OpDivider()
                connectionActions
            }
        }
    }

    private var hubConnected: Bool {
        store.isConnected && store.connectionError == nil && !store.isTailscaleError
    }

    private var showingSnapshot: Bool { store.pulse != nil && !hubConnected }

    @ViewBuilder
    private var connectionStatus: some View {
        if store.isRefreshingPulse {
            OpStatusPill(store.pulse == nil ? "Loading" : "Refreshing", signal: .active,
                         systemImage: "arrow.clockwise", active: true)
        } else if store.isTailscaleError {
            OpStatusPill("Tailscale offline", signal: .blocked, systemImage: "lock.slash")
        } else if showingSnapshot {
            OpStatusPill("Cached", signal: .pending, systemImage: "clock")
        } else if hubConnected {
            OpStatusPill("Connected", signal: .ready, systemImage: "checkmark")
        } else {
            OpStatusPill("Not connected", signal: .blocked, systemImage: "wifi.slash")
        }
    }

    private func hostReadings(_ host: HostMetrics) -> some View {
        let memory = OpMetricTile(
            "Memory used", value: String(format: "%.1f GB", host.memory.used_gb),
            caption: String(format: "%.0f GB total · %d%%", host.memory.total_gb, host.memory.percent),
            signal: host.memory.percent > 85 ? .pending : nil
        )
        let disk = OpMetricTile(
            "Disk free", value: diskSize(host.disk.free_gb),
            caption: "\(diskSize(host.disk.total_gb)) total"
        )
        let load = OpMetricTile("Load average", value: host.load.first.map { String(format: "%.2f", $0) } ?? "—")
        let uptime = OpMetricTile("Uptime", value: formatUptime(host.uptime_seconds))

        return ViewThatFits(in: .horizontal) {
            Grid(alignment: .topLeading, horizontalSpacing: OpSpace.lg, verticalSpacing: OpSpace.lg) {
                GridRow {
                    memory
                    disk
                }
                GridRow {
                    load
                    uptime
                }
            }
            VStack(alignment: .leading, spacing: OpSpace.md) {
                memory
                disk
                load
                uptime
            }
        }
        .opInsetRow()
    }

    private func diskSize(_ gb: Double) -> String {
        gb >= 1024 ? String(format: "%.1f TB", gb / 1024) : String(format: "%.1f GB", gb)
    }

    private func formatUptime(_ seconds: Int) -> String {
        let days = seconds / 86400
        let hours = (seconds % 86400) / 3600
        let minutes = (seconds % 3600) / 60
        if days > 0 { return "\(days)d \(hours)h" }
        return "\(hours)h \(minutes)m"
    }

    private var connectionActions: some View {
        VStack(alignment: .leading, spacing: OpSpace.sm) {
            if let error = store.connectionError, !error.isEmpty {
                Text(error)
                    .font(OpFont.caption).foregroundStyle(OpTheme.inkSecondary)
            }
            if store.isTailscaleError {
                OpPrimaryButton("Open Tailscale", systemImage: "lock.shield") {
                    Haptics.tap()
                    store.openTailscaleApp()
                }
            }
            PulsePair {
                Button("Retry") {
                    Haptics.tap()
                    Task { await store.refreshPulse() }
                }
                .buttonStyle(OpGhostButtonStyle(tint: OpTheme.mint))
                .accessibilityLabel("Retry hub connection")
            } trailing: {
                Button("Connection settings", action: openPairing)
                    .buttonStyle(OpGhostButtonStyle())
            }
        }
        .opInsetRow()
        .background(OpTheme.rail)
    }

    // MARK: - Shortcuts

    private var shortcutsSection: some View {
        VStack(alignment: .leading, spacing: OpSpace.sm) {
            OpSectionHeader("Quick actions")
            OpPanel {
                Button(action: openProjects) {
                    destination("Projects", icon: "folder",
                                subtitle: store.allProjects.isEmpty ? "Browse or create" : "\(store.allProjects.count) projects")
                }
                destinationDivider
                Button {
                    showQuickCapture = true
                    Haptics.tap()
                } label: {
                    destination("Quick note", icon: "square.and.pencil", subtitle: "Save to vault")
                }
            }
            .buttonStyle(OpPressStyle())
        }
    }

    private var destinationDivider: some View {
        OpDivider(inset: OpSpace.lg + OpSpace.section + OpSpace.md)
    }

    private func destination(_ title: String, icon: String, subtitle: String, signal: OpSignal? = nil) -> some View {
        HStack(spacing: OpSpace.md) {
            OpIconBadge(icon, signal: signal)
            VStack(alignment: .leading, spacing: OpSpace.xxs) {
                Text(title).font(OpFont.label).foregroundStyle(OpTheme.ink)
                Text(subtitle).font(OpFont.caption).opTabular().foregroundStyle(OpTheme.muted)
            }
            Spacer(minLength: 0)
            chevron
        }
        .multilineTextAlignment(.leading)
        .opInsetRow()
        .accessibilityElement(children: .combine)
    }

    private var chevron: some View {
        Image(systemName: "chevron.right")
            .font(OpFont.caption).foregroundStyle(OpTheme.muted)
            .accessibilityHidden(true)
    }

    // MARK: - Hub modules

    private var modulesSection: some View {
        VStack(alignment: .leading, spacing: OpSpace.sm) {
            OpSectionHeader("Hub modules") {
                if store.isLoadingModules {
                    ProgressView().tint(OpTheme.sky).accessibilityLabel("Loading modules")
                }
            }
            OpPanel {
                if store.modules.isEmpty {
                    placeholder(store.isLoadingModules ? "Loading modules…" : "No hub modules available.")
                } else {
                    ForEach(store.modules) { module in
                        if module.id != store.modules.first?.id { destinationDivider }
                        NavigationLink {
                            ModuleBrowserView(module: module, client: store.client) { result in
                                if let msg = result.message, !msg.isEmpty {
                                    store.showToast(msg, isError: !result.ok)
                                }
                            }
                        } label: {
                            destination(module.title,
                                        icon: module.icon.isEmpty ? "square.grid.2x2.fill" : module.icon,
                                        subtitle: module.subtitle.isEmpty ? module.id : module.subtitle,
                                        signal: moduleSignal(module.accent))
                        }
                        .buttonStyle(OpPressStyle())
                    }
                }
            }
        }
    }

    private func moduleSignal(_ accent: String) -> OpSignal? {
        switch accent.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "amber", "yellow", "warning": .pending
        case "sky", "blue", "info": .active
        case "crimson", "red", "danger": .blocked
        case "mint", "green", "success": .ready
        default: nil
        }
    }

    private func placeholder(_ message: String) -> some View {
        Text(message).font(OpFont.caption).foregroundStyle(OpTheme.muted).opInsetRow()
    }

    // MARK: - Usage limits

    private var usageLimitsSection: some View {
        VStack(alignment: .leading, spacing: OpSpace.sm) {
            OpSectionHeader("Usage limits") {
                Button("Refresh") {
                    Haptics.tap()
                    Task { await store.refreshUsage(force: true) }
                }
                .buttonStyle(OpGhostButtonStyle(tint: OpTheme.mint))
                .accessibilityLabel("Refresh provider quotas")
            }
            if let providers = store.usage?.providers, !providers.isEmpty {
                ForEach(providers) { provider in
                    quotaPanel(provider)
                }
            } else {
                OpPanel {
                    placeholder("No quota readings available. Refresh to check again.")
                }
            }
        }
    }

    private func quotaPanel(_ provider: ProviderUsage) -> some View {
        let isLowQuota = (provider.low_quota == true)
            || ((provider.min_remaining_percent ?? 100) <= 15)
            || provider.buckets.contains(where: { $0.remaining_percent <= 15 })
        return OpPanel {
            PulsePair {
                HStack(spacing: OpSpace.sm) {
                    OpIconBadge(provider.provider == "gemini" ? "sparkles" : "chevron.left.forwardslash.chevron.right")
                    VStack(alignment: .leading, spacing: OpSpace.xxs) {
                        Text(provider.label).font(OpFont.section).foregroundStyle(OpTheme.ink)
                        if !provider.plan.isEmpty {
                            Text(provider.plan).font(OpFont.caption).foregroundStyle(OpTheme.muted)
                        }
                    }
                }
            } trailing: {
                if !provider.available {
                    OpStatusPill("Unavailable", signal: .blocked, systemImage: "exclamationmark.circle")
                } else if isLowQuota {
                    OpStatusPill("Low quota", signal: .pending, systemImage: "exclamationmark.triangle")
                }
            }
            .opInsetRow()
            .accessibilityElement(children: .combine)

            if provider.available {
                ForEach(provider.buckets) { bucket in
                    OpDivider(inset: OpSpace.lg)
                    quotaBarRow(bucket)
                }
                if provider.buckets.isEmpty && (provider.extra_groups ?? []).isEmpty {
                    OpDivider(inset: OpSpace.lg)
                    placeholder("No quota readings available.")
                }
                ForEach(provider.extra_groups ?? []) { group in
                    OpDivider(inset: OpSpace.lg)
                    Text(group.name)
                        .font(OpFont.label).foregroundStyle(OpTheme.inkSecondary)
                        .accessibilityAddTraits(.isHeader)
                        .padding(.horizontal, OpSpace.lg).padding(.top, OpSpace.md)
                    if group.buckets.isEmpty {
                        placeholder("No quota readings available.")
                    }
                    ForEach(group.buckets) { bucket in
                        quotaBarRow(bucket)
                    }
                }
                if isLowQuota {
                    OpDivider()
                    fallbackAction(provider)
                }
            } else if let error = provider.error, !error.isEmpty {
                OpDivider(inset: OpSpace.lg)
                placeholder(error)
            }
        }
    }

    private func quotaBarRow(_ bucket: QuotaBucket) -> some View {
        let pct = bucket.remaining_percent
        let signal: OpSignal = pct <= 15 ? .blocked : (pct < 40 ? .pending : .ready)
        return VStack(alignment: .leading, spacing: OpSpace.xs) {
            PulsePair {
                Text(bucket.name).font(OpFont.label).foregroundStyle(OpTheme.ink)
            } trailing: {
                Text("\(Int(pct.rounded()))% left")
                    .font(OpFont.label).opTabular().foregroundStyle(signal.tint)
            }
            ProgressView(value: min(100, max(0, pct)), total: 100)
                .progressViewStyle(.linear)
                .tint(signal.tint)
                .accessibilityHidden(true)
            if let reset = formatResetCountdown(bucket.reset_time) {
                Text("Resets \(reset)").opTelemetry().foregroundStyle(OpTheme.muted)
            }
        }
        .opInsetRow()
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func fallbackAction(_ provider: ProviderUsage) -> some View {
        let fallback = provider.recommended_fallback
            ?? store.usage?.recommended_fallback
            ?? (provider.provider == "codex" ? "claude" : "codex")
        if let run = matchingRunForProvider(provider.provider) {
            VStack(alignment: .leading, spacing: OpSpace.sm) {
                Text("\(run.isActive ? "Active run" : "Run") · \(run.repo_name)")
                    .font(OpFont.caption).foregroundStyle(OpTheme.inkSecondary)
                OpPrimaryButton("Hand off to \(fallback.uppercased())", systemImage: "arrow.triangle.swap",
                                isLoading: handoffBusyProvider == provider.provider) {
                    Task { await triggerQuotaHandoff(provider: provider.provider, run: run, fallback: fallback) }
                }
                .accessibilityHint("Hands off the run for \(run.repo_name).")
                .disabled(handoffBusyProvider != nil)
            }
            .opInsetRow()
        } else {
            Button {
                store.selectedAgent = fallback
                store.savePreferences()
                store.showToast("Default agent switched to \(fallback.uppercased())")
            } label: {
                Label("Change default to \(fallback.uppercased())", systemImage: "arrow.triangle.swap")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(OpGhostButtonStyle(tint: OpTheme.mint))
            .padding(.horizontal, OpSpace.sm)
        }
    }

    private func formatResetCountdown(_ iso: String?) -> String? {
        guard let iso, !iso.isEmpty else { return nil }
        let f = ISO8601DateFormatter()
        let standard = f.date(from: iso)
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let target = standard ?? f.date(from: iso) else { return nil }
        let secs = Int(target.timeIntervalSinceNow)
        if secs <= 0 { return "soon" }
        let days = secs / 86400
        let hours = (secs % 86400) / 3600
        let mins = (secs % 3600) / 60
        if days > 0 { return "in \(days)d \(hours)h" }
        if hours > 0 { return "in \(hours)h \(mins)m" }
        return "in \(max(1, mins))m"
    }

    private func matchingRunForProvider(_ provider: String) -> AgentRun? {
        let allRuns = store.runs + store.agentThreads.map(\.latest_run)
        let matches: (AgentRun) -> Bool = { run in
            run.agent == provider || (provider == "gemini" && run.agent == "agy")
        }
        if let active = allRuns.first(where: { $0.isActive && matches($0) }) {
            return active
        }
        return allRuns.first(where: matches)
    }

    private func triggerQuotaHandoff(provider: String, run: AgentRun, fallback: String) async {
        guard handoffBusyProvider == nil else { return }
        handoffBusyProvider = provider
        defer { handoffBusyProvider = nil }
        Haptics.firm()
        do {
            _ = try await store.handoffRun(runId: run.id, targetAgent: fallback)
            store.selectedTab = .runs
        } catch {
            store.showToast(error.localizedDescription, isError: true)
        }
    }

    // MARK: - Services

    private var servicesSection: some View {
        let services = store.pulse?.services ?? []
        return VStack(alignment: .leading, spacing: OpSpace.sm) {
            OpSectionHeader("Services") {
                if showingSnapshot {
                    Text("Cached")
                }
            }
            OpPanel {
                if services.isEmpty {
                    placeholder(store.isRefreshingPulse ? "Checking services…" : "No service readings available.")
                }
                ForEach(services) { service in
                    if service.id != services.first?.id {
                        OpDivider(inset: OpSpace.lg)
                    }
                    VStack(alignment: .leading, spacing: OpSpace.xs) {
                        PulsePair {
                            Text(service.name).font(OpFont.label).foregroundStyle(OpTheme.ink)
                        } trailing: {
                            Label(service.online ? "Online" : "Offline",
                                  systemImage: service.online ? "checkmark.circle" : "xmark.circle")
                                .font(OpFont.caption)
                                .foregroundStyle(service.online ? OpTheme.mint : OpTheme.crimson)
                        }
                        if !service.detail.isEmpty {
                            Text(service.detail).font(OpFont.caption).opTabular().foregroundStyle(OpTheme.muted)
                        }
                    }
                    .opInsetRow()
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    // MARK: - Workspaces

    private func openProjects() {
        store.showProjectExplorer = true
        Haptics.tap()
    }

    private var reposSection: some View {
        let repos = store.pulse?.repos.prefix(8) ?? []
        return VStack(alignment: .leading, spacing: OpSpace.sm) {
            OpSectionHeader("Active repositories") {
                Button(action: openProjects) {
                    Label("Projects (\(store.allProjects.count))", systemImage: "folder.badge.plus").opTabular()
                }
                .buttonStyle(OpGhostButtonStyle(tint: OpTheme.mint))
                .accessibilityHint("Browse or create a project.")
            }
            OpPanel {
                if repos.isEmpty {
                    placeholder("No active repositories to display.")
                }
                ForEach(repos) { repo in
                    if repo.id != repos.first?.id { OpDivider(inset: OpSpace.lg) }
                    Button {
                        store.selectWorkspace(path: repo.path, label: repo.name)
                        store.mode = .agent
                        store.selectedTab = .command
                    } label: {
                        repoRow(repo)
                    }
                    .buttonStyle(OpPressStyle())
                    .accessibilityHint("Opens this workspace in Agent mode.")
                }
            }
        }
    }

    private func repoRow(_ repo: RepoInfo) -> some View {
        HStack(spacing: OpSpace.sm) {
            VStack(alignment: .leading, spacing: OpSpace.xs) {
                PulsePair {
                    Text(repo.name).font(OpFont.label).foregroundStyle(OpTheme.ink)
                } trailing: {
                    if repo.dirty > 0 {
                        Text("\(repo.dirty) dirty").opTelemetry().foregroundStyle(OpTheme.amber)
                    }
                }
                if !repo.branch.isEmpty {
                    Text(repo.branch).opTelemetry().foregroundStyle(OpTheme.inkSecondary)
                        .accessibilityLabel("Branch \(repo.branch)")
                }
                if !repo.last_commit.isEmpty {
                    Text(repo.last_commit).font(OpFont.caption).foregroundStyle(OpTheme.muted)
                }
            }
            chevron
        }
        .multilineTextAlignment(.leading)
        .opInsetRow()
        .accessibilityElement(children: .combine)
    }

    // MARK: - Defaults and settings

    private var modelOptions: [(id: String, label: String)] {
        [("auto", "Auto (TensorFold + Vision)")] + store.models.filter { $0.id != "auto" }.map {
            ($0.id, $0.vision ? "\($0.label) · Vision" : $0.label)
        }
    }

    private var setupSection: some View {
        VStack(alignment: .leading, spacing: OpSpace.sm) {
            OpSectionHeader("Defaults")
            OpPanel {
                preferenceMenu("Brain model", value: store.activeModelShortLabel,
                               selection: $store.selectedModel, options: modelOptions)
                OpDivider(inset: OpSpace.lg)
                preferenceMenu("Default agent", value: store.selectedAgent.uppercased(),
                               selection: $store.selectedAgent, options: store.availableAgents.map { ($0, $0.uppercased()) })
                OpDivider(inset: OpSpace.lg)
                preferenceMenu("Default effort", value: (EffortLevel(rawValue: store.selectedEffort) ?? .medium).shortLabel,
                               selection: $store.selectedEffort, options: EffortLevel.allCases.map { ($0.rawValue, $0.label) })
            }

            OpSectionHeader("Settings").padding(.top, OpSpace.lg)
            OpPanel {
                Button(action: openPairing) {
                    destination("Connection & token", icon: "key", subtitle: "Pair with the Mac hub")
                }
                .buttonStyle(OpPressStyle())
                OpDivider(inset: OpSpace.lg)
                OpKeyValueRow("Photos", value: "Read-only")
                OpDivider(inset: OpSpace.lg)
                VStack(alignment: .leading, spacing: OpSpace.xs) {
                    Text("Action Button")
                        .font(OpFont.label).foregroundStyle(OpTheme.ink)
                    Text("In Settings, open Action Button → Shortcut and choose **Ask Operator (Voice)** to launch a voice command.")
                        .font(OpFont.caption).foregroundStyle(OpTheme.muted)
                }
                .opInsetRow()
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func openPairing() {
        Haptics.tap()
        store.showPairing = true
    }

    // A saved model or agent may be absent from the hub's current list.
    private func preferenceMenu(_ title: String, value: String, selection: Binding<String>,
                                options: [(id: String, label: String)]) -> some View {
        Menu {
            ForEach(options, id: \.id) { option in
                let selected = selection.wrappedValue == option.id
                Button {
                    selection.wrappedValue = option.id
                    store.savePreferences()
                    if !selected { Haptics.selection() }
                } label: {
                    if selected {
                        Label(option.label, systemImage: "checkmark")
                    } else {
                        Text(option.label)
                    }
                }
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        } label: {
            PulsePair {
                Text(title).font(OpFont.label).foregroundStyle(OpTheme.ink)
            } trailing: {
                HStack(spacing: OpSpace.sm) {
                    Text(value).font(OpFont.label)
                    Image(systemName: "chevron.up.chevron.down").font(OpFont.caption).accessibilityHidden(true)
                }
                .foregroundStyle(OpTheme.mint)
            }
            .multilineTextAlignment(.leading)
            .opInsetRow()
        }
        .buttonStyle(OpPressStyle())
        .accessibilityLabel(title)
        .accessibilityValue(value)
    }
}

private struct PulsePair<Leading: View, Trailing: View>: View {
    @ViewBuilder let leading: Leading
    @ViewBuilder let trailing: Trailing

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: OpSpace.sm) {
                leading
                Spacer(minLength: 0)
                trailing
            }
            VStack(alignment: .leading, spacing: OpSpace.xs) {
                leading
                trailing
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct QuickCaptureSheet: View {
    @EnvironmentObject private var store: OperatorStore
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var bodyText = ""
    @State private var saving = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: OpSpace.lg) {
                    OpSectionHeader("Notes Vault Inbox")
                    OpPanel {
                        TextField("Note title (optional)", text: $title,
                                  prompt: Text("Note title (optional)").foregroundColor(OpTheme.muted))
                            .font(OpFont.section)
                            .frame(minHeight: OpSpace.hit)
                            .opInsetRow(vertical: OpSpace.xs)
                        OpDivider(inset: OpSpace.lg)
                        TextField("Note body", text: $bodyText,
                                  prompt: Text("Write a thought, task or link…").foregroundColor(OpTheme.muted),
                                  axis: .vertical)
                            .lineLimit(4...10)
                            .font(OpFont.body)
                            .opInsetRow()
                    }
                    .foregroundStyle(OpTheme.ink)
                    OpPrimaryButton("Save note", systemImage: "square.and.arrow.down", isLoading: saving) {
                        saving = true
                        Task {
                            await store.saveToObsidian(
                                title: title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Mobile Note" : title,
                                body: bodyText
                            )
                            saving = false
                            dismiss()
                        }
                    }
                    .disabled(bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || saving)
                }
                .padding(OpSpace.lg)
            }
            .background(OpTheme.canvas)
            .navigationTitle("Quick note")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                        .buttonStyle(OpGhostButtonStyle())
                }
            }
        }
    }
}
