import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

public enum OpTheme {
    public static let canvas = Color(red: 9/255, green: 10/255, blue: 13/255)
    public static let surface = Color(red: 17/255, green: 19/255, blue: 25/255)
    public static let elevated = Color(red: 25/255, green: 28/255, blue: 36/255)
    public static let hairline = Color.white.opacity(0.08)
    public static let ink = Color(red: 244/255, green: 245/255, blue: 247/255)
    public static let muted = Color(red: 142/255, green: 149/255, blue: 166/255)
    public static let mint = Color(red: 54/255, green: 229/255, blue: 167/255)
    public static let amber = Color(red: 245/255, green: 176/255, blue: 65/255)
    public static let crimson = Color(red: 255/255, green: 92/255, blue: 108/255)
    public static let sky = Color(red: 96/255, green: 181/255, blue: 255/255)
}

public struct OpCardModifier: ViewModifier {
    var radius: CGFloat = 18
    var stroke: Color = OpTheme.hairline
    var fill: Color = OpTheme.surface

    public func body(content: Content) -> some View {
        content
            .background(fill, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(stroke, lineWidth: 1)
            )
    }
}

public extension View {
    func opCard(radius: CGFloat = 18, stroke: Color = OpTheme.hairline, fill: Color = OpTheme.surface) -> some View {
        modifier(OpCardModifier(radius: radius, stroke: stroke, fill: fill))
    }
}

@MainActor
public enum Haptics {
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
