import SwiftUI

/// The light's styles as small pictures of the notch, drawn and moving like the real one. Picking
/// one also shows it in the notch for a moment, whether or not an agent is working.
struct NotchLightPicker: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Light under the notch while agents work")
                Text("One for each agent: blue while it works, orange when it needs you.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                ForEach(NotchLightStyle.allCases, id: \.self) { style in
                    card(style)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func card(_ style: NotchLightStyle) -> some View {
        let isSelected = app.prefs.notchLight == style
        return Button {
            app.prefs.notchLight = style
            app.previewNotchLight()
        } label: {
            VStack(spacing: 5) {
                Thumbnail(style: style)
                    .frame(height: 46)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(isSelected ? Color.accentColor : Color.primary.opacity(0.12), lineWidth: isSelected ? 2 : 1)
                    }
                Text(style.title)
                    .font(.callout)
                    .foregroundStyle(isSelected ? .primary : .secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(style.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// The top of a screen, with a small notch lit in `style`.
    private struct Thumbnail: View {
        let style: NotchLightStyle

        var body: some View {
            ZStack(alignment: .top) {
                LinearGradient(colors: [Color(red: 0.17, green: 0.19, blue: 0.27), Color(red: 0.25, green: 0.23, blue: 0.34)], startPoint: .top, endPoint: .bottom)
                NotchPicture(style: style)
            }
        }
    }

    private struct NotchPicture: NSViewRepresentable {
        let style: NotchLightStyle

        func makeNSView(context: Context) -> NotchCanvasView {
            let view = NotchCanvasView(content: NSView())
            view.cameraHeight = 16
            view.setShape(width: 72, height: 16, topRadius: 0, bottomRadius: 6, spring: nil)
            return view
        }

        func updateNSView(_ view: NotchCanvasView, context: Context) {
            view.setLight(NotchLightPart.sample, style: style, visible: true)
        }
    }
}
