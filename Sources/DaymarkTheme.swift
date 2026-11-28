import SwiftUI

enum DaymarkTheme {
    static let canvas = Color(red: 0.041, green: 0.046, blue: 0.058)
    static let rail = Color(red: 0.061, green: 0.066, blue: 0.081)
    static let surface = Color(red: 0.080, green: 0.087, blue: 0.109)
    static let inset = Color(red: 0.056, green: 0.063, blue: 0.083)
    static let line = Color(red: 0.158, green: 0.171, blue: 0.209)
    static let ink = Color(red: 0.963, green: 0.969, blue: 0.987)
    static let muted = Color(red: 0.673, green: 0.710, blue: 0.782)
    static let accent = Color(red: 0.458, green: 0.929, blue: 0.729)
    static let sleep = Color(red: 0.632, green: 0.773, blue: 1.0)
    static let amber = Color(red: 0.943, green: 0.787, blue: 0.548)
    static let warm = Color(red: 0.943, green: 0.659, blue: 0.570)

    static let panelRadius: CGFloat = 15
    static let controlRadius: CGFloat = 9
    static let panelInset: CGFloat = 17

    static func panelBackground(tint: Color? = nil) -> some View {
        let shape = RoundedRectangle(cornerRadius: panelRadius)
        return shape.fill(surface)
            .overlay {
                if let tint {
                    shape.fill(LinearGradient(colors: [tint.opacity(0.24), tint.opacity(0.045)],
                                              startPoint: .topTrailing, endPoint: .bottomLeading))
                }
            }
            .overlay { shape.strokeBorder(tint?.opacity(0.33) ?? line, lineWidth: 1) }
            .allowsHitTesting(false)
    }
}

struct DaymarkFeedback: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Feedback(label: configuration.label, pressed: configuration.isPressed)
    }

    private struct Feedback<Label: View>: View {
        let label: Label
        let pressed: Bool
        @State private var hovering = false
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            label
                .overlay {
                    if pressed || hovering {
                        RoundedRectangle(cornerRadius: DaymarkTheme.controlRadius)
                            .fill(.white.opacity(pressed ? 0.10 : 0.055))
                            .allowsHitTesting(false)
                    }
                }
                .offset(y: reduceMotion ? 0 : pressed ? 1 : hovering ? -1 : 0)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: pressed)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovering)
                #if os(macOS)
                .onHover { hovering = $0 }
                #endif
        }
    }
}
