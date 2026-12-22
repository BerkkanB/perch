import SwiftUI

/// The light's styles as small pictures of the notch, drawn and moving like the real one. Picking
/// one also shows it in the notch for a moment, whether or not an agent is working.
struct NotchLightPicker: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        ChoiceRow(choices: NotchLightStyle.allCases, selection: Binding(
            get: { app.prefs.notchLight },
            set: {
                app.prefs.notchLight = $0
                app.previewNotchLight()
            }
        ), title: \.title, perRow: 4) { style in
            ZStack(alignment: .top) {
                SampleDesktop()
                NotchPicture(style: style)
            }
        }
    }

    private struct NotchPicture: NSViewRepresentable {
        let style: NotchLightStyle

        func makeNSView(context: Context) -> NotchCanvasView {
            let view = NotchCanvasView(content: NSView())
            view.cameraHeight = 20
            view.setShape(width: 72, height: 20, topRadius: 0, bottomRadius: 7, spring: nil)
            return view
        }

        func updateNSView(_ view: NotchCanvasView, context: Context) {
            view.setLight(NotchLightPart.sample, style: style, visible: true)
        }
    }
}
