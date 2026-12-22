import AppKit
import SwiftUI

/// How agents are drawn, picked in Settings → Agents.
enum AgentLook: String, CaseIterable {
    /// The pixel owls (see `AgentCharacter`).
    case owls
    /// A grid of loading dots while working, otherwise a plain dot in the state's color.
    case dots

    var title: String {
        switch self {
        case .owls: "Owls"
        case .dots: "Loading dots"
        }
    }
}

/// What a session, subagent or script is up to, at a glance, in the look you picked: its owl, or
/// the dot grid while it works and otherwise its mark in its state color (a pulsing dot beside
/// the camera, the sparkle on the card, a dot in a row).
struct AgentMark: View {
    enum Size {
        case notch, card, row
    }

    @Environment(AppModel.self) private var app
    let character: AgentCharacter
    let size: Size

    init(_ character: AgentCharacter, size: Size) {
        self.character = character
        self.size = size
    }

    var body: some View {
        switch app.prefs.agentLook {
        case .owls:
            CharacterView(character)
        case .dots:
            // In the lists as wide as an owl, so the text beside it stays lined up.
            AgentDots(character: character, size: size).frame(width: size == .notch ? nil : AgentCharacter.size.width)
        }
    }
}

/// The dots themselves, whatever look is picked: Settings shows them to choose from.
struct AgentDots: View {
    let character: AgentCharacter
    let size: AgentMark.Size

    var body: some View {
        switch character {
        case .worker:
            DotMatrix(tint: AgentSession.State.background.color, dot: 2.5, gap: 1.25)
        case .terminal:
            Image(systemName: "terminal")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Ink.secondary)
        case let .manager(state):
            Group {
                if state == .working {
                    DotMatrix(tint: state.color, dot: size == .card ? 4 : 2.5, gap: size == .card ? 2 : 1.25)
                } else {
                    switch size {
                    case .notch:
                        PulsingDot(tint: state.color, size: 6)
                    case .card:
                        Image(systemName: "sparkle")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(state.color)
                    case .row:
                        Circle()
                            .fill(state.color)
                            .frame(width: 8, height: 8)
                    }
                }
            }
            .transition(.opacity.combined(with: .scale(scale: 0.6)))
            .animation(.smooth(duration: 0.3), value: state == .working)
        }
    }
}

/// Soft dot that breathes, for "something is happening".
///
/// The pulse is a Core Animation layer animation, which the window server runs by itself.
/// A SwiftUI animation would wake the app every frame, and this dot can stay up for hours.
struct PulsingDot: NSViewRepresentable {
    var tint: Color
    var size: CGFloat = 7

    func makeNSView(context: Context) -> PulseDotView {
        PulseDotView()
    }

    func updateNSView(_ view: PulseDotView, context: Context) {
        view.configure(color: NSColor(tint), diameter: size)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: PulseDotView, context: Context) -> CGSize? {
        CGSize(width: size, height: size)
    }
}

final class PulseDotView: NSView {
    private let dot = CALayer()
    private let halo = CALayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        halo.opacity = 0
        layer?.addSublayer(halo)
        layer?.addSublayer(dot)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func configure(color: NSColor, diameter: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for circle in [dot, halo] {
            circle.backgroundColor = color.cgColor
            circle.bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
            circle.cornerRadius = diameter / 2
        }
        CATransaction.commit()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        dot.position = center
        halo.position = center
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        halo.removeAllAnimations()
        guard window != nil, !Motion.reduceMotion else { return }

        let grow = CABasicAnimation(keyPath: "transform.scale")
        grow.fromValue = 1
        grow.toValue = 2.6
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.6
        fade.toValue = 0
        for animation in [grow, fade] {
            animation.duration = 1.4
            animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        }
        let pulse = CAAnimationGroup()
        pulse.animations = [grow, fade]
        pulse.duration = 2.2
        pulse.repeatCount = .infinity
        halo.add(pulse, forKey: "pulse")
    }
}
