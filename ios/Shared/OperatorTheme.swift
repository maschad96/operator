import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Graphite surfaces and signal ink

public enum OpTheme {
    private static func rgb(_ hex: UInt32) -> Color {
        Color(.sRGB, red: Double(hex >> 16) / 255,
              green: Double((hex >> 8) & 255) / 255, blue: Double(hex & 255) / 255)
    }

    public static let canvasDeep = rgb(0x060809)
    public static let canvas = rgb(0x0B0E10)
    public static let recessed = rgb(0x101416)
    public static let rail = rgb(0x13181B)
    public static let surface = rgb(0x181D20)
    public static let elevated = rgb(0x21282C)
    public static let surfaceHover = rgb(0x293237)
    public static let subtleFill = Color.white.opacity(0.06)
    public static let hairline = Color.white.opacity(0.14)
    public static let hairlineStrong = Color.white.opacity(0.26)
    public static let specular = Color.white.opacity(0.30)

    public static let ink = rgb(0xF4F6F4)
    public static let inkSecondary = rgb(0xCBD4D6)
    public static let muted = rgb(0xA0ADB3)

    public static let mint = rgb(0x65E0B3)
    public static let amber = rgb(0xFFC36C)
    public static let crimson = rgb(0xFF8590)
    public static let sky = rgb(0x79C7FF)
    public static let mintSoft = OpSignal.ready.soft
    public static let amberSoft = OpSignal.pending.soft
    public static let crimsonSoft = OpSignal.blocked.soft
    public static let skySoft = OpSignal.active.soft
}

/// Choose the role at the call site. No dependency on app or hub models.
public enum OpSignal: Sendable {
    case ready, pending, blocked, active

    public var tint: Color {
        switch self {
        case .ready: OpTheme.mint
        case .pending: OpTheme.amber
        case .blocked: OpTheme.crimson
        case .active: OpTheme.sky
        }
    }

    public var soft: Color { tint.opacity(0.11) }
    public var border: Color { tint.opacity(0.32) }
}

public enum OpSpace {
    public static let xxs: CGFloat = 2
    public static let xs: CGFloat = 4
    public static let sm: CGFloat = 8
    public static let md: CGFloat = 12
    public static let lg: CGFloat = 16
    public static let xl: CGFloat = 20
    public static let xxl: CGFloat = 24
    public static let section: CGFloat = 32
    public static let hit: CGFloat = 44
}

public enum OpRadius {
    public static let badge: CGFloat = 8
    public static let control: CGFloat = 12
    public static let panel: CGFloat = 16
    public static let sheet: CGFloat = 24
}

public enum OpFont {
    public static let display = Font.title.bold()
    public static let section = Font.headline
    public static let body = Font.body
    public static let label = Font.subheadline.weight(.semibold)
    public static let caption = Font.footnote
    public static let metric = Font.title2.weight(.semibold).monospacedDigit()
    public static let telemetry = Font.system(.footnote, design: .monospaced, weight: .medium)
}

public enum OpMotion {
    public static let pressedScale: CGFloat = 0.98
    public static let press = Animation.easeOut(duration: 0.14)
    public static let transition = Animation.easeOut(duration: 0.20)
}

// MARK: - Surfaces and row rhythm

public struct OpCardModifier: ViewModifier {
    var radius: CGFloat
    var stroke: Color
    var fill: Color
    @Environment(\.pixelLength) private var pixel

    public init(radius: CGFloat = 18, stroke: Color = OpTheme.hairline, fill: Color = OpTheme.surface) {
        self.radius = radius
        self.stroke = stroke
        self.fill = fill
    }

    public func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background(fill, in: shape)
            .overlay(shape.strokeBorder(stroke, lineWidth: pixel).allowsHitTesting(false))
    }
}

public extension View {
    func opCard(radius: CGFloat = 18, stroke: Color = OpTheme.hairline, fill: Color = OpTheme.surface) -> some View {
        modifier(OpCardModifier(radius: radius, stroke: stroke, fill: fill))
    }

    /// Apply inside the button label so the entire flat row is tappable.
    func opInsetRow(horizontal: CGFloat = OpSpace.lg, vertical: CGFloat = OpSpace.md) -> some View {
        padding(.horizontal, horizontal)
            .padding(.vertical, vertical)
            .frame(maxWidth: .infinity, minHeight: OpSpace.hit, alignment: .leading)
            .contentShape(Rectangle())
    }

    func opTelemetry() -> some View { font(OpFont.telemetry) }
    func opTabular() -> some View { monospacedDigit() }
}

/// A single shell for edge-to-edge rows. Content supplies its own insets.
public struct OpPanel<Content: View>: View {
    @Environment(\.pixelLength) private var pixel
    private let radius: CGFloat
    private let fill: Color
    private let stroke: Color
    private let specular: Bool
    private let content: Content

