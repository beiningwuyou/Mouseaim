import SwiftUI

// Only the original mouse illustration and the sample wallpaper use fixed pigments.
public extension Color {
    init(hex: UInt32, opacity: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: opacity)
    }
}

/// Reading surfaces need a quiet, stable background. Only the floating
/// controls use refractive glass, so text and thumbnails remain unaltered.
extension View {
    func panelSurface(radius: CGFloat = 22) -> some View {
        modifier(PanelSurface(radius: radius))
    }

    func controlSurface<S: InsettableShape>(in shape: S) -> some View {
        modifier(ControlSurface(shape: shape))
    }
}

private struct PanelSurface: ViewModifier {
    let radius: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let increased = contrast == .increased
        content
            .background {
                if opaque || increased {
                    Color(nsColor: .windowBackgroundColor)
                } else {
                    ReadingBackdrop(radius: radius)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(.primary.opacity(increased ? 0.44 : 0.09), lineWidth: increased ? 1 : 0.5)
                    .allowsHitTesting(false)
            }
    }
}

/// A standalone NSPanel needs to sample windows outside the app. In an
/// embedded preview the wallpaper lives in the same window as the controls.
struct ReadingBackdrop: NSViewRepresentable {
    let radius: CGFloat

    final class Backdrop: NSVisualEffectView {
        var cornerRadius: CGFloat = 0
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            blendingMode = window is NSPanel ? .behindWindow : .withinWindow
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override var acceptsFirstResponder: Bool { false }
    }

    func makeNSView(context: Context) -> Backdrop {
        let effect = Backdrop()
        effect.material = .hudWindow
        effect.state = .active
        return effect
    }

    func updateNSView(_ effect: Backdrop, context: Context) {
        guard effect.cornerRadius != radius else { return }
        effect.cornerRadius = radius
        // AppKit applies the mask to the blur itself. Clipping SwiftUI's
        // foreground alone leaves square corners on behind-window material.
        let cap = ceil(radius * 1.6)
        let size = CGSize(width: 2 * cap + 2, height: 2 * cap + 2)
        let outline = RoundedRectangle(cornerRadius: radius, style: .continuous)
            .path(in: CGRect(origin: .zero, size: size)).cgPath
        let image = NSImage(size: size, flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.addPath(outline)
            context.fillPath()
            return true
        }
        image.capInsets = NSEdgeInsets(top: cap, left: cap, bottom: cap, right: cap)
        image.resizingMode = .stretch
        effect.maskImage = image
    }
}

private struct ControlSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast

    @ViewBuilder func body(content: Content) -> some View {
        if opaque || contrast == .increased {
            content
                .background(Color(nsColor: .windowBackgroundColor), in: shape)
                .overlay { shape.strokeBorder(.primary.opacity(0.4), lineWidth: 1).allowsHitTesting(false) }
        } else if #available(macOS 26, *) {
            // A single layer of system glass adapts to the content underneath.
            content.glassEffect(.regular, in: shape)
        } else {
            content
                .background(.thinMaterial, in: shape)
                .overlay { shape.strokeBorder(.primary.opacity(0.14), lineWidth: 0.5).allowsHitTesting(false) }
        }
    }
}

/// Share the focus ring across floating panels without changing the actual
/// text field or its keyboard handling.
extension View {
    func panelSearchField(focused: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return self
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(Color(nsColor: .textBackgroundColor).opacity(0.46), in: shape)
            .overlay {
                shape.strokeBorder(focused ? Color(nsColor: .keyboardFocusIndicatorColor) : Color.primary.opacity(0.13),
                                   lineWidth: focused ? 1.5 : 0.5).allowsHitTesting(false)
            }
    }

    func macMouseMaterial() -> some View {
        controlSurface(in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

/// Nonactivating palettes do not get a system toolbar's rollover treatment.
/// Leave the actual button in charge of keyboard and accessibility actions.
struct PaletteButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration)
    }

    private struct Face: View {
        let configuration: ButtonStyle.Configuration
        @State private var hovered = false
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            configuration.label
                .frame(minWidth: 28, minHeight: 28)
                .contentShape(Rectangle())
                .background {
                    if enabled {
                        Capsule().fill(.primary.opacity(configuration.isPressed ? 0.15 : (hovered ? 0.08 : 0)))
                    }
                }
                .opacity(enabled ? 1 : 0.4)
                .onHover { hovered = $0 }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: hovered)
        }
    }
}
