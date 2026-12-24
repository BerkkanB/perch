import SwiftUI

/// The displays to have the notch on, as small pictures of a monitor beside a MacBook. The pointer
/// goes back and forth between them in all three; the notch goes along or stays.
struct NotchScreenPicker: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var pointerIsOnMac = false
    /// A moment behind the pointer, like the real one.
    @State private var notchIsOnMac = false
    @State private var window = WindowReference()

    var body: some View {
        @Bindable var prefs = app.prefs
        let mainIsBuiltIn = NSScreen.screens.first?.isBuiltIn ?? true

        ChoiceRow(choices: NotchScreen.allCases, selection: $prefs.notchScreen, title: \.title) { choice in
            DisplaysPicture(
                pointerIsOnMac: pointerIsOnMac,
                notchIsOnMac: choice.isOnBuiltIn(followed: notchIsOnMac, mainIsBuiltIn: mainIsBuiltIn)
            )
        }
        .background(WindowReader(reference: window))
        .task {
            guard !reduceMotion else { return }
            while true {
                guard await pause(1.7) else { return }
                // Settings keeps its window, and this goes on, after it closes.
                guard window.isVisible else { continue }
                withAnimation(.easeInOut(duration: 0.7)) { pointerIsOnMac.toggle() }
                guard await pause(0.75) else { return }
                withAnimation(.spring(duration: 0.4, bounce: 0.2)) { notchIsOnMac = pointerIsOnMac }
            }
        }
    }

    /// Whether to go on after it.
    private func pause(_ seconds: Double) async -> Bool {
        try? await Task.sleep(for: .seconds(seconds))
        return !Task.isCancelled
    }
}

/// The window a view is in, to tell whether it's open.
@MainActor
private final class WindowReference {
    weak var view: NSView?
    var isVisible: Bool { view?.window?.isVisible ?? false }
}

private struct WindowReader: NSViewRepresentable {
    let reference: WindowReference

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        reference.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}

private struct DisplaysPicture: View {
    let pointerIsOnMac: Bool
    let notchIsOnMac: Bool

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            VStack(spacing: 0) {
                screen(width: 66, height: 40, camera: 0, hasNotch: !notchIsOnMac)
                Rectangle().fill(.gray).frame(width: 8, height: 5)
                Capsule().fill(.gray).frame(width: 24, height: 2)
            }
            VStack(spacing: 0) {
                screen(width: 42, height: 27, camera: 9, hasNotch: notchIsOnMac)
                Capsule().fill(.gray).frame(width: 52, height: 3)
            }
        }
        .overlay(alignment: .bottomLeading) {
            Image(systemName: "cursorarrow")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white)
                .shadow(color: .black, radius: 0.8)
                .offset(x: pointerIsOnMac ? 96 : 30, y: pointerIsOnMac ? -7 : -15)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.primary.opacity(0.08))
        .accessibilityHidden(true)
    }

    /// `camera` is the width of the notch the display has of its own.
    private func screen(width: CGFloat, height: CGFloat, camera: CGFloat, hasNotch: Bool) -> some View {
        SampleDesktop()
            .overlay(alignment: .top) {
                HStack {
                    Circle().fill(.blue).frame(width: 3, height: 3)
                    Spacer(minLength: 0)
                    Capsule().fill(.white.opacity(0.7)).frame(width: 6, height: 2)
                }
                .padding(.horizontal, 4)
                .opacity(hasNotch ? 1 : 0)
                .frame(width: hasNotch ? 30 : camera, height: hasNotch ? 7 : camera > 0 ? 4 : 0)
                .background(.black)
                .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 3, bottomTrailingRadius: 3))
            }
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: 3))
            .padding(1.5)
            .background(.gray, in: RoundedRectangle(cornerRadius: 4.5))
    }
}