    public init(radius: CGFloat = OpRadius.panel, fill: Color = OpTheme.surface,
                stroke: Color = OpTheme.hairline, specular: Bool = true,
                @ViewBuilder content: () -> Content) {
        self.radius = radius
        self.fill = fill
        self.stroke = stroke
        self.specular = specular
        self.content = content()
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        VStack(alignment: .leading, spacing: 0) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipShape(shape)
            .opCard(radius: radius, stroke: stroke, fill: fill)
            .overlay {
                if specular {
                    shape.strokeBorder(OpTheme.specular, lineWidth: pixel)
                        .mask(alignment: .top) {
                            LinearGradient(colors: [.white, .clear], startPoint: .top, endPoint: .bottom)
                                .frame(height: OpSpace.md)
                        }
                        .allowsHitTesting(false)
                }
            }
    }
}

public struct OpDivider: View {
    @Environment(\.pixelLength) private var pixel
    private let inset: CGFloat
    private let color: Color

    public init(inset: CGFloat = 0, color: Color = OpTheme.hairline) {
        self.inset = inset
        self.color = color
    }

    public var body: some View {
        Rectangle().fill(color).frame(height: pixel).padding(.leading, inset)
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

public struct OpSectionHeader<Trailing: View>: View {
    private let title: String
    private let trailing: Trailing

    public init(_ title: String, @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
        self.title = title
        self.trailing = trailing()
    }

    public var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: OpSpace.sm) {
                heading
                Spacer(minLength: 0)
                trailing
            }
            VStack(alignment: .leading, spacing: OpSpace.xs) {
                heading
                trailing
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .font(OpFont.caption).foregroundStyle(OpTheme.muted)
    }

    private var heading: some View {
        Text(title).font(OpFont.section).foregroundStyle(OpTheme.ink)
            .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Status and telemetry

public extension Image {
    /// One pulse on activation. Never animate the adjacent text or a resting status.
    func opPulse(active: Bool) -> some View {
        modifier(OpPulse(active: active))
    }
}

private struct OpPulse: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let active: Bool

    func body(content: Content) -> some View {
        content.symbolEffect(.pulse, options: .nonRepeating, isActive: active && !reduceMotion)
    }
}

public struct OpStatusPill: View {
    @Environment(\.pixelLength) private var pixel
    private let title: String
    private let signal: OpSignal
    private let systemImage: String?
    private let active: Bool

    public init(_ title: String, signal: OpSignal, systemImage: String? = nil, active: Bool = false) {
        self.title = title
        self.signal = signal
        self.systemImage = systemImage
        self.active = active
    }

    public var body: some View {
        HStack(spacing: OpSpace.xs) {
            Image(systemName: systemImage ?? "circle.fill")
                .opPulse(active: active)
                .font(systemImage == nil ? .system(size: 7) : OpFont.caption)
                .accessibilityHidden(true)
            Text(title).font(OpFont.caption.weight(.semibold)).opTabular()
        }
        .foregroundStyle(signal.tint)
        .padding(.horizontal, OpSpace.sm).padding(.vertical, OpSpace.xs)
        .background(signal.soft, in: Capsule())
        .overlay(Capsule().strokeBorder(signal.border, lineWidth: pixel).allowsHitTesting(false))
    }
}

/// A flat readout for use alone or in a shared panel. The caption may include a signed delta.
public struct OpMetricTile: View {
    private let label: String
    private let value: String
    private let caption: String?
    private let signal: OpSignal?

    public init(_ label: String, value: String, caption: String? = nil, signal: OpSignal? = nil) {
        self.label = label
        self.value = value
        self.caption = caption
        self.signal = signal
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: OpSpace.xs) {
            Text(label).font(OpFont.caption).foregroundStyle(OpTheme.inkSecondary)
            Text(value).font(OpFont.metric).foregroundStyle(signal?.tint ?? OpTheme.ink)
            if let caption {
                Text(caption).font(OpFont.caption).opTabular().foregroundStyle(OpTheme.muted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

public struct OpKeyValueRow: View {
    private let key: String
    private let value: String
    private let signal: OpSignal?

    public init(_ key: String, value: String, signal: OpSignal? = nil) {
        self.key = key
        self.value = value
        self.signal = signal
    }

    public var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: OpSpace.sm) {
                label
                Spacer(minLength: 0)
                detail
            }
            VStack(alignment: .leading, spacing: OpSpace.xs) {
                label
                detail
            }
        }
        .opInsetRow()
        .accessibilityElement(children: .combine)
    }

    private var label: some View {
        Text(key).font(OpFont.caption).foregroundStyle(OpTheme.muted)
    }

    private var detail: some View {
        Text(value).font(OpFont.label).opTabular().foregroundStyle(signal?.tint ?? OpTheme.ink)
    }
}

public struct OpIconBadge: View {
    private let systemImage: String
    private let signal: OpSignal?

    public init(_ systemImage: String, signal: OpSignal? = nil) {
        self.systemImage = systemImage
        self.signal = signal
    }

    public var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(signal?.tint ?? OpTheme.inkSecondary)
            .frame(width: OpSpace.section, height: OpSpace.section)
            .background(signal?.soft ?? OpTheme.subtleFill,
                        in: RoundedRectangle(cornerRadius: OpRadius.badge, style: .continuous))
            .accessibilityHidden(true)
    }
}

// MARK: - Controls

private struct OpPressFeedback: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled
    let pressed: Bool
    var disabledOpacity = 0.6

    func body(content: Content) -> some View {
        content
            .opacity(enabled ? (pressed ? 0.82 : 1) : disabledOpacity)
            .scaleEffect(pressed && !reduceMotion ? OpMotion.pressedScale : 1)
            .animation(reduceMotion ? nil : OpMotion.press, value: pressed)
    }
}

/// Leaves the label's size, color and material intact.
public struct OpPressStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label.modifier(OpPressFeedback(pressed: configuration.isPressed))
    }
}

