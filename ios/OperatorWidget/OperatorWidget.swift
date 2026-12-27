import SwiftUI
import WidgetKit

struct OperatorWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
}

struct OperatorWidgetProvider: TimelineProvider {
    private var placeholderSnapshot: WidgetSnapshot {
        WidgetSnapshot(online: true, activeRuns: 0, ramPercent: 45, leadsCount: 0, modelLabel: "Local Model", updatedAt: Date())
    }

    func placeholder(in context: Context) -> OperatorWidgetEntry {
        OperatorWidgetEntry(date: Date(), snapshot: placeholderSnapshot)
    }

    func getSnapshot(in context: Context, completion: @escaping (OperatorWidgetEntry) -> Void) {
        completion(OperatorWidgetEntry(date: Date(), snapshot: WidgetSnapshot.load() ?? placeholderSnapshot))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<OperatorWidgetEntry>) -> Void) {
        let initial = WidgetSnapshot.load() ?? placeholderSnapshot
        nonisolated(unsafe) let finish = completion
        Task {
            var snap = initial
            if OperatorConfig.isConfigured, let pulse = try? await HubClient.shared.fetchPulse() {
                let leadsVal = pulse.services.first(where: { $0.id == "pipeline" })?.detail
                    .components(separatedBy: CharacterSet.decimalDigits.inverted).joined() ?? "0"
                snap = WidgetSnapshot(
                    online: true,
                    activeRuns: pulse.active_runs,
                    ramPercent: pulse.host.memory.percent,
                    leadsCount: Int(leadsVal) ?? 0,
                    modelLabel: pulse.services.first(where: { $0.id == "tensorfold" })?.detail ?? "Local",
                    updatedAt: Date()
                )
                WidgetSnapshot.save(snap)
            }
            let entry = OperatorWidgetEntry(date: Date(), snapshot: snap)
            let next = Calendar.current.date(byAdding: .minute, value: 15, to: Date()) ?? Date().addingTimeInterval(900)
            finish(Timeline(entries: [entry], policy: .after(next)))
        }
    }
}

