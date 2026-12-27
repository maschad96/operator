import SwiftUI
import UIKit

struct PulseView: View {
    @EnvironmentObject private var store: OperatorStore
    @State private var showQuickCapture = false
    @State private var handoffBusyProvider: String?

    var body: some View {
        NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        hostHeroCard
                        shortcutsGrid
                        modulesSection
                        usageLimitsSection
                        servicesGrid
                        reposSection
                        setupSection
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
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
                        }
                        .accessibilityLabel("Quick note to vault")
                        Button {
                            Task {
                                async let p: Void = store.refreshPulse()
                                async let u: Void = store.refreshUsage(force: true)
                                async let m: Void = store.refreshModules()
                                _ = await (p, u, m)
                            }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                }
                .refreshable {
                    async let p: Void = store.refreshPulse()
                    async let u: Void = store.refreshUsage(force: true)
                    async let m: Void = store.refreshModules()
                    _ = await (p, u, m)
                }
                .sheet(isPresented: $showQuickCapture) {
                    QuickCaptureSheet()
                        .environmentObject(store)
                }
        }
    }

    // MARK: - Critical Shortcuts Grid
    private var shortcutsGrid: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("QUICK ACTIONS")
                .font(.system(size: 11, weight: .black, design: .monospaced))
                .foregroundStyle(OpTheme.muted)

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                Button {
                    store.showProjectExplorer = true
                    Haptics.tap()
                } label: {
                    shortcutTile(
                        icon: "folder.fill",
                        tint: OpTheme.amber,
                        title: "Projects",
                        subtitle: store.allProjects.isEmpty ? "Browse / New" : "\(store.allProjects.count) projects"
                    )
                }

                Button {
                    showQuickCapture = true
                    Haptics.tap()
                } label: {
                    shortcutTile(
                        icon: "square.and.pencil",
                        tint: OpTheme.mint,
                        title: "Quick Note",
                        subtitle: "Save to vault"
                    )
                }
            }
        }
    }

    private func shortcutTile(icon: String, tint: Color, title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Image(systemName: icon)
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(tint)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(OpTheme.muted.opacity(0.6))
            }
            Text(title)
                .font(.system(size: 14.5, weight: .bold))
                .foregroundStyle(OpTheme.ink)
                .lineLimit(1)
            Text(subtitle)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(OpTheme.muted)
                .lineLimit(1)
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .opCard(radius: 16, stroke: tint.opacity(0.22))
    }

    // MARK: - R5: Declarative Hub Modules
    private var modulesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("HUB MODULES")
                    .font(.system(size: 11, weight: .black, design: .monospaced))
                    .foregroundStyle(OpTheme.muted)
                Spacer()
                if store.isLoadingModules {
                    ProgressView().controlSize(.mini).tint(OpTheme.mint)
                }
            }

            if store.modules.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "puzzlepiece.extension")
                        .foregroundStyle(OpTheme.muted)
                    Text(store.isLoadingModules ? "Loading Hub modules…" : "No declarative Hub modules available.")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(OpTheme.muted)
                }
                .padding(13)
                .frame(maxWidth: .infinity, alignment: .leading)
                .opCard(radius: 15)
            } else {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    ForEach(store.modules) { module in
                        let tint = moduleAccentColor(module.accent)
                        NavigationLink {
                            ModuleBrowserView(module: module, client: store.client) { result in
                                if let msg = result.message, !msg.isEmpty {
                                    store.showToast(msg, isError: !result.ok)
                                }
                            }
                        } label: {
                            shortcutTile(
                                icon: module.icon.isEmpty ? "square.grid.2x2.fill" : module.icon,
                                tint: tint,
                                title: module.title,
                                subtitle: module.subtitle.isEmpty ? module.id : module.subtitle
                            )
                        }
                    }
                }
            }
        }
    }

    private func moduleAccentColor(_ accent: String) -> Color {
        switch accent.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "amber", "yellow", "warning": return OpTheme.amber
        case "sky", "blue", "info": return OpTheme.sky
        case "crimson", "red", "danger": return OpTheme.crimson
        default: return OpTheme.mint
        }
    }

    // MARK: - Host Card
    private var hostHeroCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(store.pulse?.host.hostname ?? "Mac Operator Hub")
                        .font(.system(size: 19, weight: .bold))
                        .foregroundStyle(OpTheme.ink)
                    Text(store.pulse?.host.chip ?? (store.isTailscaleError ? "Tailscale offline" : "Connecting…"))
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(OpTheme.muted)
                }
                Spacer()
                HStack(spacing: 6) {
                    Circle()
                        .fill(store.isConnected ? OpTheme.mint : OpTheme.crimson)
                        .frame(width: 8, height: 8)
                    Text(store.isConnected ? "LIVE" : "OFFLINE")
                        .font(.system(size: 11, weight: .black, design: .monospaced))
                        .foregroundStyle(store.isConnected ? OpTheme.mint : OpTheme.crimson)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(OpTheme.elevated, in: Capsule())
            }

            if let host = store.pulse?.host {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("RAM")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundStyle(OpTheme.muted)
                        Spacer()
                        Text(String(format: "%.1f / %.0f GB (%d%%)", host.memory.used_gb, host.memory.total_gb, host.memory.percent))
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(OpTheme.ink)
                    }
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(OpTheme.elevated)
                            Capsule()
                                .fill(host.memory.percent > 85 ? OpTheme.amber : OpTheme.mint)
                                .frame(width: max(8, geo.size.width * CGFloat(host.memory.percent) / 100.0))
                        }
                    }
                    .frame(height: 6)
                }

                HStack(spacing: 12) {
                    metricPill(label: "FREE DISK", value: String(format: "%.1f TB", host.disk.free_gb / 1024.0))
                    metricPill(label: "LOAD", value: host.load.first.map { String(format: "%.2f", $0) } ?? "—")
                    metricPill(label: "UPTIME", value: formatUptime(host.uptime_seconds))
                }
            } else if store.isTailscaleError {
                Button {
                    store.openTailscaleApp()
                } label: {
                    Label("Open Tailscale to Connect", systemImage: "lock.shield.fill")
                        .font(.system(size: 13, weight: .bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.borderedProminent)
                .tint(OpTheme.amber)
            }
        }
        .padding(16)
        .opCard(radius: 20, stroke: store.isConnected ? OpTheme.mint.opacity(0.28) : OpTheme.hairline)
    }

    private func metricPill(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundStyle(OpTheme.muted)
            Text(value)
                .font(.system(size: 13, weight: .bold, design: .monospaced))
                .foregroundStyle(OpTheme.ink)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(OpTheme.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func formatUptime(_ seconds: Int) -> String {
        let days = seconds / 86400
        let hrs = (seconds % 86400) / 3600
        if days > 0 { return "\(days)d \(hrs)h" }
        return "\(hrs)h"
    }

    // MARK: - Usage Limits (Gemini & Codex)
    private var usageLimitsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("USAGE LIMITS")
                    .font(.system(size: 11, weight: .black, design: .monospaced))
                    .foregroundStyle(OpTheme.muted)
                Spacer()
                Button {
                    Task { await store.refreshUsage(force: true) }
                    Haptics.tap()
                } label: {
                    Text("Refresh")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(OpTheme.mint)
                }
            }

            if let providers = store.usage?.providers, !providers.isEmpty {
                VStack(spacing: 10) {
                    ForEach(providers) { prov in
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 7) {
                                Image(systemName: prov.provider == "gemini" ? "sparkles" : "chevron.left.forwardslash.chevron.right")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundStyle(prov.provider == "gemini" ? OpTheme.sky : OpTheme.mint)
                                Text(prov.label)
                                    .font(.system(size: 14.5, weight: .bold))
                                    .foregroundStyle(OpTheme.ink)
                                if !prov.plan.isEmpty {
                                    Text(prov.plan)
                                        .font(.system(size: 9.5, weight: .black, design: .monospaced))
                                        .foregroundStyle(prov.provider == "gemini" ? OpTheme.sky : OpTheme.mint)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background((prov.provider == "gemini" ? OpTheme.sky : OpTheme.mint).opacity(0.15), in: Capsule())
                                }
                                Spacer()
                                if !prov.available {
                                    Text("UNAVAILABLE")
                                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                        .foregroundStyle(OpTheme.crimson)
                                }
                            }

                            if prov.available {
                                ForEach(prov.buckets) { bucket in
                                    quotaBarRow(bucket)
                                }
                                if let extras = prov.extra_groups, !extras.isEmpty {
                                    Divider().overlay(OpTheme.hairline)
                                    ForEach(extras) { grp in
                                        let summary = grp.buckets.map { "\(Int($0.remaining_percent.rounded()))% \($0.name.lowercased())" }.joined(separator: " · ")
                                        HStack {
                                            Text(grp.name)
                                                .font(.system(size: 11, weight: .medium))
                                                .foregroundStyle(OpTheme.muted)
                                                .lineLimit(1)
                                            Spacer()
                                            Text(summary)
                                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                                .foregroundStyle(OpTheme.amber)
                                        }
                                    }
                                }

                                let isLowQuota = (prov.low_quota == true)
                                    || ((prov.min_remaining_percent ?? 100) <= 15)
                                    || prov.buckets.contains(where: { $0.remaining_percent <= 15 })
                                if isLowQuota {
                                    let fallback = prov.recommended_fallback
                                        ?? store.usage?.recommended_fallback
                                        ?? (prov.provider == "codex" ? "claude" : "codex")
                                    let candidateRun = matchingRunForProvider(prov.provider)

                                    Divider().overlay(OpTheme.hairline)

                                    if let run = candidateRun {
                                        Button {
                                            Task { await triggerQuotaHandoff(provider: prov.provider, run: run, fallback: fallback) }
                                        } label: {
                                            HStack(spacing: 8) {
                                                if handoffBusyProvider == prov.provider {
                                                    ProgressView().controlSize(.small).tint(OpTheme.canvas)
                                                } else {
                                                    Image(systemName: "arrow.triangle.swap")
                                                        .font(.system(size: 12, weight: .bold))
                                                }
                                                Text("Handoff Active Run → \(fallback.uppercased())")
                                                    .font(.system(size: 12, weight: .black, design: .monospaced))
                                                Spacer()
                                                Text(run.repo_name)
                                                    .font(.system(size: 10.5, design: .monospaced))
                                                    .opacity(0.85)
                                            }
                                            .foregroundStyle(OpTheme.canvas)
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 9)
                                            .background(OpTheme.amber, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                        }
                                        .disabled(handoffBusyProvider != nil)
                                    } else {
                                        Button {
                                            store.selectedAgent = fallback
                                            store.savePreferences()
                                            store.showToast("Default agent switched to \(fallback.uppercased())")
                                            Haptics.success()
                                        } label: {
                                            HStack(spacing: 8) {
                                                Image(systemName: "arrow.triangle.swap")
                                                    .font(.system(size: 12, weight: .bold))
                                                Text("Switch Default → \(fallback.uppercased())")
                                                    .font(.system(size: 12, weight: .black, design: .monospaced))
                                                Spacer()
                                            }
                                            .foregroundStyle(OpTheme.amber)
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 8)
                                            .background(OpTheme.amber.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                        }
                                    }
                                }
                            } else if let err = prov.error, !err.isEmpty {
                                Text(err)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(OpTheme.muted)
                            }
                        }
                        .padding(13)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .opCard(radius: 16)
                    }
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small).tint(OpTheme.mint)
                    Text("Checking Gemini & Codex quotas…")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(OpTheme.muted)
                }
                .padding(13)
                .frame(maxWidth: .infinity, alignment: .leading)
                .opCard(radius: 16)
            }
        }
    }

    private func quotaBarRow(_ bucket: QuotaBucket) -> some View {
        let pct = bucket.remaining_percent
        let barColor: Color = pct < 15 ? OpTheme.crimson : (pct < 40 ? OpTheme.amber : OpTheme.mint)
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(bucket.name)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(OpTheme.ink)
                if let reset = formatResetCountdown(bucket.reset_time) {
                    Text("· resets \(reset)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(OpTheme.muted)
                }
                Spacer()
                Text("\(Int(pct.rounded()))% left")
                    .font(.system(size: 12, weight: .black, design: .monospaced))
                    .foregroundStyle(barColor)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(OpTheme.elevated)
                    Capsule()
                        .fill(barColor)
                        .frame(width: max(6, geo.size.width * min(1.0, max(0.0, pct / 100.0))))
                }
            }
            .frame(height: 6)
        }
    }

    private func formatResetCountdown(_ iso: String?) -> String? {
        guard let iso, !iso.isEmpty else { return nil }
        let f = ISO8601DateFormatter()
        guard let target = f.date(from: iso) else { return nil }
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

    // MARK: - Services Grid
    private var servicesGrid: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("STACK")
                .font(.system(size: 11, weight: .black, design: .monospaced))
                .foregroundStyle(OpTheme.muted)

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                ForEach(store.pulse?.services ?? []) { svc in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(svc.online ? OpTheme.mint : OpTheme.crimson)
                                .frame(width: 7, height: 7)
                            Text(svc.name)
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(OpTheme.ink)
                                .lineLimit(1)
                        }
                        Text(svc.detail)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(OpTheme.muted)
                            .lineLimit(1)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .opCard(radius: 15)
                }
            }
        }
    }

    // MARK: - Active Repos
    private var reposSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("PROJECTS (\(store.allProjects.count))")
                    .font(.system(size: 11, weight: .black, design: .monospaced))
                    .foregroundStyle(OpTheme.muted)
                Spacer()
                Button {
                    store.showProjectExplorer = true
                    Haptics.tap()
                } label: {
                    Label("Browse Tree / New", systemImage: "folder.badge.plus")
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundStyle(OpTheme.mint)
                }
            }

            ForEach(store.pulse?.repos.prefix(8) ?? []) { repo in
                Button {
                    store.selectWorkspace(path: repo.path, label: repo.name)
                    store.mode = .agent
                    store.selectedTab = .command
                } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(repo.name)
                                .font(.system(size: 14, weight: .bold, design: .monospaced))
                                .foregroundStyle(OpTheme.ink)
                            Spacer()
                            if repo.dirty > 0 {
                                Text("\(repo.dirty) dirty")
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .foregroundStyle(OpTheme.amber)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(OpTheme.amber.opacity(0.15), in: Capsule())
                            }
                            Text(repo.branch)
                                .font(.system(size: 10, weight: .medium, design: .monospaced))
                                .foregroundStyle(OpTheme.muted)
                        }
                        if !repo.last_commit.isEmpty {
                            Text(repo.last_commit)
                                .font(.system(size: 12))
                                .foregroundStyle(OpTheme.muted)
                                .lineLimit(1)
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .opCard(radius: 15)
                }
            }
        }
    }

    // MARK: - Powerhouse Setup & Preferences
    private var setupSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("POWERHOUSE SETUP")
                .font(.system(size: 11, weight: .black, design: .monospaced))
                .foregroundStyle(OpTheme.muted)

            VStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Action Button", systemImage: "button.vertical.left.press.fill")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(OpTheme.mint)
                    Text("Settings → Action Button → Shortcut → select **Ask Operator (Voice)**. One press anywhere launches instant voice command.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(OpTheme.muted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Divider().overlay(OpTheme.hairline)

                VStack(alignment: .leading, spacing: 8) {
                    Label("Defaults", systemImage: "cpu")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(OpTheme.ink)
                    HStack {
                        Text("Brain model")
                            .font(.system(size: 13))
                            .foregroundStyle(OpTheme.muted)
                        Spacer()
                        Menu {
                            Button {
                                store.selectedModel = "auto"
                                store.savePreferences()
                                Haptics.tap()
                            } label: {
                                Label("Auto (TensorFold + Vision)", systemImage: store.selectedModel == "auto" ? "checkmark" : "sparkles")
                            }
                            ForEach(store.models.filter { $0.id != "auto" }) { m in
                                Button {
                                    store.selectedModel = m.id
                                    store.savePreferences()
                                    Haptics.tap()
                                } label: {
                                    HStack {
                                        Text(m.vision ? "\(m.label) · Vision" : m.label)
                                        if store.selectedModel == m.id { Image(systemName: "checkmark") }
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Text(store.activeModelShortLabel)
                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                    .lineLimit(1)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 10, weight: .bold))
                            }
                            .foregroundStyle(OpTheme.mint)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(OpTheme.elevated, in: Capsule())
                        }
                    }
                    HStack {
                        Text("Default agent")
                            .font(.system(size: 13))
                            .foregroundStyle(OpTheme.muted)
                        Spacer()
                        Menu {
                            ForEach(store.availableAgents, id: \.self) { a in
                                Button {
                                    store.selectedAgent = a
                                    store.savePreferences()
                                    Haptics.tap()
                                } label: {
                                    HStack {
                                        Text(a.uppercased())
                                        if store.selectedAgent == a { Image(systemName: "checkmark") }
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Text(store.selectedAgent.uppercased())
                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 10, weight: .bold))
                            }
                            .foregroundStyle(OpTheme.amber)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(OpTheme.elevated, in: Capsule())
                        }
                    }
                    HStack {
                        Text("Default effort")
                            .font(.system(size: 13))
                            .foregroundStyle(OpTheme.muted)
                        Spacer()
                        Menu {
                            ForEach(EffortLevel.allCases) { item in
                                Button {
                                    store.selectedEffort = item.rawValue
                                    store.savePreferences()
                                    Haptics.tap()
                                } label: {
                                    HStack {
                                        Text(item.label)
                                        if store.selectedEffort == item.rawValue { Image(systemName: "checkmark") }
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Text((EffortLevel(rawValue: store.selectedEffort) ?? .medium).shortLabel)
                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 10, weight: .bold))
                            }
                            .foregroundStyle(OpTheme.sky)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(OpTheme.elevated, in: Capsule())
                        }
                    }
                }

                Divider().overlay(OpTheme.hairline)

                HStack {
                    Button {
                        store.showPairing = true
                    } label: {
                        Label("Connection & Token", systemImage: "key.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(OpTheme.ink)
                    }
                    Spacer()
                    Label("Photos Read-Only", systemImage: "shield.checkmark.fill")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(OpTheme.mint)
                }
            }
            .padding(14)
            .opCard(radius: 18)
        }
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
            Form {
                Section {
                    TextField("Note title", text: $title)
                        .font(.system(size: 15, weight: .semibold))
                    TextField("Write thought, todo, or link…", text: $bodyText, axis: .vertical)
                        .lineLimit(4...10)
                        .font(.system(size: 14.5))
                } header: {
                    Text("Save to Notes Vault Inbox")
                }
            }
            .scrollContentBackground(.hidden)
            .background(OpTheme.canvas)
            .navigationTitle("Quick Note")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task {
                            saving = true
                            await store.saveToObsidian(
                                title: title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Mobile Note" : title,
                                body: bodyText
                            )
                            saving = false
                            dismiss()
                        }
                    } label: {
                        if saving {
                            ProgressView().tint(OpTheme.mint)
                        } else {
                            Text("Save").font(.system(size: 15, weight: .bold)).foregroundStyle(OpTheme.mint)
                        }
                    }
                    .disabled(bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || saving)
                }
            }
        }
    }
}
