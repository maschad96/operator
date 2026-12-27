import ActivityKit
import SwiftUI
import WidgetKit

struct OperatorLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: OperatorRunAttributes.self) { context in
            LockScreenBannerView(attributes: context.attributes, state: context.state)
                .activityBackgroundTint(OpTheme.canvas.opacity(0.94))
                .activitySystemActionForegroundColor(OpTheme.mint)
                .widgetURL(URL(string: "operator://runs/\(context.attributes.runId)"))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    AgentBadgePill(agent: context.attributes.agent, status: context.state.status)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    HStack(spacing: 5) {
                        StatusDot(status: context.state.status)
                        Text(formatElapsed(context.state.elapsedSeconds))
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .foregroundStyle(OpTheme.ink)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Text(context.attributes.repoName)
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(OpTheme.ink)
                                .lineLimit(1)
                            Text("·")
                                .foregroundStyle(OpTheme.muted)
                            Text(context.state.phase)
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                .foregroundStyle(statusColor(context.state.status))
                                .lineLimit(1)
                            Spacer()
                            MetricsBadges(
                                screenshotCount: context.state.screenshotCount,
                                dirtyCount: context.state.dirtyCount
                            )
                        }

                        if !context.state.lastLine.isEmpty {
                            Text(context.state.lastLine)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(OpTheme.muted)
                                .lineLimit(1)
                        } else if !context.attributes.promptPreview.isEmpty {
                            Text(context.attributes.promptPreview)
                                .font(.system(size: 11))
                                .foregroundStyle(OpTheme.muted)
                                .lineLimit(1)
                        }

                        ProgressBarStrip(progress: context.state.progress, status: context.state.status)
                    }
                }
            } compactLeading: {
                HStack(spacing: 4) {
                    StatusDot(status: context.state.status)
                    Text(agentShort(context.attributes.agent))
                        .font(.system(size: 11, weight: .black, design: .monospaced))
                        .foregroundStyle(OpTheme.ink)
                }
            } compactTrailing: {
                Text(formatElapsed(context.state.elapsedSeconds))
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(statusColor(context.state.status))
            } minimal: {
                Image(systemName: statusIcon(context.state.status))
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(statusColor(context.state.status))
            }
            .widgetURL(URL(string: "operator://runs/\(context.attributes.runId)"))
            .keylineTint(statusColor(context.state.status))
        }
    }
}

private struct LockScreenBannerView: View {
    let attributes: OperatorRunAttributes
    let state: OperatorRunAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                AgentBadgePill(agent: attributes.agent, status: state.status)
                Text(attributes.repoName)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(OpTheme.ink)
                    .lineLimit(1)
                Spacer()
                Text(state.phase.uppercased())
                    .font(.system(size: 10, weight: .black, design: .monospaced))
                    .foregroundStyle(statusColor(state.status))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(statusColor(state.status).opacity(0.16), in: Capsule())
            }

            if !state.lastLine.isEmpty {
                Text(state.lastLine)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(OpTheme.ink.opacity(0.88))
                    .lineLimit(2)
            } else if !attributes.promptPreview.isEmpty {
                Text(attributes.promptPreview)
                    .font(.system(size: 12))
                    .foregroundStyle(OpTheme.muted)
                    .lineLimit(1)
            }

            ProgressBarStrip(progress: state.progress, status: state.status)

            HStack(spacing: 12) {
                Label(formatElapsed(state.elapsedSeconds), systemImage: "clock")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(OpTheme.muted)

                MetricsBadges(
                    screenshotCount: state.screenshotCount,
                    dirtyCount: state.dirtyCount
                )

                Spacer()

                Text(state.status.capitalized)
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(statusColor(state.status))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }
}

private struct AgentBadgePill: View {
    let agent: String
    let status: String

    var body: some View {
        HStack(spacing: 4) {
            StatusDot(status: status)
            Text(agent.uppercased())
                .font(.system(size: 10, weight: .black, design: .monospaced))
                .foregroundStyle(OpTheme.canvas)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(statusColor(status), in: Capsule())
    }
}

private struct StatusDot: View {
    let status: String

    var body: some View {
        Circle()
            .fill(statusColor(status))
            .frame(width: 7, height: 7)
    }
}

private struct MetricsBadges: View {
    let screenshotCount: Int
    let dirtyCount: Int

    var body: some View {
        HStack(spacing: 8) {
            Label("\(screenshotCount)", systemImage: "photo")
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(screenshotCount > 0 ? OpTheme.sky : OpTheme.muted)
            Label("\(dirtyCount)", systemImage: "doc.badge.ellipsis")
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(dirtyCount > 0 ? OpTheme.amber : OpTheme.muted)
        }
    }
}

private struct ProgressBarStrip: View {
    let progress: Double
    let status: String

    var body: some View {
        GeometryReader { geo in
            let clamped = max(0.04, min(1.0, progress))
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.12))
                    .frame(height: 5)
                Capsule()
                    .fill(statusColor(status))
                    .frame(width: geo.size.width * clamped, height: 5)
            }
        }
        .frame(height: 5)
    }
}

private func agentShort(_ agent: String) -> String {
    switch agent.lowercased() {
    case "codex": return "CDX"
    case "claude": return "CLD"
    case "gemini": return "GEM"
    case "agy": return "AGY"
    default: return String(agent.prefix(3)).uppercased()
    }
}

private func statusColor(_ status: String) -> Color {
    switch status.lowercased() {
    case "completed", "installed", "ota_ready":
        return OpTheme.mint
    case "failed", "error", "denied":
        return OpTheme.crimson
    case "approval_required", "waiting_approval", "stopped":
        return OpTheme.amber
    default:
        return OpTheme.sky
    }
}

private func statusIcon(_ status: String) -> String {
    switch status.lowercased() {
    case "completed", "installed": return "checkmark.bolt.fill"
    case "failed", "error": return "xmark.octagon.fill"
    case "approval_required", "waiting_approval": return "exclamationmark.shield.fill"
    default: return "bolt.fill"
    }
}

private func formatElapsed(_ seconds: Int) -> String {
    let s = max(0, seconds)
    let mins = s / 60
    let rem = s % 60
    return String(format: "%d:%02d", mins, rem)
}
