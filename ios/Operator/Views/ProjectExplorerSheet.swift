import SwiftUI

struct ProjectExplorerSheet: View {
    @EnvironmentObject private var store: OperatorStore
    @Environment(\.dismiss) private var dismiss

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    @State private var query = ""
    @State private var expandedGroups: Set<String> = ["pinned", "dev"]
    @State private var showNewProject = false

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private var visibleGroups: [ProjectGroup] {
        guard !trimmedQuery.isEmpty else { return store.projectGroups }
        return store.projectGroups.compactMap { group in
            let matches = group.projects.filter { p in
                p.name.lowercased().contains(trimmedQuery)
                    || (p.relative_path?.lowercased().contains(trimmedQuery) ?? false)
                    || p.branch.lowercased().contains(trimmedQuery)
                    || p.last_commit.lowercased().contains(trimmedQuery)
                    || (p.markers?.contains(where: { $0.lowercased().contains(trimmedQuery) }) ?? false)
            }
            guard !matches.isEmpty else { return nil }
            return ProjectGroup(
                id: group.id,
                label: group.label,
                path: group.path,
                collapsed_by_default: false,
                deprecated: group.deprecated,
                count: matches.count,
                projects: matches
            )
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                searchRail
                ScrollView {
                    let groups = visibleGroups
                    LazyVStack(spacing: OpSpace.md) {
                        scratchRow

                        if store.isLoadingProjects && groups.isEmpty {
                            HStack(spacing: OpSpace.sm) {
                                ProgressView().tint(OpTheme.mint)
                                Text("Scanning Mac projects…")
                                    .font(OpFont.caption)
                                    .foregroundStyle(OpTheme.muted)
                            }
                            .padding(.vertical, OpSpace.section)
                        } else if !trimmedQuery.isEmpty && groups.isEmpty {
                            VStack(spacing: OpSpace.lg) {
                                Text("No projects match \"\(query)\"")
                                    .font(OpFont.body)
                                    .foregroundStyle(OpTheme.muted)
                                    .multilineTextAlignment(.center)
                                OpPrimaryButton("Create \"\(query)\"", systemImage: "plus.circle.fill") {
                                    showNewProject = true
                                }
                            }
                            .padding(.vertical, OpSpace.xxl)
                        }

                        ForEach(groups) { group in
                            groupPanel(group)
                        }
                    }
                    .padding(OpSpace.lg)
                }
                .scrollDismissesKeyboard(.interactively)
                .refreshable {
                    await store.refreshProjects(forceRefresh: true)
                }
            }
            .background(OpTheme.canvas)
            .navigationTitle("Projects (\(store.allProjects.count))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") { dismiss() }
                        .buttonStyle(OpGhostButtonStyle())
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showNewProject = true
                    } label: {
                        Label("New", systemImage: "plus")
                    }
                    .buttonStyle(OpGhostButtonStyle(tint: OpTheme.mint))
                    .accessibilityLabel("New project")
                }
            }
            .sheet(isPresented: $showNewProject) {
                NewProjectSheet(initialName: query) { created in
                    select(path: created.project.path, label: created.project.name)
                }
                .environmentObject(store)
                .presentationBackground(OpTheme.canvas)
                .presentationCornerRadius(OpRadius.sheet)
            }
            .task {
                if store.projectGroups.isEmpty {
                    await store.refreshProjects()
                }
            }
        }
    }

    private var searchRail: some View {
        // Keep the same field (and focus) as the query and clear button change.
        let layout = typeSize >= .xxLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: OpSpace.sm))
            : AnyLayout(HStackLayout(spacing: OpSpace.sm))
        return VStack(spacing: 0) {
            layout {
                HStack(spacing: OpSpace.sm) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(OpTheme.muted)
                        .accessibilityHidden(true)
                    TextField("Search projects", text: $query)
                        .font(OpFont.body)
                        .foregroundStyle(OpTheme.ink)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .frame(minHeight: OpSpace.hit)
                        .accessibilityHint("Search by project, path, branch, commit or stack")
                    if !query.isEmpty {
                        Button { query = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                        .buttonStyle(OpGhostButtonStyle())
                        .accessibilityLabel("Clear search")
                    }
                }
                .padding(.leading, OpSpace.md)
                .padding(.trailing, query.isEmpty ? OpSpace.md : 0)
                .opCard(radius: OpRadius.control, fill: OpTheme.recessed)

                Button {
                    store.includeAllFolders.toggle()
                    Haptics.selection()
                    Task { await store.refreshProjects(forceRefresh: true) }
                } label: {
                    HStack(spacing: OpSpace.xs) {
                        Image(systemName: store.includeAllFolders ? "folder.fill" : "folder")
                            .accessibilityHidden(true)
                        Text(store.includeAllFolders ? "All Dirs" : "Projects")
                    }
                    .font(OpFont.label)
                    .foregroundStyle(store.includeAllFolders ? OpTheme.canvas : OpTheme.inkSecondary)
                    .padding(.horizontal, OpSpace.md)
                    .frame(minWidth: OpSpace.hit, minHeight: OpSpace.hit)
                    .background(store.includeAllFolders ? OpTheme.amber : OpTheme.subtleFill,
                                in: RoundedRectangle(cornerRadius: OpRadius.control, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(OpPressStyle())
                .layoutPriority(1)
                .accessibilityLabel("Include all directories")
                .accessibilityValue(store.includeAllFolders ? "On" : "Off")
                .accessibilityAddTraits(store.includeAllFolders ? .isSelected : [])
            }
            .padding(.horizontal, OpSpace.lg)
            .padding(.vertical, OpSpace.sm)
            OpDivider()
        }
        .background(OpTheme.rail)
    }

    private func select(path: String, label: String) {
        store.selectWorkspace(path: path, label: label)
        store.mode = .agent
        dismiss()
    }

    private var scratchRow: some View {
        let selected = store.selectedWorkspace == "scratch"
        return OpPanel(specular: false) {
            Button {
                select(path: "scratch", label: "scratch")
            } label: {
                HStack(spacing: OpSpace.md) {
                    OpIconBadge("sparkles.rectangle.stack", signal: .active)
                    VStack(alignment: .leading, spacing: OpSpace.xxs) {
                        Text("scratch").opTelemetry().foregroundStyle(OpTheme.ink)
                        Text("Temp workspace").font(OpFont.caption).foregroundStyle(OpTheme.muted)
                    }
                    Spacer(minLength: 0)
                    if selected { selectionCheck }
                }
                .opInsetRow()
            }
            .buttonStyle(OpPressStyle())
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }

    private var selectionCheck: some View {
        Image(systemName: "checkmark.circle.fill")
            .foregroundStyle(OpTheme.mint)
            .accessibilityHidden(true)
    }

    private func groupPanel(_ group: ProjectGroup) -> some View {
        let expanded = !trimmedQuery.isEmpty || expandedGroups.contains(group.id)
        let pinned = group.id == "pinned"
        return OpPanel(specular: false) {
            Button {
                withAnimation(reduceMotion ? nil : OpMotion.transition) {
                    if expandedGroups.contains(group.id) {
                        expandedGroups.remove(group.id)
                    } else {
                        expandedGroups.insert(group.id)
                    }
                }
                Haptics.tap()
            } label: {
                HStack(spacing: OpSpace.md) {
                    OpIconBadge(pinned ? "pin.fill" : (expanded ? "folder.fill" : "folder"),
                                signal: group.deprecated ? nil : (pinned ? .ready : .pending))
                    OpSectionHeader(group.label) {
                        HStack(spacing: OpSpace.sm) {
                            if group.deprecated {
                                Text("Legacy")
                                    .padding(.horizontal, OpSpace.sm)
                                    .padding(.vertical, OpSpace.xxs)
                                    .background(OpTheme.subtleFill, in: Capsule())
                            }
                            Text("\(group.count)").opTabular()
                        }
                        .font(OpFont.caption)
                        .foregroundStyle(OpTheme.muted)
                    }
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(OpFont.caption)
                        .foregroundStyle(OpTheme.muted)
                        .accessibilityHidden(true)
                }
                .opInsetRow()
            }
            .buttonStyle(OpPressStyle())
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")

            if expanded {
                ForEach(group.projects) { project in
                    OpDivider(inset: 60)
                    projectRow(project)
                }
            }
        }
    }

    private func projectRow(_ project: RepoInfo) -> some View {
        let selected = store.selectedWorkspace == project.path || store.selectedWorkspace == project.name
        return Button {
            select(path: project.path, label: project.name)
        } label: {
            HStack(spacing: OpSpace.md) {
                OpIconBadge(project.is_git ? "point.3.connected.trianglepath.dotted" : "doc.text")
                VStack(alignment: .leading, spacing: OpSpace.xs) {
                    projectLine {
                        Text(project.name)
                            .opTelemetry()
                            .foregroundStyle(project.deprecated == true ? OpTheme.muted : OpTheme.ink)
                        if project.dirty > 0 {
                            Text("\(project.dirty) dirty")
                                .font(OpFont.caption.weight(.semibold))
                                .opTabular()
                                .foregroundStyle(OpSignal.pending.tint)
                        }
                    }
                    projectLine {
                        if project.is_git && !project.branch.isEmpty {
                            Text(project.branch).opTelemetry().foregroundStyle(OpTheme.muted)
                        }
                        if let markers = project.markers, !markers.isEmpty {
                            Text(markers.prefix(2).joined(separator: " · "))
                                .font(OpFont.caption)
                                .foregroundStyle(OpTheme.sky)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if selected { selectionCheck }
            }
            .multilineTextAlignment(.leading)
            .opInsetRow()
            .background(selected ? OpSignal.ready.soft : Color.clear)
        }
        .buttonStyle(OpPressStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func projectLine<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: OpSpace.sm, content: content)
            VStack(alignment: .leading, spacing: OpSpace.xxs, content: content)
        }
    }
}

struct NewProjectSheet: View {
    @EnvironmentObject private var store: OperatorStore
    @Environment(\.dismiss) private var dismiss

    @State private var projectName: String
    @State private var parentRoot: String = "dev"
    @State private var createGitHub: Bool = true
    @State private var owner: String = ""
    @State private var visibility: String = "private"
    @State private var firstPrompt: String = ""
    @State private var isCreating = false
    @State private var errorMessage: String?

    let onCreated: (CreateProjectResponse) -> Void

    init(initialName: String = "", onCreated: @escaping (CreateProjectResponse) -> Void) {
        _projectName = State(initialValue: initialName)
        self.onCreated = onCreated
    }

    private var previewSlug: String {
        let hyphenated = projectName.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "-")
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        let cleaned = String(hyphenated.unicodeScalars.filter { allowed.contains($0) })
            .trimmingCharacters(in: CharacterSet(charactersIn: ".-_"))
        return cleaned.isEmpty ? "my-project" : String(cleaned.prefix(64))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("my-new-saas", text: $projectName)
                        .font(OpFont.body)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .frame(minHeight: OpSpace.hit)
                        .accessibilityLabel("Project name")

                    segments("Location", choices: store.parentRoots, selection: $parentRoot) {
                        "~/\($0)"
                    }
                    OpKeyValueRow("Path", value: "~/\(parentRoot)/\(previewSlug)", signal: .ready)
                        .listRowInsets(EdgeInsets())
                } header: {
                    Text("Project Folder")
                }
                .listRowBackground(OpTheme.surface)
                .listRowSeparatorTint(OpTheme.hairline)

                Section {
                    Toggle("Create GitHub Repo", isOn: $createGitHub)
                        .tint(OpTheme.mint)
                        .frame(minHeight: OpSpace.hit)

                    if createGitHub {
                        if !store.githubOwners.isEmpty {
                            segments("Account / Org", choices: store.githubOwners, selection: $owner) { $0 }
                        } else {
                            TextField("github-username-or-org", text: $owner)
                                .font(OpFont.body)
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                                .frame(minHeight: OpSpace.hit)
                                .accessibilityLabel("GitHub account or organization")
                        }
                        segments("Visibility", choices: ["private", "public"], selection: $visibility) {
                            $0.capitalized
                        }
                        OpKeyValueRow("Remote", value: "github.com/\(owner.isEmpty ? "<owner>" : owner)/\(previewSlug)",
                                      signal: visibility == "private" ? .ready : .pending)
                            .listRowInsets(EdgeInsets())
                    }
                } header: {
                    Text("Git & GitHub")
                } footer: {
                    Text("Runs `git init -b main`, creates a README and `.gitignore`, then makes the initial commit. Pushes to GitHub if enabled.")
                        .font(OpFont.caption)
                        .foregroundStyle(OpTheme.muted)
                }
                .listRowBackground(OpTheme.surface)
                .listRowSeparatorTint(OpTheme.hairline)

                Section {
                    TextField("Optional first instruction for \(store.selectedAgent.uppercased())…", text: $firstPrompt, axis: .vertical)
                        .lineLimit(2...5)
                        .font(OpFont.body)
                        .frame(minHeight: OpSpace.hit)
                } header: {
                    Text("Kickoff Task (Optional)")
                }
                .listRowBackground(OpTheme.surface)
                .listRowSeparatorTint(OpTheme.hairline)

                Section {
                    if let errorMessage {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(OpFont.label)
                            .foregroundStyle(OpSignal.blocked.tint)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    OpPrimaryButton("Create Project", systemImage: "plus.circle.fill", isLoading: isCreating) {
                        Task { await create() }
                    }
                    .disabled(projectName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isCreating)
                    .listRowInsets(EdgeInsets())
                }
                .listRowBackground(OpTheme.surface)
                .listRowSeparatorTint(OpTheme.hairline)
            }
            .foregroundStyle(OpTheme.ink)
            .scrollContentBackground(.hidden)
            .background(OpTheme.canvas)
            .navigationTitle("New Project")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                        .buttonStyle(OpGhostButtonStyle())
                }
            }
            .onAppear {
                if owner.isEmpty, let first = store.githubOwners.first {
                    owner = first
                }
            }
        }
    }

    // Give each segment its own full hit area and stack when the labels outgrow the row.
    private func segments(_ title: String, choices: [String], selection: Binding<String>,
                          label: @escaping (String) -> String) -> some View {
        let options = ForEach(choices, id: \.self) { choice in
            let selected = selection.wrappedValue == choice
            Button {
                guard !selected else { return }
                selection.wrappedValue = choice
                Haptics.selection()
            } label: {
                Text(label(choice))
                    .font(OpFont.label)
                    .foregroundStyle(selected ? OpTheme.ink : OpTheme.muted)
                    .padding(.horizontal, OpSpace.sm)
                    .frame(minWidth: OpSpace.hit, maxWidth: .infinity, minHeight: OpSpace.hit)
                    .background(selected ? OpTheme.surfaceHover : Color.clear,
                                in: RoundedRectangle(cornerRadius: OpRadius.badge, style: .continuous))
                    .contentShape(Rectangle())
            }
            .buttonStyle(OpPressStyle())
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
        return VStack(alignment: .leading, spacing: OpSpace.sm) {
            Text(title).font(OpFont.caption).foregroundStyle(OpTheme.muted)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: OpSpace.xxs) { options }
                VStack(spacing: OpSpace.xxs) { options }
            }
            .padding(OpSpace.xxs)
            .background(OpTheme.recessed, in: RoundedRectangle(cornerRadius: OpRadius.control, style: .continuous))
        }
    }

    private func create() async {
        errorMessage = nil
        isCreating = true
        defer { isCreating = false }
        do {
            let resp = try await store.client.createProject(
                name: projectName,
                parent: parentRoot,
                owner: owner,
                visibility: visibility,
                createGitHub: createGitHub
            )
            await store.refreshProjects(forceRefresh: true)
            await store.refreshPulse()
            if let ghErr = resp.github_error, !ghErr.isEmpty {
                store.showToast("Created locally (GitHub: \(ghErr))", isError: true)
            } else if resp.github_url != nil {
                store.showToast("Created \(owner)/\(resp.project.name) (\(visibility))")
            } else {
                store.showToast("Created ~/\(parentRoot)/\(resp.project.name)")
            }
            let prompt = firstPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
            onCreated(resp)
            dismiss()
            if !prompt.isEmpty {
                await store.dispatchAgent(prompt: prompt, workspaceOverride: resp.project.path, modeOverride: store.agentExecutionMode)
            }
        } catch {
            errorMessage = error.localizedDescription
            Haptics.error()
        }
    }
}
