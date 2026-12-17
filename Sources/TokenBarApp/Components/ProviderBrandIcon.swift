import SwiftUI
import TokenBarCore

struct ProviderBrandIcon: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    let provider: ProviderKind
    var size: CGFloat = 16

    var body: some View {
        let tint = provider.adaptiveRingColor(for: scheme)
        let highlight = tint.mix(with: .white, by: scheme == .dark ? 0.28 : 0.15)
        Group {
            switch provider {
            case .chatgpt:
                OpenAIKnotShape()
                    .stroke(
                        LinearGradient(
                            colors: [highlight, tint],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        style: StrokeStyle(lineWidth: max(1, size * 0.075), lineCap: .round, lineJoin: .round)
                    )
            case .antigravity:
                AntigravityArchShape()
                    .fill(
                        LinearGradient(
                            colors: [
                                tint.mix(with: .cyan, by: 0.5), tint,
                                ProviderKind.geminiWeb.adaptiveRingColor(for: scheme)
                            ],
                            startPoint: .bottomLeading,
                            endPoint: .topTrailing
                        )
                    )
            case .geminiWeb:
                GeminiSparkShape()
                    .fill(
                        LinearGradient(
                            colors: [
                                ProviderKind.antigravity.adaptiveRingColor(for: scheme),
                                tint, tint.mix(with: .pink, by: 0.45)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            case .geminiLocal:
                ZStack {
                    GeminiSparkShape()
                        .fill(
                            LinearGradient(
                                colors: [highlight, tint.mix(with: .blue, by: 0.5)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: size * 0.78, height: size * 0.78)
                        .offset(x: -size * 0.08, y: size * 0.06)
                    GeminiSparkShape()
                        .fill(tint)
                        .frame(width: size * 0.36, height: size * 0.36)
                        .offset(x: size * 0.28, y: -size * 0.26)
                }
            }
        }
        .frame(width: size, height: size)
        .contrast(contrast == .increased ? 1.45 : 1)
        .accessibilityHidden(true)
    }
}

struct ProviderBadge: View {
    @Environment(\.colorScheme) private var scheme
    let provider: ProviderKind
    var size: CGFloat = 42

    var body: some View {
        ProviderBrandIcon(provider: provider, size: size * 0.62)
            .frame(width: size, height: size)
            .background(provider.adaptiveRingColor(for: scheme).opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: size * 0.30, style: .continuous))
            .appleGlassCard(cornerRadius: size * 0.30)
            .accessibilityHidden(true)
    }
}

/// Crisp 6-petal geometric rosette inspired by OpenAI / ChatGPT mark.
private struct OpenAIKnotShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let cx = rect.midX
        let cy = rect.midY
        let r = min(rect.width, rect.height) * 0.44

        // Inner hexagon
        let innerR = r * 0.38
        for i in 0..<6 {
            let a0 = CGFloat(i) * (.pi / 3) - .pi / 6
            let a1 = a0 + .pi / 3
            let p0 = CGPoint(x: cx + cos(a0) * innerR, y: cy + sin(a0) * innerR)
            let p1 = CGPoint(x: cx + cos(a1) * innerR, y: cy + sin(a1) * innerR)
            path.move(to: p0)
            path.addLine(to: p1)

            // Outer interlocking petal loop radiating from each hex vertex
            let midAngle = a0 + .pi / 6
            let outerCenter = CGPoint(x: cx + cos(midAngle) * (r * 0.50), y: cy + sin(midAngle) * (r * 0.50))
            let petalRadius = r * 0.48
            path.addArc(
                center: outerCenter,
                radius: petalRadius,
                startAngle: Angle(radians: Double(midAngle - 1.12)),
                endAngle: Angle(radians: Double(midAngle + 1.12)),
                clockwise: false
            )
        }
        return path
    }
}

/// Iconic curved Antigravity "A" arch glyph.
private struct AntigravityArchShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let w = rect.width
        let h = rect.height

        // Outer arch rising gracefully to a smooth apex
        path.move(to: CGPoint(x: w * 0.14, y: h * 0.90))
        path.addCurve(
            to: CGPoint(x: w * 0.50, y: h * 0.08),
            control1: CGPoint(x: w * 0.24, y: h * 0.50),
            control2: CGPoint(x: w * 0.36, y: h * 0.08)
        )
        path.addCurve(
            to: CGPoint(x: w * 0.86, y: h * 0.90),
            control1: CGPoint(x: w * 0.64, y: h * 0.08),
            control2: CGPoint(x: w * 0.76, y: h * 0.50)
        )
        // Right foot inward curve
        path.addCurve(
            to: CGPoint(x: w * 0.68, y: h * 0.86),
            control1: CGPoint(x: w * 0.82, y: h * 0.93),
            control2: CGPoint(x: w * 0.74, y: h * 0.92)
        )
        // Inner arch cut-out
        path.addCurve(
            to: CGPoint(x: w * 0.50, y: h * 0.44),
            control1: CGPoint(x: w * 0.61, y: h * 0.64),
            control2: CGPoint(x: w * 0.56, y: h * 0.44)
        )
        path.addCurve(
            to: CGPoint(x: w * 0.32, y: h * 0.86),
            control1: CGPoint(x: w * 0.44, y: h * 0.44),
            control2: CGPoint(x: w * 0.39, y: h * 0.64)
        )
        // Left foot closure
        path.addCurve(
            to: CGPoint(x: w * 0.14, y: h * 0.90),
            control1: CGPoint(x: w * 0.26, y: h * 0.92),
            control2: CGPoint(x: w * 0.18, y: h * 0.93)
        )
        path.closeSubpath()
        return path
    }
}

/// Classic 4-pointed curved Gemini star.
private struct GeminiSparkShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let cx = rect.midX
        let cy = rect.midY
        let rx = rect.width * 0.48
        let ry = rect.height * 0.48
        let pull = 0.14

        path.move(to: CGPoint(x: cx, y: cy - ry))
        path.addQuadCurve(
            to: CGPoint(x: cx + rx, y: cy),
            control: CGPoint(x: cx + rx * pull, y: cy - ry * pull)
        )
        path.addQuadCurve(
            to: CGPoint(x: cx, y: cy + ry),
            control: CGPoint(x: cx + rx * pull, y: cy + ry * pull)
        )
        path.addQuadCurve(
            to: CGPoint(x: cx - rx, y: cy),
            control: CGPoint(x: cx - rx * pull, y: cy + ry * pull)
        )
        path.addQuadCurve(
            to: CGPoint(x: cx, y: cy - ry),
            control: CGPoint(x: cx - rx * pull, y: cy - ry * pull)
        )
        path.closeSubpath()
        return path
    }
}
