import SwiftUI
import TokenBarCore

struct ProviderBrandIcon: View {
    let provider: ProviderKind
    var size: CGFloat = 16

    var body: some View {
        Group {
            switch provider {
            case .chatgpt:
                OpenAIKnotShape()
                    .stroke(
                        LinearGradient(
                            colors: [Color(red: 0.25, green: 0.90, blue: 0.62), Color(red: 0.08, green: 0.72, blue: 0.48)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        style: StrokeStyle(lineWidth: max(1.2, size * 0.085), lineCap: .round, lineJoin: .round)
                    )
            case .antigravity:
                AntigravityArchShape()
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.34, green: 0.82, blue: 1.0),
                                Color(red: 0.44, green: 0.56, blue: 1.0),
                                Color(red: 0.74, green: 0.42, blue: 0.98)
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
                                Color(red: 0.45, green: 0.68, blue: 1.0),
                                Color(red: 0.56, green: 0.48, blue: 1.0),
                                Color(red: 0.86, green: 0.48, blue: 0.82)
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
                                colors: [Color(red: 0.28, green: 0.84, blue: 0.98), Color(red: 0.32, green: 0.54, blue: 1.0)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: size * 0.78, height: size * 0.78)
                        .offset(x: -size * 0.08, y: size * 0.06)
                    GeminiSparkShape()
                        .fill(Color(red: 0.55, green: 0.92, blue: 1.0))
                        .frame(width: size * 0.36, height: size * 0.36)
                        .offset(x: size * 0.28, y: -size * 0.26)
                }
            }
        }
        .frame(width: size, height: size)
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
