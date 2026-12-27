import ActivityKit
import SwiftUI
import UIKit
import WidgetKit

struct OperatorLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: OperatorRunAttributes.self) { context in
            LockScreenBannerView(attributes: context.attributes, state: context.state)
                .activityBackgroundTint(OpTheme.canvas)
                .activitySystemActionForegroundColor(OpTheme.ink)
                .widgetURL(URL(string: "operator://runs/\(context.attributes.runId)"))
        } dynamicIsland: { context in
            let attributes = context.attributes
            let state = context.state
            let signal = statusSignal(state.status)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    AgentMark(agent: attributes.agent, status: state.status)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    ElapsedTime(seconds: state.elapsedSeconds)
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(phaseTitle(state))
                        .font(OpFont.label)
                        .foregroundStyle(signal.tint)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: OpSpace.xs) {
                        HStack(spacing: OpSpace.sm) {
                            Text(attributes.repoName)
                                .font(OpFont.label)
                                .foregroundStyle(OpTheme.ink)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 0)
                            RunMetrics(state: state)
                                .layoutPriority(1)
                        }
                        RunDetailLine(state: state, prompt: attributes.promptPreview)
                        ProgressBarStrip(progress: state.progress, signal: signal)
                            .padding(.top, OpSpace.xs)
                    }
                    .dynamicTypeSize(...DynamicTypeSize.xLarge)
                }
            } compactLeading: {
                AgentMark(agent: attributes.agent, status: state.status, compact: true)
            } compactTrailing: {
                ElapsedTime(seconds: state.elapsedSeconds, compactTint: signal.tint)
            } minimal: {
                Image(systemName: statusIcon(state.status))
                    .font(OpFont.label)
                    .foregroundStyle(signal.tint)
                    .accessibilityLabel(statusTitle(state.status))
            }
            .widgetURL(URL(string: "operator://runs/\(context.attributes.runId)"))
            .keylineTint(signal.tint)
        }
    }
}

