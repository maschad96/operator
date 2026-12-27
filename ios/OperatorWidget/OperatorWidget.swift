import SwiftUI
import WidgetKit

struct OperatorWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
}

struct OperatorWidgetProvider: TimelineProvider {
    private var placeholderSnapshot: WidgetSnapshot {
        WidgetSnapshot(online: true, activeRuns: 0, ramPercent: 45, leadsCount: 3968, modelLabel: "Qwen3.8-27B", updatedAt: Date())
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
    let entry: OperatorWidgetEntry

    var body: some View {
        switch family {
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Image(systemName: entry.snapshot.online ? "bolt.fill" : "bolt.slash")
                    Text("OP · \(entry.snapshot.online ? "LIVE" : "IDLE")")
                        .font(.system(size: 12, weight: .black, design: .monospaced))
                }
                Text("\(entry.snapshot.activeRuns) active · RAM \(entry.snapshot.ramPercent)%")
                    .font(.system(size: 11, design: .monospaced))
                Text(entry.snapshot.modelLabel)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .widgetURL(URL(string: "operator://voice"))

        case .systemSmall:
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("OP")
                        .font(.system(size: 12, weight: .black, design: .monospaced))
                        .foregroundStyle(OpTheme.canvas)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(OpTheme.mint, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    Spacer()
                    Circle()
                        .fill(entry.snapshot.online ? OpTheme.mint : OpTheme.crimson)
                        .frame(width: 8, height: 8)
                }
                Spacer()
                Text(entry.snapshot.online ? "Mac Hub Live" : "Tap to Connect")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(OpTheme.ink)
                Text("\(entry.snapshot.leadsCount.formatted()) leads · \(entry.snapshot.ramPercent)% RAM")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(OpTheme.muted)
                Link(destination: URL(string: "operator://voice")!) {
                    HStack(spacing: 4) {
                        Image(systemName: "mic.fill").font(.system(size: 10, weight: .bold))
                        Text("Voice").font(.system(size: 11, weight: .bold))
                    }
                    .foregroundStyle(OpTheme.canvas)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(OpTheme.mint, in: Capsule())
                }
            }
            .padding(14)

        default:
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("OP")
                        .font(.system(size: 12, weight: .black, design: .monospaced))
                        .foregroundStyle(OpTheme.canvas)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(OpTheme.mint, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    Text("Hub · \(entry.snapshot.modelLabel)")
                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                        .foregroundStyle(OpTheme.ink)
                        .lineLimit(1)
                    Spacer()
                    Circle()
                        .fill(entry.snapshot.online ? OpTheme.mint : OpTheme.crimson)
                        .frame(width: 8, height: 8)
                }

                HStack(spacing: 12) {
                    statBlock(label: "ACTIVE", value: "\(entry.snapshot.activeRuns)")
                    statBlock(label: "RAM", value: "\(entry.snapshot.ramPercent)%")
                    statBlock(label: "LEADS", value: "\(entry.snapshot.leadsCount.formatted())")
                }

                HStack(spacing: 8) {
                    quickLink(url: "operator://voice", icon: "mic.fill", label: "Voice", primary: true)
                    quickLink(url: "operator://command", icon: "sparkles", label: "Ask", primary: false)
                    quickLink(url: "operator://runs", icon: "bolt.horizontal.fill", label: "Runs", primary: false)
                }
            }
            .padding(14)
        }
    }

    private func statBlock(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundStyle(OpTheme.muted)
            Text(value)
                .font(.system(size: 15, weight: .bold, design: .monospaced))
                .foregroundStyle(OpTheme.ink)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func quickLink(url: String, icon: String, label: String, primary: Bool) -> some View {
        Link(destination: URL(string: url)!) {
            HStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 11, weight: .bold))
                Text(label).font(.system(size: 12, weight: .bold))
            }
            .foregroundStyle(primary ? OpTheme.canvas : OpTheme.ink)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(primary ? OpTheme.mint : OpTheme.elevated, in: Capsule())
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
