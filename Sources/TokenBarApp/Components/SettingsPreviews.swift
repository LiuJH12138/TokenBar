import SwiftUI
import TokenBarCore

struct PreviewChoice<Label: View>: View {
    @Environment(\.colorSchemeContrast) private var contrast
    let title: String
    let selected: Bool
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let tint = contrast == .increased ? Color.primary : .accentColor
        Button(action: action) {
            label()
                .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                .background(shape.fill(selected ? Color.accentColor.opacity(0.075) : Color.primary.opacity(0.025)))
                .overlay {
                    shape.strokeBorder(selected ? tint : .primary.opacity(0.14), lineWidth: selected ? 1.6 : 0.5)
                }
        }
        .buttonStyle(.glassSurface)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct DesktopPreview: View {
    let edge: HUDDockEdge

    var body: some View {
        let display = RoundedRectangle(cornerRadius: 5, style: .continuous)
        ZStack {
            LinearGradient(colors: [.indigo, .blue.opacity(0.76), .mint], startPoint: .topLeading, endPoint: .bottomTrailing)
                .overlay {
                    Ellipse().fill(.white.opacity(0.15))
                        .frame(width: 82, height: 42)
                        .rotationEffect(.degrees(-26))
                        .offset(x: 6, y: 17)
                }
            VStack(spacing: 0) {
                Rectangle().fill(.white.opacity(0.4)).frame(height: 3)
                Spacer()
                Capsule().fill(.white.opacity(0.58)).frame(width: 23, height: 2).padding(.bottom, 2)
            }
            VStack(spacing: 1.5) {
                ForEach([ProviderKind.chatgpt, .antigravity, .geminiWeb]) { kind in
                    Circle().stroke(kind.adaptiveRingColor(for: .light), lineWidth: 1)
                        .frame(width: 5, height: 5)
                }
            }
            .padding(2)
            .background(.white.opacity(0.92), in: Capsule())
            .shadow(color: .white.opacity(0.70), radius: 2)
            .frame(maxWidth: .infinity, alignment: edge == .left ? .leading : .trailing)
            .padding(.horizontal, 3)
        }
        .frame(width: 65, height: 40)
        .clipShape(display)
        .overlay(display.strokeBorder(.black.opacity(0.25), lineWidth: 0.75))
        .accessibilityHidden(true)
    }
}

struct MenuStylePreview: View {
    @Environment(\.colorScheme) private var scheme
    let style: MenuBarDisplayStyle

    var body: some View {
        HStack(spacing: 5) {
            if style == .iconOnly {
                Image(systemName: "gauge.with.dots.needle.67percent")
                    .font(.system(size: 13, weight: .medium))
            } else {
                VStack(spacing: 2) {
                    bar(.chatgpt, fraction: 0.88)
                    bar(.antigravity, fraction: 0.62)
                    bar(.geminiWeb, fraction: 1)
                }
                if style == .barsAndPercent {
                    Text("88·62·100")
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                }
            }
        }
        .frame(width: 98, height: 22)
        .background(Color.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 6))
        .accessibilityHidden(true)
    }

    private func bar(_ kind: ProviderKind, fraction: CGFloat) -> some View {
        Capsule().fill(.primary.opacity(0.13))
            .frame(width: 20, height: 2.5)
            .overlay(alignment: .leading) {
                Capsule().fill(kind.adaptiveRingColor(for: scheme)).frame(width: 20 * fraction)
            }
    }
}
