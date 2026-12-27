import Foundation
import SwiftUI
import UIKit
@preconcurrency import UserNotifications
#if canImport(ActivityKit)
import ActivityKit
#endif

@MainActor
public final class OperatorAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    public func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        NotificationManager.shared.registerCategories()
        return true
    }

    public func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        let tokenHex = deviceToken.map { String(format: "%02x", $0) }.joined()
        guard !tokenHex.isEmpty else { return }
        Task {
            await NotificationManager.shared.registerAPNsToken(tokenHex)
        }
    }

    public func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError error: Error
    ) {
        // Remote APNs registration may be unavailable when push entitlement is omitted
        // under automatic provisioning; local notifications + SSE + ActivityKit stay active.
        NotificationManager.shared.apnsRegistrationUnavailable = true
    }

    public nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }

    public nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let actionID = response.actionIdentifier
        let userInfo = response.notification.request.content.userInfo
        let approvalID = userInfo["approval_id"] as? String
        let runID = userInfo["run_id"] as? String
        await NotificationManager.shared.handleNotificationResponse(
            actionIdentifier: actionID,
            approvalID: approvalID,
            runID: runID
        )
    }
}

@MainActor
public final class NotificationManager: ObservableObject {
    public static let shared = NotificationManager()

    public static let approvalCategoryIdentifier = "OPERATOR_APPROVAL"
    public static let allowActionIdentifier = "ALLOW_ACTION"
    public static let denyActionIdentifier = "DENY_ACTION"

    @Published public var permissionGranted = false
    @Published public var apnsRegistrationUnavailable = false
    @Published public var isStreamConnected = false
    @Published public var pendingApprovals: [ApprovalItem] = []
    @Published public var latestEvent: HubNotificationEvent?
    @Published public var lastTappedRunId: String?

    /// Set by views/store when viewing a specific run in the foreground to suppress duplicate local banners.
    public var activeRunIdForSuppression: String?

    /// Optional hooks for OperatorStore to refresh runs/builds on incoming Hub events.
    public var onRunLifecycleEvent: (@MainActor (HubNotificationEvent) -> Void)?
    public var onApprovalResolvedEvent: (@MainActor (String, String) -> Void)?
    public var onBuildUpdateEvent: (@MainActor (HubNotificationEvent) -> Void)?

    private var streamTask: Task<Void, Never>?
    private var pushToStartTask: Task<Void, Never>?
    private var activityTokenTasks: [String: Task<Void, Never>] = [:]
    private var runStartDates: [String: Date] = [:]
    private var runProgressById: [String: Double] = [:]
    private var runMetaById: [String: (agent: String, repoName: String, promptPreview: String)] = [:]
    private var categoriesRegistered = false

    public static var isSandboxBuild: Bool {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }

    public init() {}

    // MARK: - Categories & Permissions

    public func registerCategories() {
        guard !categoriesRegistered else { return }
        categoriesRegistered = true

        // Empty options allow Lock Screen background approval without forcing foreground unlock.
        let allowAction = UNNotificationAction(
            identifier: Self.allowActionIdentifier,
            title: "Allow",
            options: []
        )
        let denyAction = UNNotificationAction(
            identifier: Self.denyActionIdentifier,
            title: "Deny",
            options: [.destructive]
        )
        let approvalCategory = UNNotificationCategory(
            identifier: Self.approvalCategoryIdentifier,
            actions: [allowAction, denyAction],
            intentIdentifiers: [],
            options: [.customDismissAction]
        )
        UNUserNotificationCenter.current().setNotificationCategories([approvalCategory])
    }

    public func requestPermissionsAndRegister() async {
        registerCategories()
        let center = UNUserNotificationCenter.current()
        do {
            let granted = try await center.requestAuthorization(options: [.alert, .sound, .badge])
            permissionGranted = granted
            if granted {
                UIApplication.shared.registerForRemoteNotifications()
            }
        } catch {
            permissionGranted = false
        }
        observeLiveActivityPushToStartTokens()
    }

