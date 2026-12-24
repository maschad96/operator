import SwiftUI

struct ProjectExplorerSheet: View {
    @EnvironmentObject private var store: OperatorStore
    @Environment(\.dismiss) private var dismiss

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
            VStack(spacing: 10) {
                // Search + Scope Toggle
                HStack(spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(OpTheme.muted)
                        TextField("Search projects, branches, stack…", text: $query)
                            .font(.system(size: 14))
                            .foregroundStyle(OpTheme.ink)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                        if !query.isEmpty {
                            Button {
                                query = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(OpTheme.muted)
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .opCard(radius: 13)

                    Button {
                        store.includeAllFolders.toggle()
                        Task { await store.refreshProjects(forceRefresh: true) }
                        Haptics.tap()
                    } label: {
                        Text(store.includeAllFolders ? "All Dirs" : "Projects")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundStyle(store.includeAllFolders ? OpTheme.canvas : OpTheme.ink)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 9)
                            .background(store.includeAllFolders ? OpTheme.amber : OpTheme.surface, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 13, style: .continuous)
                                    .strokeBorder(store.includeAllFolders ? OpTheme.amber : OpTheme.hairline, lineWidth: 1)
                            )
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)

                // Tree Directory List
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        // Quick Scratch Option
                        Button {
                            store.selectWorkspace(path: "scratch", label: "scratch")
                            store.mode = .agent
                            dismiss()
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "sparkles.rectangle.stack")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(OpTheme.sky)
                                    .frame(width: 22)
                                Text("scratch")
                                    .font(.system(size: 14, weight: .bold, design: .monospaced))
                                    .foregroundStyle(OpTheme.ink)
                                Text("temp workspace")
                                    .font(.system(size: 11))
                                    .foregroundStyle(OpTheme.muted)
                                Spacer()
                                if store.selectedWorkspace == "scratch" {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(OpTheme.mint)
                                }
                            }
                            .padding(.horizontal, 13)
                            .padding(.vertical, 10)
                            .opCard(radius: 14)
                        }

                        if store.isLoadingProjects && visibleGroups.isEmpty {
                            HStack {
                                Spacer()
                                ProgressView().tint(OpTheme.mint)
                                Text("Scanning Mac projects…")
                                    .font(.system(size: 13, design: .monospaced))
                                    .foregroundStyle(OpTheme.muted)
                                Spacer()
                            }
                            .padding(.vertical, 30)
                        }

