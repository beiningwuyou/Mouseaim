import MacMouseCore
import SwiftUI

/// Layout and hit zones are in the same 220 × 330 coordinate space as the mouse drawing.
struct HarpeAceDiagramView: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityDifferentiateWithoutColor) private var distinguish
    @Environment(\.colorSchemeContrast) private var contrast
    @Binding var selectedButton: MouseButtonID
    @State private var hovered: MouseButtonID?
    @FocusState private var focusedButton: MouseButtonID?

    private struct Target: Identifiable {
        let id: MouseButtonID
        let anchor: CGPoint
        let hit: CGRect
        let row: CGFloat

        var trailing: Bool { id == .middle || id == .right }
    }

    private let targets: [Target] = [
        Target(id: .left, anchor: .init(x: 70, y: 60), hit: .init(x: 35, y: 9, width: 75, height: 121), row: 54),
        Target(id: .right, anchor: .init(x: 150, y: 60), hit: .init(x: 110, y: 9, width: 75, height: 121), row: 54),
        Target(id: .middle, anchor: .init(x: 110, y: 77), hit: .init(x: 95, y: 47, width: 30, height: 60), row: 143),
        Target(id: .front, anchor: .init(x: 33, y: 127), hit: .init(x: 19, y: 104, width: 25, height: 46), row: 118),
        Target(id: .back, anchor: .init(x: 34, y: 172), hit: .init(x: 19, y: 150, width: 25, height: 46), row: 192)
    ]

    var body: some View {
        GeometryReader { geo in
            let scale = max(0, min(1.21, geo.size.height / 330, (geo.size.width - 142) / 158))
            let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let origin = CGPoint(x: center.x - scale * 110, y: center.y - scale * 165)
            let focus = hovered ?? selectedButton

            ZStack {
                HarpeAceVectorBody(selectedButton: focus)
                    .frame(width: 220 * scale, height: 330 * scale)
                    .shadow(color: .black.opacity(scheme == .dark ? 0.21 : 0.095), radius: 3, y: 3)
                    .shadow(color: .black.opacity(scheme == .dark ? 0.19 : 0.09), radius: 13, y: 9)
                    .accessibilityHidden(true)
                    .position(center)

                ForEach(targets) { target in
                    let hit = target.hit
                    Color.clear
                        .frame(width: hit.width * scale, height: hit.height * scale)
                        .contentShape(Rectangle())
                        .onTapGesture { selectedButton = target.id }
                        .onHover { hover($0, over: target.id) }
                        .accessibilityHidden(true)
                        .position(x: origin.x + hit.midX * scale, y: origin.y + hit.midY * scale)
                }

                ForEach(targets) { target in
                    let isSelected = target.id == selectedButton
                    let anchor = CGPoint(x: origin.x + target.anchor.x * scale, y: origin.y + target.anchor.y * scale)
                    let row = origin.y + target.row * scale
                    let edge = target.trailing ? geo.size.width - 61 : 61
                    let emphasis = isSelected || hovered == target.id
                    let color = emphasis ? Color.accentColor : Color(nsColor: .systemGray).opacity(contrast == .increased ? 1 : 0.54)
                    let lineWidth = contrast == .increased ? 1.6 : (emphasis ? 1.1 : 0.8)

                    Path { path in
                        path.move(to: .init(x: edge, y: row))
                        // Leave the wheel vertically, keeping the leader off the keycaps.
                        if target.id == .middle {
                            let bend = min(12, 12 * scale)
                            path.addLine(to: .init(x: anchor.x + bend, y: row))
                            path.addQuadCurve(to: .init(x: anchor.x, y: row - bend),
                                              control: .init(x: anchor.x, y: row))
                        } else if target.id == .back || target.id == .front {
                            path.addCurve(to: anchor, control1: .init(x: edge + (anchor.x - edge) * 0.65, y: row),
                                          control2: .init(x: edge + (anchor.x - edge) * 0.4, y: anchor.y))
                        }
                        path.addLine(to: anchor)
                    }
                    .stroke(color, style: .init(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
                    .allowsHitTesting(false)
                    Circle()
                        .fill(emphasis ? Color.accentColor : Color(nsColor: .systemGray))
                        .stroke(.white, lineWidth: emphasis ? 1.8 : 1)
                        .frame(width: 6, height: 6)
                        .scaleEffect(emphasis ? 1.13 : 0.85)
                        .position(anchor)
                        .allowsHitTesting(false)

                    Button { selectedButton = target.id } label: {
                        HStack(spacing: 3) {
                            if isSelected && (distinguish || contrast == .increased) {
                                Image(systemName: "checkmark").font(.caption.bold())
                            }
                            Text(target.id.title).font(.body.weight(emphasis ? .semibold : .regular))
                        }
                        .foregroundStyle(emphasis && contrast != .increased ? Color.accentColor : Color.primary)
                        .frame(width: 60, height: 28)
                        .background {
                            Capsule().fill(Color.accentColor.opacity(hovered == target.id ? 0.13 : 0))
                        }
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .focused($focusedButton, equals: target.id)
                    .focusEffectDisabled()
                    .overlay {
                        if focusedButton == target.id {
                            Capsule().strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 3)
                                .padding(-3).allowsHitTesting(false)
                        }
                    }
                    .onHover { hover($0, over: target.id) }
                    .accessibilityLabel("\(target.id.title)，按键 \(target.id.hidNumber)")
                    .accessibilityHint("查看按键手势和设置")
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .help("查看\(target.id.title)")
                    .position(x: target.trailing ? geo.size.width - 31 : 31, y: row)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovered)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: selectedButton)
        }
    }

    private func hover(_ inside: Bool, over id: MouseButtonID) {
        if inside { hovered = id }
        else if hovered == id { hovered = nil }
    }
}

/// Pure SwiftUI Canvas vector drawing of ROG Harpe Ace Aim Lab Edition (220 x 330 viewBox).
struct HarpeAceVectorBody: View {
    let selectedButton: MouseButtonID

    private struct FinishColors {
        let rim: Color
        let edge: Color
        let cap1: Color
        let cap2: Color
        let cap3: Color
        let heel1: Color
        let heel2: Color
        let heel3: Color
        let mark: Color
        let seam: Color
    }

    private var palette: FinishColors {
        return FinishColors(
            rim: Color(hex: 0xCACACE),
            edge: Color(hex: 0xFFFFFF),
            cap1: Color(hex: 0xFFFFFF),
            cap2: Color(hex: 0xF8F8FA),
            cap3: Color(hex: 0xE0E1E4),
            heel1: Color(hex: 0xFCFCFD),
            heel2: Color(hex: 0xF5F6F7),
            heel3: Color(hex: 0xECEDEF),
            mark: Color(hex: 0xC0C4CA),
            seam: Color(hex: 0xACB1B8)
            )
    }

    var body: some View {
        Canvas { context, size in
            let sx = size.width / 220.0
            let sy = size.height / 330.0
            let transform = CGAffineTransform(scaleX: sx, y: sy)

            func scaled(_ path: Path) -> Path {
                path.applying(transform)
            }

            let accent = NSColor.controlAccentColor
            let highlightGradient = Gradient(colors: [
                Color(nsColor: accent.blended(withFraction: 0.55, of: .white) ?? accent),
                .accentColor,
                Color(nsColor: accent.blended(withFraction: 0.12, of: .black) ?? accent)
            ])

            // 1. Main body silhouette (#ha-body)
            let bodyPath = scaled(Self.bodyPath())
            let shellGradient = Gradient(stops: [
                .init(color: palette.heel1, location: 0.0),
                .init(color: palette.heel2, location: 0.42),
                .init(color: palette.heel3, location: 0.76),
                .init(color: palette.heel2, location: 0.95),
                .init(color: palette.rim, location: 1.0)
            ])
            context.fill(
                bodyPath,
                with: .radialGradient(
                    shellGradient,
                    center: CGPoint(x: 96 * sx, y: 172 * sy),
                    startRadius: 8 * sx,
                    endRadius: 149 * sy
                )
            )

            // Side lighting sheen
            let edgeGradient = Gradient(stops: [
                .init(color: .black.opacity(0.23), location: 0),
                .init(color: .black.opacity(0.06), location: 0.055),
                .init(color: .white.opacity(0.42), location: 0.13),
                .init(color: .clear, location: 0.35),
                .init(color: .clear, location: 0.62),
                .init(color: .black.opacity(0.045), location: 0.83),
                .init(color: .black.opacity(0.16), location: 0.97),
                .init(color: .white.opacity(0.4), location: 1)
            ])
            context.fill(
                bodyPath,
                with: .linearGradient(
                    edgeGradient,
                    startPoint: CGPoint(x: 30 * sx, y: 165 * sy),
                    endPoint: CGPoint(x: 190 * sx, y: 165 * sy)
                )
            )
            context.stroke(bodyPath, with: .color(palette.rim), lineWidth: 0.8)

            // Center strip & scroll well
            let midStrip = scaled(Self.centerStripPath())
            context.fill(
                midStrip,
                with: .linearGradient(
                    Gradient(colors: [palette.cap3, palette.cap2, palette.rim]),
                    startPoint: CGPoint(x: 110 * sx, y: 7 * sy),
                    endPoint: CGPoint(x: 110 * sx, y: 125 * sy)
                )
            )
            context.stroke(midStrip, with: .color(palette.seam), lineWidth: 1.0)

            let well = scaled(Self.scrollWellPath())
            context.fill(well, with: .color(Color(hex: 0x36434C)))

            var centerSeam = Path()
            centerSeam.move(to: CGPoint(x: 110, y: 101))
            centerSeam.addLine(to: CGPoint(x: 110, y: 124))
            context.stroke(scaled(centerSeam), with: .color(palette.seam), lineWidth: 1.7 * sx)

            // Subtle side contour highlights
            var upperContours = Path()
            upperContours.move(to: CGPoint(x: 37, y: 37))
            upperContours.addQuadCurve(to: CGPoint(x: 41, y: 119), control: CGPoint(x: 32, y: 62))
            upperContours.move(to: CGPoint(x: 183, y: 37))
            upperContours.addQuadCurve(to: CGPoint(x: 179, y: 119), control: CGPoint(x: 188, y: 62))
            context.stroke(scaled(upperContours), with: .color(palette.edge.opacity(0.35)), lineWidth: 1.0)

            // ROG Heel Emblem
            let emblem = scaled(Self.rogMarkPath())
            context.fill(emblem, with: .linearGradient(Gradient(colors: [palette.rim, palette.mark]),
                                                        startPoint: .init(x: 88 * sx, y: 257 * sy),
                                                        endPoint: .init(x: 117 * sx, y: 300 * sy)))

            // 2. Left & Right button caps
            let leftCap = scaled(Self.leftCapPath())
            let rightCap = scaled(Self.rightCapPath())
            let capGradient = Gradient(stops: [
                .init(color: palette.cap1, location: 0.0),
                .init(color: palette.cap2, location: 0.62),
                .init(color: palette.cap3, location: 1.0)
            ])

            for (cap, id, x) in [(leftCap, MouseButtonID.left, 89.0), (rightCap, .right, 131.0)] {
                let light = CGPoint(x: x * sx, y: 85 * sy)
                let selected = selectedButton == id
                context.fill(cap, with: .radialGradient(capGradient, center: light, startRadius: 6 * sx, endRadius: 100 * sx))
                if selected {
                    // A translucent wash preserves the white finish and the sculpted bevel.
                    let wash = Gradient(colors: [Color.accentColor.opacity(0.11), Color.accentColor.opacity(0.25)])
                    context.fill(cap, with: .radialGradient(wash, center: light, startRadius: 0, endRadius: 94 * sx))
                }
                context.stroke(cap, with: .color(selected ? .accentColor : palette.seam.opacity(0.78)),
                               lineWidth: selected ? 1.2 : 0.75)
            }

            // Cap bevel highlights
            var bevel = Path()
            bevel.move(to: CGPoint(x: 49, y: 137))
            bevel.addQuadCurve(to: CGPoint(x: 110, y: 126), control: CGPoint(x: 98, y: 126))
            bevel.addQuadCurve(to: CGPoint(x: 171, y: 137), control: CGPoint(x: 122, y: 126))
            context.stroke(scaled(bevel), with: .color(palette.edge.opacity(0.45)), lineWidth: 1.0)

            // 3. Scroll Wheel (Middle Button)
            let wheelRect = CGRect(x: 101 * sx, y: 55 * sy, width: 18 * sx, height: 44 * sy)
            let wheelPath = Path(roundedRect: wheelRect, cornerRadius: 5 * sx)
            if selectedButton == .middle {
                context.fill(wheelPath, with: .linearGradient(highlightGradient, startPoint: wheelRect.origin, endPoint: CGPoint(x: wheelRect.maxX, y: wheelRect.maxY)))
                context.stroke(wheelPath, with: .color(Color(hex: 0xA3DFFF)), lineWidth: 1.2)
            } else {
                let wheelGrad = Gradient(stops: [
                    .init(color: Color(hex: 0x7395A4), location: 0.0),
                    .init(color: Color(hex: 0xB5D5DE), location: 0.18),
                    .init(color: Color(hex: 0xE1F4F7), location: 0.48),
                    .init(color: Color(hex: 0xC3DDE6), location: 0.64),
                    .init(color: Color(hex: 0x7B9BA9), location: 1.0)
                ])
                context.fill(wheelPath, with: .linearGradient(wheelGrad, startPoint: CGPoint(x: wheelRect.midX, y: wheelRect.minY), endPoint: CGPoint(x: wheelRect.midX, y: wheelRect.maxY)))
                context.stroke(wheelPath, with: .color(Color(hex: 0x475F70)), lineWidth: 1.0)
            }

            // Wheel tread notches
            var tread = Path()
            for row in 0..<8 {
                let ty = 60.0 + Double(row) * 4.7
                tread.move(to: CGPoint(x: 105, y: ty))
                tread.addLine(to: CGPoint(x: 115, y: ty + 1.5))
            }
            context.stroke(scaled(tread), with: .color(.white.opacity(0.35)), lineWidth: 1.0)

            var wheelGlow = Path()
            wheelGlow.move(to: CGPoint(x: 103, y: 58))
            wheelGlow.addLine(to: CGPoint(x: 103, y: 95))
            wheelGlow.move(to: CGPoint(x: 117, y: 58))
            wheelGlow.addLine(to: CGPoint(x: 117, y: 95))
            context.stroke(scaled(wheelGlow), with: .color(Color(hex: 0xDBFFFF).opacity(0.75)), lineWidth: 1.1)

            // 4. Front & back left side rails use the system accent when selected.
            let railGrad = Gradient(stops: [
                .init(color: Color(hex: 0x859EAD), location: 0.0),
                .init(color: Color(hex: 0xC1DBE4), location: 0.28),
                .init(color: Color(hex: 0xA4BFCC), location: 0.65),
                .init(color: Color(hex: 0x78929F), location: 1.0)
            ])

            let frontRail = scaled(Self.frontRailPath())
            if selectedButton == .front {
                context.fill(frontRail, with: .linearGradient(highlightGradient, startPoint: CGPoint(x: 28 * sx, y: 106 * sy), endPoint: CGPoint(x: 38 * sx, y: 149 * sy)))
                context.stroke(frontRail, with: .color(Color(hex: 0xB9E5FF)), lineWidth: 1.1)
            } else {
                context.fill(frontRail, with: .linearGradient(railGrad, startPoint: CGPoint(x: 28 * sx, y: 106 * sy), endPoint: CGPoint(x: 38 * sx, y: 149 * sy)))
                context.stroke(frontRail, with: .color(Color(hex: 0x7995A0)), lineWidth: 0.7)
            }

            let backRail = scaled(Self.backRailPath())
            if selectedButton == .back {
                context.fill(backRail, with: .linearGradient(highlightGradient, startPoint: CGPoint(x: 28 * sx, y: 151 * sy), endPoint: CGPoint(x: 38 * sx, y: 192 * sy)))
                context.stroke(backRail, with: .color(Color(hex: 0xB9E5FF)), lineWidth: 1.1)
            } else {
                context.fill(backRail, with: .linearGradient(railGrad, startPoint: CGPoint(x: 28 * sx, y: 151 * sy), endPoint: CGPoint(x: 38 * sx, y: 192 * sy)))
                context.stroke(backRail, with: .color(Color(hex: 0x7995A0)), lineWidth: 0.7)
            }
        }
    }

    private static func bodyPath() -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 110, y: 7))
        p.addCurve(to: CGPoint(x: 187, y: 40), control1: CGPoint(x: 143, y: 7), control2: CGPoint(x: 184, y: 14))
        p.addCurve(to: CGPoint(x: 184, y: 174), control1: CGPoint(x: 188, y: 56), control2: CGPoint(x: 182, y: 127))
        p.addCurve(to: CGPoint(x: 189, y: 248), control1: CGPoint(x: 184, y: 200), control2: CGPoint(x: 190, y: 226))
        p.addCurve(to: CGPoint(x: 110, y: 324), control1: CGPoint(x: 188, y: 281), control2: CGPoint(x: 159, y: 324))
        p.addCurve(to: CGPoint(x: 31, y: 248), control1: CGPoint(x: 61, y: 324), control2: CGPoint(x: 32, y: 281))
        p.addCurve(to: CGPoint(x: 36, y: 174), control1: CGPoint(x: 30, y: 226), control2: CGPoint(x: 36, y: 200))
        p.addCurve(to: CGPoint(x: 33, y: 40), control1: CGPoint(x: 38, y: 127), control2: CGPoint(x: 32, y: 56))
        p.addCurve(to: CGPoint(x: 110, y: 7), control1: CGPoint(x: 36, y: 14), control2: CGPoint(x: 77, y: 7))
        p.closeSubpath()
        return p
    }

    private static func centerStripPath() -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 99, y: 7))
        p.addLine(to: CGPoint(x: 121, y: 7))
        p.addLine(to: CGPoint(x: 122, y: 125))
        p.addLine(to: CGPoint(x: 98, y: 125))
        p.closeSubpath()
        return p
    }

    private static func scrollWellPath() -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 99, y: 53))
        p.addQuadCurve(to: CGPoint(x: 110, y: 48), control: CGPoint(x: 99, y: 48))
        p.addQuadCurve(to: CGPoint(x: 121, y: 53), control: CGPoint(x: 121, y: 48))
        p.addLine(to: CGPoint(x: 121, y: 96))
        p.addQuadCurve(to: CGPoint(x: 115, y: 102), control: CGPoint(x: 121, y: 102))
        p.addLine(to: CGPoint(x: 105, y: 102))
        p.addQuadCurve(to: CGPoint(x: 99, y: 96), control: CGPoint(x: 99, y: 102))
        p.closeSubpath()
        return p
    }

    private static func leftCapPath() -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 98.7, y: 5))
        p.addCurve(to: CGPoint(x: 41, y: 23), control1: CGPoint(x: 75, y: 6), control2: CGPoint(x: 49, y: 13))
        p.addCurve(to: CGPoint(x: 37, y: 48), control1: CGPoint(x: 36, y: 29), control2: CGPoint(x: 36, y: 35))
        p.addLine(to: CGPoint(x: 43.5, y: 130))
        p.addQuadCurve(to: CGPoint(x: 50, y: 135), control: CGPoint(x: 44, y: 136))
        p.addLine(to: CGPoint(x: 99, y: 125))
        p.addLine(to: CGPoint(x: 109, y: 124))
        p.addLine(to: CGPoint(x: 109, y: 102))
        p.addQuadCurve(to: CGPoint(x: 99, y: 97), control: CGPoint(x: 99, y: 102))
        p.closeSubpath()
        return p
    }

    private static func rightCapPath() -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 121.3, y: 5))
        p.addCurve(to: CGPoint(x: 179, y: 23), control1: CGPoint(x: 145, y: 6), control2: CGPoint(x: 171, y: 13))
        p.addCurve(to: CGPoint(x: 183, y: 48), control1: CGPoint(x: 184, y: 29), control2: CGPoint(x: 184, y: 35))
        p.addLine(to: CGPoint(x: 176.5, y: 130))
        p.addQuadCurve(to: CGPoint(x: 170, y: 135), control: CGPoint(x: 176, y: 136))
        p.addLine(to: CGPoint(x: 121, y: 125))
        p.addLine(to: CGPoint(x: 111, y: 124))
        p.addLine(to: CGPoint(x: 111, y: 102))
        p.addQuadCurve(to: CGPoint(x: 121, y: 97), control: CGPoint(x: 121, y: 102))
        p.closeSubpath()
        return p
    }

    private static func frontRailPath() -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 35, y: 106))
        p.addQuadCurve(to: CGPoint(x: 30, y: 111), control: CGPoint(x: 30, y: 106))
        p.addLine(to: CGPoint(x: 30.5, y: 143))
        p.addQuadCurve(to: CGPoint(x: 36.5, y: 149), control: CGPoint(x: 31, y: 148))
        p.closeSubpath()
        return p
    }

    private static func backRailPath() -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 36.5, y: 151))
        p.addQuadCurve(to: CGPoint(x: 30.5, y: 158), control: CGPoint(x: 31, y: 151))
        p.addLine(to: CGPoint(x: 30, y: 184))
        p.addQuadCurve(to: CGPoint(x: 37, y: 192), control: CGPoint(x: 30, y: 190))
        p.closeSubpath()
        return p
    }

    private static func rogMarkPath() -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 75, y: 275))
        p.addLine(to: CGPoint(x: 94, y: 284))
        p.addQuadCurve(to: CGPoint(x: 139, y: 262), control: CGPoint(x: 115, y: 266))
        p.addQuadCurve(to: CGPoint(x: 98, y: 285), control: CGPoint(x: 122, y: 269))
        p.addLine(to: CGPoint(x: 102, y: 294))
        p.addLine(to: CGPoint(x: 91, y: 287))
        p.addLine(to: CGPoint(x: 85, y: 280))
        p.addLine(to: CGPoint(x: 90, y: 287))
        p.addQuadCurve(to: CGPoint(x: 75, y: 275), control: CGPoint(x: 79, y: 283))
        p.closeSubpath()

        p.move(to: CGPoint(x: 100, y: 286))
        p.addQuadCurve(to: CGPoint(x: 142, y: 266), control: CGPoint(x: 121, y: 272))
        p.addLine(to: CGPoint(x: 137, y: 271))
        p.addLine(to: CGPoint(x: 108, y: 286))
        p.addQuadCurve(to: CGPoint(x: 123, y: 286), control: CGPoint(x: 116, y: 290))
        p.addLine(to: CGPoint(x: 130, y: 280))
        p.addLine(to: CGPoint(x: 117, y: 284))
        p.addLine(to: CGPoint(x: 136, y: 274))
        p.addQuadCurve(to: CGPoint(x: 122, y: 292), control: CGPoint(x: 130, y: 287))
        p.addQuadCurve(to: CGPoint(x: 100, y: 286), control: CGPoint(x: 112, y: 294))
        p.closeSubpath()
        return p
    }
}