public struct OpPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(OpFont.label)
            .foregroundStyle(enabled ? OpTheme.canvas : OpTheme.inkSecondary)
            .multilineTextAlignment(.center)
            .padding(.horizontal, OpSpace.lg).padding(.vertical, OpSpace.md)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(enabled ? OpTheme.mint : OpTheme.surfaceHover,
                        in: RoundedRectangle(cornerRadius: OpRadius.control, style: .continuous))
            .contentShape(Rectangle())
            .modifier(OpPressFeedback(pressed: configuration.isPressed, disabledOpacity: 1))
    }
}

/// Keep the action and title in place while a request is in flight.
public struct OpPrimaryButton: View {
    private let title: String
    private let systemImage: String?
    private let isLoading: Bool
    private let action: () -> Void

    public init(_ title: String, systemImage: String? = nil, isLoading: Bool = false,
                action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.isLoading = isLoading
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: OpSpace.sm) {
                if isLoading {
                    ProgressView().controlSize(.small).tint(OpTheme.inkSecondary).accessibilityHidden(true)
                } else if let systemImage {
                    Image(systemName: systemImage).accessibilityHidden(true)
                }
                Text(title)
            }
        }
        .buttonStyle(OpPrimaryButtonStyle())
        .accessibilityValue(isLoading ? "In progress" : "")
        .disabled(isLoading)
    }
}

public struct OpHairlineButtonStyle: ButtonStyle {
    @Environment(\.pixelLength) private var pixel
    private let tint: Color?

    public init(tint: Color? = nil) { self.tint = tint }

    public func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: OpRadius.control, style: .continuous)
        let accent = tint ?? (configuration.role == .destructive ? OpTheme.crimson : nil)
        configuration.label
            .font(OpFont.label).foregroundStyle(accent ?? OpTheme.ink)
            .padding(.horizontal, OpSpace.md).padding(.vertical, OpSpace.sm)
            .frame(minWidth: OpSpace.hit, minHeight: OpSpace.hit)
            .background(configuration.isPressed ? OpTheme.surfaceHover : .clear, in: shape)
            .overlay(shape.strokeBorder(accent?.opacity(0.45) ?? OpTheme.hairlineStrong, lineWidth: pixel)
                .allowsHitTesting(false))
            .contentShape(Rectangle())
            .modifier(OpPressFeedback(pressed: configuration.isPressed))
    }
}

public struct OpGhostButtonStyle: ButtonStyle {
    private let tint: Color

    public init(tint: Color = OpTheme.inkSecondary) { self.tint = tint }

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(OpFont.label).foregroundStyle(tint)
            .padding(.horizontal, OpSpace.sm).padding(.vertical, OpSpace.xs)
            .frame(minWidth: OpSpace.hit, minHeight: OpSpace.hit)
            .background(configuration.isPressed ? OpTheme.subtleFill : .clear,
                        in: RoundedRectangle(cornerRadius: OpRadius.badge, style: .continuous))
            .contentShape(Rectangle())
            .modifier(OpPressFeedback(pressed: configuration.isPressed))
    }
}

// MARK: - Feedback

@MainActor
public enum Haptics {
    public static func selection() {
        #if canImport(UIKit)
        UISelectionFeedbackGenerator().selectionChanged()
        #endif
    }

    public static func tap() {
        #if canImport(UIKit)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        #endif
    }

    public static func firm() {
        #if canImport(UIKit)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        #endif
    }

    public static func success() {
        #if canImport(UIKit)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        #endif
    }

    public static func error() {
        #if canImport(UIKit)
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        #endif
    }
}