private struct LockScreenBannerView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let attributes: OperatorRunAttributes
    let state: OperatorRunAttributes.ContentState

    var body: some View {
        let signal = statusSignal(state.status)
        let status = statusTitle(state.status)
        let phase = phaseTitle(state)
        VStack(alignment: .leading, spacing: OpSpace.sm) {
            HStack(spacing: OpSpace.sm) {
                Text(attributes.repoName)
                    .font(OpFont.section)
                    .foregroundStyle(OpTheme.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                ElapsedTime(seconds: state.elapsedSeconds)
                    .layoutPriority(1)
            }

            HStack(spacing: OpSpace.sm) {
                OpStatusPill(status, signal: signal, systemImage: statusIcon(state.status))
                    .layoutPriority(1)
                if phase.caseInsensitiveCompare(status) != .orderedSame {
                    Text(phase)
                        .font(OpFont.label)
                        .foregroundStyle(OpTheme.inkSecondary)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.85)

            RunDetailLine(state: state, prompt: attributes.promptPreview, lines: typeSize > .large ? 1 : 2)
            ProgressBarStrip(progress: state.progress, signal: signal)

            HStack(spacing: OpSpace.sm) {
                Text(attributes.agent.uppercased())
                    .opTelemetry()
                    .foregroundStyle(OpTheme.muted)
                    .lineLimit(1)
                Spacer(minLength: 0)
                RunMetrics(state: state)
                    .layoutPriority(1)
            }
        }
        .padding(.horizontal, OpSpace.lg)
        .padding(.vertical, OpSpace.md)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }
}

private struct AgentMark: View {
    let agent: String
    let status: String
    var compact = false

    var body: some View {
        let symbol = Image(systemName: statusIcon(status))
            .foregroundStyle(statusSignal(status).tint)
        ViewThatFits(in: .horizontal) {
            if !compact {
                HStack(spacing: OpSpace.xs) {
                    symbol
                    Text(agent).foregroundStyle(OpTheme.ink)
                }
            }
            HStack(spacing: OpSpace.xxs) {
                symbol
                Text(agentShort(agent)).opTelemetry().foregroundStyle(OpTheme.ink)
            }
            symbol
        }
        .font(compact ? OpFont.caption.weight(.semibold) : OpFont.label)
        .dynamicTypeSize(...DynamicTypeSize.large)
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(agent), \(statusTitle(status))")
    }
}

private struct ElapsedTime: View {
    let seconds: Int
    var compactTint: Color?

    var body: some View {
        HStack(spacing: OpSpace.xs) {
            if compactTint == nil {
                Image(systemName: "clock")
                    .font(OpFont.caption)
                    .foregroundStyle(OpTheme.muted)
                    .accessibilityHidden(true)
            }
            Text(formatElapsed(seconds))
                .font(compactTint == nil ? OpFont.label : OpFont.caption.weight(.semibold))
                .opTabular()
                .lineLimit(1)
                .allowsTightening(true)
                .minimumScaleFactor(0.7)
                .accessibilityLabel("Elapsed time")
                .accessibilityValue(formatElapsed(seconds))
        }
        .foregroundStyle(compactTint ?? OpTheme.ink)
        .dynamicTypeSize(...DynamicTypeSize.large)
    }
}

private struct RunDetailLine: View {
    let state: OperatorRunAttributes.ContentState
    let prompt: String
    var lines = 1

    var body: some View {
        if !state.lastLine.isEmpty {
            Text(state.lastLine)
                .opTelemetry()
                .foregroundStyle(OpTheme.inkSecondary)
                .lineLimit(lines)
        } else if !prompt.isEmpty {
            Text(prompt)
                .font(OpFont.caption)
                .foregroundStyle(OpTheme.muted)
                .lineLimit(1)
        }
    }
}

private struct RunMetrics: View {
    let state: OperatorRunAttributes.ContentState

    var body: some View {
        HStack(spacing: OpSpace.md) {
            Label("\(state.screenshotCount)", systemImage: "photo")
                .foregroundStyle(state.screenshotCount > 0 ? OpSignal.active.tint : OpTheme.muted)
                .accessibilityLabel("Screenshots")
                .accessibilityValue("\(state.screenshotCount)")
            Label("\(state.dirtyCount)", systemImage: "doc.badge.ellipsis")
                .foregroundStyle(state.dirtyCount > 0 ? OpSignal.pending.tint : OpTheme.muted)
                .accessibilityLabel("Changed files")
                .accessibilityValue("\(state.dirtyCount)")
        }
        .labelStyle(.titleAndIcon)
        .font(OpFont.caption.weight(.semibold))
        .opTabular()
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }
}

private struct ProgressBarStrip: View {
    let progress: Double
    let signal: OpSignal

    var body: some View {
        GeometryReader { geometry in
            let clamped = max(0.04, min(1.0, progress))
            Capsule()
                .fill(OpTheme.hairline)
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(signal.tint)
                        .frame(width: geometry.size.width * clamped)
                }
        }
        .frame(height: OpSpace.xxs)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Run progress")
        .accessibilityValue(progress.formatted(.percent.precision(.fractionLength(0))))
    }
}

private func statusTitle(_ status: String) -> String {
    switch status.lowercased() {
    case "ota_ready": return "OTA ready"
    case "approval_required": return "Needs approval"
    case "waiting_approval": return "Awaiting approval"
    default: return status.replacingOccurrences(of: "_", with: " ").capitalized
    }
}

private func phaseTitle(_ state: OperatorRunAttributes.ContentState) -> String {
    let phase = state.phase.replacingOccurrences(of: "_", with: " ")
    return phase.isEmpty ? statusTitle(state.status) : phase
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

private func statusSignal(_ status: String) -> OpSignal {
    switch status.lowercased() {
    case "completed", "installed", "ota_ready":
        return .ready
    case "failed", "error", "denied":
        return .blocked
    case "approval_required", "waiting_approval", "stopped":
        return .pending
    default:
        return .active
    }
}

private func statusIcon(_ status: String) -> String {
    switch status.lowercased() {
    case "completed", "installed":
        // Keep the completion mark visible even on symbol sets without checkmark.bolt.fill.
        if UIImage(systemName: "checkmark.bolt.fill") != nil { return "checkmark.bolt.fill" }
        return UIImage(systemName: "bolt.badge.checkmark.fill") != nil ? "bolt.badge.checkmark.fill" : "checkmark.circle.fill"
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