struct OperatorWidgetEntryView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.pixelLength) private var pixel
    let entry: OperatorWidgetEntry

    private var snapshot: WidgetSnapshot { entry.snapshot }
    private var fullColor: Bool { renderingMode == .fullColor }
    private var ink: Color { fullColor ? OpTheme.ink : .primary }
    private var secondaryInk: Color { fullColor ? OpTheme.muted : .primary }
    private var signal: OpSignal { snapshot.online ? .ready : .blocked }
    private var status: String { snapshot.online ? "Live" : "Offline" }
    private var symbol: String { snapshot.online ? "bolt.fill" : "bolt.slash" }

    var body: some View {
        if family == .accessoryRectangular {
            accessory
                .widgetURL(URL(string: "operator://voice"))
        } else {
            // WidgetKit supplies the outer margins. Condense the readings before shrinking Voice.
            ViewThatFits(in: .vertical) {
                dashboard(compact: false)
                dashboard(compact: true)
                    .dynamicTypeSize(...DynamicTypeSize.large)
            }
        }
    }

    private var accessory: some View {
        VStack(alignment: .leading, spacing: OpSpace.xxs) {
            HStack(spacing: OpSpace.xs) {
                Image(systemName: symbol).widgetAccentable()
                Text("OP · \(status)")
            }
            .font(OpFont.caption.weight(.semibold))
            Text("\(snapshot.activeRuns) active · RAM \(snapshot.ramPercent)%")
                .font(OpFont.caption).opTabular()
            Text(snapshot.modelLabel).opTelemetry()
        }
        .foregroundStyle(ink)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }

    private func dashboard(compact: Bool) -> some View {
        let small = family == .systemSmall
        return VStack(alignment: .leading, spacing: 0) {
            if small {
                ViewThatFits(in: .horizontal) {
                    header("Mac Hub", compact: compact)
                    header("OP", compact: compact)
                }
            } else {
                header("Mac Hub", compact: compact)
            }

            Spacer(minLength: compact ? OpSpace.xxs : OpSpace.xs)

            HStack(alignment: .firstTextBaseline, spacing: OpSpace.sm) {
                metric("Active", count: snapshot.activeRuns, compact: compact)
                metric("RAM", count: snapshot.ramPercent, compact: compact, suffix: "%")
            }

            Spacer(minLength: compact ? OpSpace.xxs : OpSpace.xs)

            HStack(spacing: OpSpace.sm) {
                quickLink(url: "operator://voice", icon: "mic.fill", label: "Voice", primary: true)
                if !small {
                    quickLink(url: "operator://command", icon: "sparkles", label: "Ask")
                    quickLink(url: "operator://runs", icon: "bolt.horizontal.fill", label: "Runs")
                }
            }
            .layoutPriority(1)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }

    private func header(_ title: String, compact: Bool) -> some View {
        HStack(spacing: OpSpace.xs) {
            Text(title)
                .font(OpFont.label)
                .foregroundStyle(ink)
                .layoutPriority(1)
            if family == .systemMedium && snapshot.online {
                Text(snapshot.modelLabel)
                    .opTelemetry()
                    .foregroundStyle(secondaryInk)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
            connection(compact: compact)
                .layoutPriority(1)
        }
    }

    @ViewBuilder
    private func connection(compact: Bool) -> some View {
        if fullColor && !compact {
            OpStatusPill(status, signal: signal, systemImage: symbol)
        } else {
            HStack(spacing: OpSpace.xs) {
                Image(systemName: symbol).accessibilityHidden(true)
                Text(status)
            }
            .font(OpFont.caption.weight(.semibold))
            .foregroundStyle(fullColor ? signal.tint : .primary)
            .widgetAccentable()
        }
    }

    private func metric(_ label: String, count: Int, compact: Bool, suffix: String = "") -> some View {
        let value = count.formatted() + suffix
        return VStack(alignment: .leading, spacing: OpSpace.xxs) {
            Text(label).font(OpFont.caption).foregroundStyle(secondaryInk)
            Group {
                if count >= 10_000 {
                    ViewThatFits(in: .horizontal) {
                        Text(value)
                        Text(count.formatted(.number.notation(.compactName)) + suffix)
                    }
                } else {
                    Text(value)
                }
            }
            .font(compact ? OpFont.section : OpFont.metric)
            .minimumScaleFactor(0.72)
            .opTabular()
            .foregroundStyle(ink)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(value)
    }

    private func quickLink(url: String, icon: String, label: String, primary: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: OpRadius.control, style: .continuous)
        return Link(destination: URL(string: url)!) {
            HStack(spacing: OpSpace.xs) {
                Image(systemName: icon).accessibilityHidden(true)
                Text(label)
            }
            .font(OpFont.label)
            .foregroundStyle(primary && fullColor ? OpTheme.canvas : ink)
            .frame(maxWidth: .infinity, minHeight: OpSpace.hit)
            .background {
                if fullColor {
                    shape.fill(primary ? OpTheme.mint : OpTheme.elevated)
                } else if primary {
                    shape.strokeBorder(.primary, lineWidth: pixel)
                }
            }
            .widgetAccentable(primary)
            .contentShape(Rectangle())
        }
    }
}

struct OperatorWidget: Widget {
    let kind: String = "OperatorWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: OperatorWidgetProvider()) { entry in
            OperatorWidgetEntryView(entry: entry)
                .containerBackground(OpTheme.canvas, for: .widget)
        }
        .configurationDisplayName("Operator")
        .description("Live Mac AI hub status with 1-tap Voice, Ask, and Runs.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular])
    }
}

@main
struct OperatorWidgetBundle: WidgetBundle {
    var body: some Widget {
        OperatorWidget()
        OperatorLiveActivity()
    }
}