    public func registerAPNsToken(_ tokenHex: String, client: HubClient = .shared) async {
        guard OperatorConfig.isConfigured, !tokenHex.isEmpty else { return }
        _ = try? await client.registerPushToken(
            token: tokenHex,
            kind: "apns",
            runId: nil,
            sandbox: Self.isSandboxBuild
        )
    }

    // MARK: - Actionable Approvals

    public func refreshPendingApprovals(client: HubClient = .shared) async {
        guard OperatorConfig.isConfigured else { return }
        if let items = try? await client.listApprovals(status: "pending") {
            pendingApprovals = items
        }
    }

    public func decideApproval(
        approvalId: String,
        decision: String,
        client: HubClient = .shared
    ) async {
        guard OperatorConfig.isConfigured, !approvalId.isEmpty else { return }
        let normalized = decision.lowercased() == "allow" ? "allow" : "deny"
        do {
            _ = try await client.decideApproval(approvalId: approvalId, decision: normalized)
            pendingApprovals.removeAll { $0.id == approvalId }
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["approval-\(approvalId)"])
            onApprovalResolvedEvent?(approvalId, normalized)
        } catch {
            await refreshPendingApprovals(client: client)
        }
    }

    public func handleNotificationResponse(
        actionIdentifier: String,
        approvalID: String?,
        runID: String?
    ) async {
        if actionIdentifier == Self.allowActionIdentifier, let approvalID, !approvalID.isEmpty {
            await decideApproval(approvalId: approvalID, decision: "allow")
            return
        }
        if actionIdentifier == Self.denyActionIdentifier, let approvalID, !approvalID.isEmpty {
            await decideApproval(approvalId: approvalID, decision: "deny")
            return
        }
        if actionIdentifier == UNNotificationDefaultActionIdentifier, let runID, !runID.isEmpty {
            lastTappedRunId = runID
        }
    }

    // MARK: - Live Activities (ActivityKit)

    public func startOrUpdateLiveActivity(
        for run: AgentRun,
        phase: String,
        progress: Double,
        elapsedSeconds: Int,
        screenshotCount: Int,
        dirtyCount: Int,
        lastLine: String
    ) {
        runMetaById[run.id] = (
            agent: run.agent,
            repoName: run.repo_name,
            promptPreview: String(run.prompt.prefix(120))
        )
        runProgressById[run.id] = progress
        if runStartDates[run.id] == nil {
            runStartDates[run.id] = Date()
        }

        #if canImport(ActivityKit)
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }

        let clampedProgress = max(0.05, min(1.0, progress))
        let state = OperatorRunAttributes.ContentState(
            status: run.status,
            phase: phase,
            progress: clampedProgress,
            elapsedSeconds: max(0, elapsedSeconds),
            screenshotCount: max(0, screenshotCount),
            dirtyCount: max(0, dirtyCount),
            lastLine: String(lastLine.prefix(140))
        )
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(300))

        if let existing = Activity<OperatorRunAttributes>.activities.first(where: { $0.attributes.runId == run.id }) {
            let activityId = existing.id
            Task {
                await Self.performActivityUpdate(activityId: activityId, content: content)
            }
            observeActivityPushTokens(for: existing)
            return
        }

        let attrs = OperatorRunAttributes(
            runId: run.id,
            agent: run.agent,
            repoName: run.repo_name,
            promptPreview: String(run.prompt.prefix(120))
        )

        var created: Activity<OperatorRunAttributes>?
        do {
            created = try Activity.request(attributes: attrs, content: content, pushType: .token)
        } catch {
            // Fall back to local-only Live Activity when remote push tokens aren't entitled.
            created = try? Activity.request(attributes: attrs, content: content, pushType: nil)
        }
        if let created {
            observeActivityPushTokens(for: created)
        }
        #endif
    }

    public func endLiveActivity(
        runId: String,
        status: String,
        screenshotCount: Int,
        dirtyCount: Int,
        summary: String
    ) {
        let elapsed = elapsedSeconds(for: runId)
        runStartDates.removeValue(forKey: runId)
        runProgressById.removeValue(forKey: runId)
        runMetaById.removeValue(forKey: runId)
        activityTokenTasks[runId]?.cancel()
        activityTokenTasks.removeValue(forKey: runId)

        #if canImport(ActivityKit)
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        guard let existing = Activity<OperatorRunAttributes>.activities.first(where: { $0.attributes.runId == runId }) else {
            return
        }
        let phase: String
        switch status.lowercased() {
        case "completed": phase = "Completed"
        case "failed": phase = "Failed"
        case "stopped": phase = "Stopped"
        default: phase = status.capitalized
        }
        let finalState = OperatorRunAttributes.ContentState(
            status: status,
            phase: phase,
            progress: 1.0,
            elapsedSeconds: elapsed,
            screenshotCount: max(0, screenshotCount),
            dirtyCount: max(0, dirtyCount),
            lastLine: String(summary.prefix(140))
        )
        let content = ActivityContent(state: finalState, staleDate: nil)
        let activityId = existing.id
        Task {
            await Self.performActivityEnd(activityId: activityId, content: content)
        }
        #endif
    }

    #if canImport(ActivityKit)
    private nonisolated static func performActivityUpdate(
        activityId: String,
        content: ActivityContent<OperatorRunAttributes.ContentState>
    ) async {
        guard let activity = Activity<OperatorRunAttributes>.activities.first(where: { $0.id == activityId }) else {
            return
        }
        await activity.update(content)
    }

    private nonisolated static func performActivityEnd(
        activityId: String,
        content: ActivityContent<OperatorRunAttributes.ContentState>
    ) async {
        guard let activity = Activity<OperatorRunAttributes>.activities.first(where: { $0.id == activityId }) else {
            return
        }
        await activity.end(content, dismissalPolicy: .after(.now + 900))
    }

    private func observeActivityPushTokens(for activity: Activity<OperatorRunAttributes>) {
        let runId = activity.attributes.runId
        guard activityTokenTasks[runId] == nil else { return }
        activityTokenTasks[runId] = Task { [weak self] in
            for await tokenData in activity.pushTokenUpdates {
                if Task.isCancelled { break }
                let tokenHex = tokenData.map { String(format: "%02x", $0) }.joined()
                guard !tokenHex.isEmpty, OperatorConfig.isConfigured else { continue }
                _ = try? await HubClient.shared.registerPushToken(
                    token: tokenHex,
                    kind: "live_activity_update",
                    runId: runId,
                    sandbox: Self.isSandboxBuild
                )
            }
            await MainActor.run {
                self?.activityTokenTasks[runId] = nil
            }
        }
    }
    #endif

    private func observeLiveActivityPushToStartTokens() {
        #if canImport(ActivityKit)
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        guard pushToStartTask == nil else { return }
        pushToStartTask = Task {
            for await tokenData in Activity<OperatorRunAttributes>.pushToStartTokenUpdates {
                if Task.isCancelled { break }
                let tokenHex = tokenData.map { String(format: "%02x", $0) }.joined()
                guard !tokenHex.isEmpty, OperatorConfig.isConfigured else { continue }
                _ = try? await HubClient.shared.registerPushToken(
                    token: tokenHex,
                    kind: "live_activity_start",
                    runId: nil,
                    sandbox: Self.isSandboxBuild
                )
            }
        }
        #endif
    }

    // MARK: - Global Notification SSE Stream

    public func connectStream(client: HubClient = .shared) {
        guard streamTask == nil else { return }
        streamTask = Task { [weak self] in
            var backoffSeconds: Double = 2.0
            while !Task.isCancelled {
                guard OperatorConfig.isConfigured else {
                    await MainActor.run { self?.isStreamConnected = false }
                    try? await Task.sleep(for: .seconds(3))
                    continue
                }
                await MainActor.run { self?.isStreamConnected = true }
                do {
                    try await client.streamNotifications { event in
                        await MainActor.run {
                            self?.handleHubEvent(event)
                        }
                    }
                    backoffSeconds = 2.0
                } catch {
                    if Task.isCancelled { break }
                }
                await MainActor.run { self?.isStreamConnected = false }
                try? await Task.sleep(for: .seconds(backoffSeconds))
                backoffSeconds = min(20.0, backoffSeconds * 1.5)
            }
        }
    }

    public func disconnectStream() {
        streamTask?.cancel()
        streamTask = nil
        isStreamConnected = false
    }

    private func handleHubEvent(_ event: HubNotificationEvent) {
        latestEvent = event
        let p = event.payload

        switch event.type {
        case "run_started":
            guard let runId = p.run_id else { break }
            let agent = p.agent ?? "agent"
            let repoName = p.repo_name ?? "workspace"
            runStartDates[runId] = Date()
            runProgressById[runId] = 0.12
            runMetaById[runId] = (agent: agent, repoName: repoName, promptPreview: p.step_text ?? p.mode ?? "")
            updateActivityFromEvent(
                runId: runId,
                agent: agent,
                repoName: repoName,
                status: p.status ?? "running",
                phase: (p.mode?.lowercased() == "execute") ? "Executing" : "Planning",
                progress: 0.12,
                screenshotCount: p.screenshot_count ?? 0,
                dirtyCount: p.dirty_count ?? 0,
                lastLine: p.step_text ?? "Started \(agent.uppercased())"
            )
            onRunLifecycleEvent?(event)

        case "run_progress":
            guard let runId = p.run_id else { break }
            let meta = runMetaById[runId]
            let prev = runProgressById[runId] ?? 0.2
            let nextProgress = min(0.92, prev + 0.08)
            runProgressById[runId] = nextProgress
            updateActivityFromEvent(
                runId: runId,
                agent: p.agent ?? meta?.agent ?? "agent",
                repoName: p.repo_name ?? meta?.repoName ?? "workspace",
                status: p.status ?? "running",
                phase: "Running",
                progress: nextProgress,
                screenshotCount: p.screenshot_count ?? 0,
                dirtyCount: p.dirty_count ?? 0,
                lastLine: p.step_text ?? ""
            )

        case "run_completed":
            guard let runId = p.run_id else { break }
            let status = p.status ?? "completed"
            let shots = p.screenshot_count ?? 0
            let dirty = p.dirty_count ?? 0
            let summary = p.summary ?? ""
            let agent = (p.agent ?? runMetaById[runId]?.agent ?? "Agent").uppercased()
            let repo = p.repo_name ?? runMetaById[runId]?.repoName ?? "workspace"

            endLiveActivity(
                runId: runId,
                status: status,
                screenshotCount: shots,
                dirtyCount: dirty,
                summary: summary
            )

            let isAppBackgrounded = UIApplication.shared.applicationState != .active
            let isViewingDifferentRun = activeRunIdForSuppression != runId
            if isAppBackgrounded || isViewingDifferentRun {
                let title = "\(agent) \(status == "completed" ? "Finished" : status.capitalized) · \(repo)"
                var statsParts: [String] = []
                statsParts.append("\(shots) screenshot\(shots == 1 ? "" : "s")")
                statsParts.append("\(dirty) dirty file\(dirty == 1 ? "" : "s")")
                let statsLine = statsParts.joined(separator: " · ")
                let body = summary.isEmpty ? statsLine : "\(statsLine)\n\(summary)"
                postLocalNotification(
                    identifier: "run-\(runId)",
                    title: title,
                    body: body,
                    categoryIdentifier: nil,
                    userInfo: ["run_id": runId]
                )
            }
            onRunLifecycleEvent?(event)

        case "approval_required":
            guard let approvalId = p.approval_id, let runId = p.run_id else { break }
            let title = p.title ?? "High-Risk Step Approval"
            let preview = p.command_preview ?? ""
            let category = p.risk_category ?? "deploy"
            let item = ApprovalItem(
                id: approvalId,
                run_id: runId,
                risk_category: category,
                title: title,
                command_preview: preview,
                status: "pending",
                decided_at: nil,
                created_at: event.timestamp
            )
            if !pendingApprovals.contains(where: { $0.id == approvalId }) {
                pendingApprovals.insert(item, at: 0)
            }
            if let meta = runMetaById[runId] {
                updateActivityFromEvent(
                    runId: runId,
                    agent: meta.agent,
                    repoName: meta.repoName,
                    status: "approval_required",
                    phase: "Needs Approval",
                    progress: runProgressById[runId] ?? 0.65,
                    screenshotCount: p.screenshot_count ?? 0,
                    dirtyCount: p.dirty_count ?? 0,
                    lastLine: preview.isEmpty ? title : preview
                )
            }
            let body = preview.isEmpty ? "Tap Allow or Deny to respond." : preview
            postLocalNotification(
                identifier: "approval-\(approvalId)",
                title: "Approval Required · \(title)",
                body: body,
                categoryIdentifier: Self.approvalCategoryIdentifier,
                userInfo: ["approval_id": approvalId, "run_id": runId]
            )
            onRunLifecycleEvent?(event)

        case "approval_resolved":
            if let approvalId = p.approval_id {
                pendingApprovals.removeAll { $0.id == approvalId }
                UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["approval-\(approvalId)"])
                onApprovalResolvedEvent?(approvalId, p.decision ?? "resolved")
            }
            if let runId = p.run_id, let meta = runMetaById[runId] {
                updateActivityFromEvent(
                    runId: runId,
                    agent: meta.agent,
                    repoName: meta.repoName,
                    status: "running",
                    phase: "Resumed",
                    progress: runProgressById[runId] ?? 0.7,
                    screenshotCount: 0,
                    dirtyCount: 0,
                    lastLine: "Approval \(p.decision ?? "resolved")"
                )
            }

        case "ios_build_update":
            if let buildStatus = p.status,
               ["installed", "ota_ready", "failed"].contains(buildStatus),
               UIApplication.shared.applicationState != .active {
                let appName = p.app_name ?? "Mobile Build"
                let detail = p.error ?? p.step ?? buildStatus.capitalized
                postLocalNotification(
                    identifier: "build-\(p.id ?? event.id)",
                    title: "\(appName) · \(buildStatus.uppercased())",
                    body: detail,
                    categoryIdentifier: nil,
                    userInfo: p.run_id.map { ["run_id": $0] } ?? [:]
                )
            }
            onBuildUpdateEvent?(event)

        default:
            break
        }
    }

    private func updateActivityFromEvent(
        runId: String,
        agent: String,
        repoName: String,
        status: String,
        phase: String,
        progress: Double,
        screenshotCount: Int,
        dirtyCount: Int,
        lastLine: String
    ) {
        #if canImport(ActivityKit)
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let elapsed = elapsedSeconds(for: runId)
        let state = OperatorRunAttributes.ContentState(
            status: status,
            phase: phase,
            progress: max(0.05, min(1.0, progress)),
            elapsedSeconds: elapsed,
            screenshotCount: max(0, screenshotCount),
            dirtyCount: max(0, dirtyCount),
            lastLine: String(lastLine.prefix(140))
        )
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(300))

        if let existing = Activity<OperatorRunAttributes>.activities.first(where: { $0.attributes.runId == runId }) {
            let activityId = existing.id
            Task {
                await Self.performActivityUpdate(activityId: activityId, content: content)
            }
            observeActivityPushTokens(for: existing)
            return
        }

        let attrs = OperatorRunAttributes(
            runId: runId,
            agent: agent,
            repoName: repoName,
            promptPreview: runMetaById[runId]?.promptPreview ?? lastLine
        )
        var created: Activity<OperatorRunAttributes>?
        do {
            created = try Activity.request(attributes: attrs, content: content, pushType: .token)
        } catch {
            created = try? Activity.request(attributes: attrs, content: content, pushType: nil)
        }
        if let created {
            observeActivityPushTokens(for: created)
        }
        #endif
    }

    private func elapsedSeconds(for runId: String) -> Int {
        guard let start = runStartDates[runId] else { return 0 }
        return max(0, Int(Date().timeIntervalSince(start)))
    }

    private func postLocalNotification(
        identifier: String,
        title: String,
        body: String,
        categoryIdentifier: String?,
        userInfo: [String: String]
    ) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        if let categoryIdentifier {
            content.categoryIdentifier = categoryIdentifier
        }
        if !userInfo.isEmpty {
            content.userInfo = userInfo
        }
        let req = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }
}