                        ForEach(visibleGroups) { group in
                            let isExpanded = !trimmedQuery.isEmpty || expandedGroups.contains(group.id)
                            VStack(alignment: .leading, spacing: 0) {
                                // Collapsible Tree Group Header
                                Button {
                                    withAnimation(.easeInOut(duration: 0.16)) {
                                        if expandedGroups.contains(group.id) {
                                            expandedGroups.remove(group.id)
                                        } else {
                                            expandedGroups.insert(group.id)
                                        }
                                    }
                                    Haptics.tap()
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                            .font(.system(size: 11, weight: .bold))
                                            .foregroundStyle(OpTheme.muted)
                                            .frame(width: 14)
                                        Image(systemName: group.id == "pinned" ? "pin.fill" : (isExpanded ? "folder.fill" : "folder"))
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundStyle(group.id == "pinned" ? OpTheme.mint : (group.deprecated ? OpTheme.muted : OpTheme.amber))
                                        Text(group.label)
                                            .font(.system(size: 14, weight: .bold, design: .monospaced))
                                            .foregroundStyle(group.deprecated ? OpTheme.muted : OpTheme.ink)
                                        if group.deprecated {
                                            Text("LEGACY")
                                                .font(.system(size: 8.5, weight: .black, design: .monospaced))
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 2)
                                                .background(OpTheme.elevated, in: Capsule())
                                                .foregroundStyle(OpTheme.muted)
                                        }
                                        Spacer()
                                        Text("\(group.count)")
                                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                                            .foregroundStyle(OpTheme.muted)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2)
                                            .background(OpTheme.elevated, in: Capsule())
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 11)
                                }

                                // Nested Tree Children
                                if isExpanded {
                                    VStack(alignment: .leading, spacing: 0) {
                                        ForEach(group.projects) { project in
                                            let isSelected = store.selectedWorkspace == project.path || store.selectedWorkspace == project.name
                                            Button {
                                                store.selectWorkspace(path: project.path, label: project.name)
                                                store.mode = .agent
                                                dismiss()
                                            } label: {
                                                HStack(spacing: 10) {
                                                    // Tree connector line
                                                    Rectangle()
                                                        .fill(OpTheme.hairline)
                                                        .frame(width: 1)
                                                        .padding(.leading, 18)
                                                        .padding(.trailing, 2)

                                                    Image(systemName: project.is_git ? "point.3.connected.trianglepath.dotted" : "doc.text.fill")
                                                        .font(.system(size: 12, weight: .semibold))
                                                        .foregroundStyle(project.is_git ? OpTheme.mint : OpTheme.muted)
                                                        .frame(width: 16)

                                                    VStack(alignment: .leading, spacing: 2) {
                                                        HStack(spacing: 6) {
                                                            Text(project.name)
                                                                .font(.system(size: 13.5, weight: .semibold, design: .monospaced))
                                                                .foregroundStyle(project.deprecated == true ? OpTheme.muted : OpTheme.ink)
                                                                .lineLimit(1)
                                                            if project.dirty > 0 {
                                                                Text("\(project.dirty)")
                                                                    .font(.system(size: 9.5, weight: .black, design: .monospaced))
                                                                    .foregroundStyle(OpTheme.amber)
                                                                    .padding(.horizontal, 5)
                                                                    .padding(.vertical, 1)
                                                                    .background(OpTheme.amber.opacity(0.15), in: Capsule())
                                                            }
                                                        }
                                                        HStack(spacing: 5) {
                                                            if project.is_git {
                                                                Text(project.branch)
                                                                    .font(.system(size: 10.5, design: .monospaced))
                                                                    .foregroundStyle(OpTheme.muted)
                                                                    .lineLimit(1)
                                                            }
                                                            if let markers = project.markers, !markers.isEmpty {
                                                                Text(markers.prefix(2).joined(separator: " · "))
                                                                    .font(.system(size: 10, weight: .medium))
                                                                    .foregroundStyle(OpTheme.sky.opacity(0.85))
                                                                    .lineLimit(1)
                                                            }
                                                        }
                                                    }
                                                    Spacer()
                                                    if isSelected {
                                                        Image(systemName: "checkmark.circle.fill")
                                                            .font(.system(size: 15))
                                                            .foregroundStyle(OpTheme.mint)
                                                    }
                                                }
                                                .padding(.trailing, 12)
                                                .padding(.vertical, 8)
                                                .background(isSelected ? OpTheme.mint.opacity(0.08) : Color.clear)
                                            }
                                            Divider().overlay(OpTheme.hairline).padding(.leading, 48)
                                        }
                                    }
                                    .padding(.bottom, 4)
                                }
                            }
                            .opCard(radius: 15)
                        }

                        if !trimmedQuery.isEmpty && visibleGroups.isEmpty {
                            VStack(spacing: 10) {
                                Text("No projects match \"\(query)\"")
                                    .font(.system(size: 14))
                                    .foregroundStyle(OpTheme.muted)
                                Button {
                                    showNewProject = true
                                } label: {
                                    Label("Create \"\(query)\"", systemImage: "plus.circle.fill")
                                        .font(.system(size: 13, weight: .bold))
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(OpTheme.mint)
                                .foregroundStyle(OpTheme.canvas)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 28)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 20)
                }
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
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showNewProject = true
                    } label: {
                        Label("New", systemImage: "plus")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(OpTheme.mint)
                    }
                }
            }
            .sheet(isPresented: $showNewProject) {
                NewProjectSheet(initialName: query) { created in
                    store.selectWorkspace(path: created.project.path, label: created.project.name)
                    store.mode = .agent
                    dismiss()
                }
                .environmentObject(store)
            }
            .task {
                if store.projectGroups.isEmpty {
                    await store.refreshProjects()
                }
            }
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
                        .font(.system(size: 16, weight: .semibold, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)

                    HStack {
                        Text("Path")
                            .foregroundStyle(OpTheme.muted)
                        Spacer()
                        Text("~/\(parentRoot)/\(previewSlug)")
                            .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(OpTheme.mint)
                    }

                    Picker("Location", selection: $parentRoot) {
                        ForEach(store.parentRoots, id: \.self) { root in
                            Text("~/\(root)").tag(root)
                        }
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("Project Folder")
                }

                Section {
                    Toggle("Create GitHub Repo", isOn: $createGitHub)
                        .tint(OpTheme.mint)

                    if createGitHub {
                        if !store.githubOwners.isEmpty {
                            Picker("Account / Org", selection: $owner) {
                                ForEach(store.githubOwners, id: \.self) { acct in
                                    Text(acct).tag(acct)
                                }
                            }
                            .pickerStyle(.segmented)
                        } else {
                            TextField("github-username-or-org", text: $owner)
                                .font(.system(size: 14, design: .monospaced))
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                        }

                        Picker("Visibility", selection: $visibility) {
                            Label("Private", systemImage: "lock.fill").tag("private")
                            Label("Public", systemImage: "globe").tag("public")
                        }
                        .pickerStyle(.segmented)

                        HStack {
                            Text("Remote")
                                .foregroundStyle(OpTheme.muted)
                            Spacer()
                            Text("github.com/\(owner.isEmpty ? "<owner>" : owner)/\(previewSlug)")
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(visibility == "private" ? OpTheme.mint : OpTheme.amber)
                                .lineLimit(1)
                        }
                    }
                } header: {
                    Text("Git & GitHub")
                } footer: {
                    Text("Runs `git init -b main`, creates README + `.gitignore`, makes the initial commit, and pushes to GitHub if enabled.")
                }

                Section {
                    TextField("Optional first instruction for \(store.selectedAgent.uppercased())…", text: $firstPrompt, axis: .vertical)
                        .lineLimit(2...5)
                        .font(.system(size: 14))
                } header: {
                    Text("Kickoff Task (Optional)")
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.system(size: 13))
                            .foregroundStyle(OpTheme.crimson)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(OpTheme.canvas)
            .navigationTitle("New Project")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await create() }
                    } label: {
                        if isCreating {
                            ProgressView().tint(OpTheme.mint)
                        } else {
                            Text("Create")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(OpTheme.mint)
                        }
                    }
                    .disabled(projectName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isCreating)
                }
            }
            .onAppear {
                if owner.isEmpty, let first = store.githubOwners.first {
                    owner = first
                }
            }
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
