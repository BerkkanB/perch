import LocalAuthentication
import LocalAuthenticationEmbeddedUI
import SwiftUI

/// The system's Touch ID symbol. While it's in a window, its context listens to the sensor without
/// the usual dialog, so a touch is enough. StandBy keeps it invisible.
struct TouchIDView: NSViewRepresentable {
    let context: LAContext

    func makeNSView(context: Context) -> LAAuthenticationView {
        LAAuthenticationView(context: self.context, controlSize: .large)
    }

    func updateNSView(_ view: LAAuthenticationView, context: Context) {}
}
