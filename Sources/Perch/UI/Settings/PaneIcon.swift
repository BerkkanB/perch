import SwiftUI

/// A pane's icon in the sidebar: a small drawing on a softly lit tile. Every drawing fills about
/// the same part of its tile, so the column reads as one set.
struct PaneIcon: View {
    let tab: SettingsTab
    /// Whole steps up from the sidebar's size, for the top of a pane.
    var scale: CGFloat = 1

    private static let side: CGFloat = 22
    private static let shape = RoundedRectangle(cornerRadius: 5.5, style: .continuous)

    var body: some View {
        ZStack {
            tile
            drawing
        }
        .frame(width: Self.side, height: Self.side)
        .clipShape(Self.shape)
        // Light catches the top edge.
        .overlay {
            Self.shape.strokeBorder(
                LinearGradient(colors: [.white.opacity(0.32), .white.opacity(0.08)], startPoint: .top, endPoint: .bottom), lineWidth: 0.5
            )
        }
        .shadow(color: .black.opacity(0.2), radius: 0.7, y: 0.5)
        .scaleEffect(scale)
        .frame(width: Self.side * scale, height: Self.side * scale)
        .accessibilityHidden(true)
    }

    private static func color(_ hex: UInt32) -> Color {
        Color(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }

    private static func down(_ top: UInt32, _ bottom: UInt32) -> LinearGradient {
        LinearGradient(colors: [color(top), color(bottom)], startPoint: .top, endPoint: .bottom)
    }

    /// A white glyph, fading a little toward the bottom and lifted off the tile.
    private func glyph(_ name: String, size: CGFloat, weight: Font.Weight = .medium) -> some View {
        Image(systemName: name)
            .font(.system(size: size, weight: weight))
            .foregroundStyle(LinearGradient(colors: [.white, .white.opacity(0.8)], startPoint: .top, endPoint: .bottom))
            .shadow(color: .black.opacity(0.25), radius: 0.6, y: 0.5)
    }

    @ViewBuilder
    private var tile: some View {
        switch tab {
        case .agents, .data: Self.down(0x3B3E46, 0x17191D)
        case .general: Self.down(0xAEB4BE, 0x7F8693)
        case .notch: Self.down(0x8F97A8, 0x5E6576)
        case .standby: Self.down(0x161C42, 0x434C9C)
        case .stayAwake: PerchMark.orange
        case .shortcuts: Self.down(0x74777F, 0x4A4D54)
        case .permissions: Self.down(0x74B8F6, 0x3A78DE)
        }
    }

    @ViewBuilder
    private var drawing: some View {
        switch tab {
        case .agents:
            if let owl = AgentCharacter.portrait {
                Image(decorative: owl, scale: 1)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: AgentCharacter.size.width, height: AgentCharacter.size.height)
                    // The room over its head is empty.
                    .offset(y: -2)
            }

        case .general:
            glyph("gearshape", size: 13.5)

        case .notch:
            // The top of a screen, with an agent beside the camera.
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    Circle().fill(Palette.stayAwake).frame(width: 3.2, height: 3.2)
                    Spacer()
                    Capsule().fill(.white.opacity(0.85)).frame(width: 4.4, height: 1.6)
                }
                .padding(.horizontal, 2.8)
                .frame(width: 16, height: 7.5)
                .background(.black, in: UnevenRoundedRectangle(bottomLeadingRadius: 3, bottomTrailingRadius: 3, style: .continuous))
                Spacer()
            }

        case .standby:
            Image(systemName: "moon.fill")
                .font(.system(size: 11.5))
                .foregroundStyle(Self.down(0xFFF7DA, 0xF2CF84))
                .offset(x: -1, y: 0.8)
            Circle().fill(.white).frame(width: 1.9, height: 1.9).offset(x: 5.6, y: -5.2)
            Circle().fill(.white.opacity(0.85)).frame(width: 1.3, height: 1.3).offset(x: 7, y: 0.4)

        case .stayAwake:
            glyph("sun.max.fill", size: 13.5)

        case .shortcuts:
            glyph("command", size: 12)

        case .data:
            HStack(spacing: 1.4) {
                arrow("arrow.down", Self.down(0x83F0AB, 0x2BBB69)).offset(y: 1.2)
                arrow("arrow.up", Self.down(0x92D3FF, 0x3B86F2)).offset(y: -1.2)
            }

        case .permissions:
            glyph("checkmark.shield.fill", size: 13)
        }
    }

    private func arrow(_ name: String, _ fill: LinearGradient) -> some View {
        Image(systemName: name)
            .font(.system(size: 9.5, weight: .heavy))
            .foregroundStyle(fill)
    }
}
