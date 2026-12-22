import AppKit
import QuartzCore

/// How the light under the closed notch looks, picked in Settings → Notch.
enum NotchLightStyle: String, CaseIterable {
    case off
    /// Soft pools of light, as if from behind the notch.
    case glow
    /// A thin line along the bottom edge whose colors melt into each other, over a faint glow.
    case line
    /// A small capsule for each agent.
    case pills

    var title: String {
        switch self {
        case .off: "Off"
        case .glow: "Glow"
        case .line: "Line"
        case .pills: "Pills"
        }
    }
}

/// One agent's part of the light under the notch.
struct NotchLightPart: Equatable {
    var id: String
    var state: AgentSession.State

    /// Two agents working and one that needs you, to show what a style looks like.
    static let sample = [
        NotchLightPart(id: "sample-1", state: .working),
        NotchLightPart(id: "sample-2", state: .waiting),
        NotchLightPart(id: "sample-3", state: .working),
    ]
}

/// Draws the light under the notch: a part for each agent, side by side. One that works breathes
/// slowly, one that needs you is larger and stays lit, as does one that's done. `NotchCanvasView` keeps it behind the black
/// shape and tells it where that is.
@MainActor
final class NotchLight {
    let root = CALayer()

    private var parts: [(part: NotchLightPart, layers: [CALayer])] = []
    private var style = NotchLightStyle.off
    private var isVisible = false

    /// The middle of the shape's bottom edge, the camera's lower end (the shape hides a little
    /// above it when closed), and the shape's width.
    private var midX: CGFloat = 0
    private var shapeEdge: CGFloat = 0
    private var cameraEdge: CGFloat = 0
    private var width: CGFloat = 0

    init() {
        root.opacity = 0
    }

    /// Shows `new` in `style`. With none it fades out as it was.
    func show(_ new: [NotchLightPart], style newStyle: NotchLightStyle, visible: Bool) {
        let visible = visible && newStyle != .off && !new.isEmpty
        if newStyle != .off, !new.isEmpty, newStyle != style || new != parts.map(\.part) {
            withoutActions {
                if newStyle != style {
                    parts.flatMap(\.layers).forEach { $0.removeFromSuperlayer() }
                    parts = []
                    style = newStyle
                }
                update(to: new)
            }
        }
        guard visible != isVisible else { return }
        isVisible = visible
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = root.presentation()?.opacity ?? root.opacity
        fade.toValue = visible ? 1 : 0
        fade.duration = visible ? 0.5 : 0.12
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        withoutActions { root.opacity = visible ? 1 : 0 }
        root.add(fade, forKey: "opacity")
    }

    /// Follows the shape, with the spring it moves with.
    func follow(midX: CGFloat, shapeEdge: CGFloat, cameraEdge: CGFloat, width: CGFloat, spring: NotchCanvasView.Spring?) {
        self.midX = midX
        self.shapeEdge = shapeEdge
        self.cameraEdge = cameraEdge
        self.width = width
        place(spring: spring)
    }

    private func update(to new: [NotchLightPart]) {
        let old = Dictionary(uniqueKeysWithValues: parts.map { ($0.part.id, $0) })
        var added: Set<String> = []
        parts = new.map { part in
            let known = old[part.id]
            let layers = known?.layers ?? makeLayers()
            if known == nil {
                layers.forEach(root.addSublayer)
                added.insert(part.id)
            }
            if known?.part.state != part.state {
                for layer in layers {
                    tint(layer, NSColor(part.state.color), animated: known != nil && isVisible)
                    breathe(layer, [.working, .background].contains(part.state) && !Motion.reduceMotion)
                }
            }
            return (part, layers)
        }
        for (id, gone) in old where !new.contains(where: { $0.id == id }) {
            gone.layers.forEach { $0.removeFromSuperlayer() }
        }
        place(spring: Motion.reduceMotion || !isVisible ? nil : Motion.wingsOut, jumping: added)
    }

    // MARK: Layout

    /// Each part's layers, from the middle of the shape's bottom edge. Those of a part in
    /// `jumping`, which is new, start in place.
    private func place(spring: NotchCanvasView.Spring?, jumping: Set<String> = []) {
        let frames = Self.frames(style: style, states: parts.map(\.part.state), width: width)
        for ((part, layers), frames) in zip(parts, frames) {
            let spring = jumping.contains(part.id) ? nil : spring
            for (layer, frame) in zip(layers, frames) {
                // Pools of light sit on the shape's edge, half behind it; the rest just under it.
                let edge = layer is PoolLayer ? shapeEdge : min(shapeEdge, cameraEdge)
                layer.move("bounds.size.width", to: frame.width, spring: spring)
                layer.move("bounds.size.height", to: frame.height, spring: spring)
                layer.move("position.x", to: midX + frame.midX, spring: spring)
                layer.move("position.y", to: edge + frame.midY, spring: spring)
            }
        }
    }

    /// Where the layers of each part go in a shape `width` wide, from the middle of its bottom
    /// edge, y up; in the order of `makeLayers`.
    static func frames(style: NotchLightStyle, states: [AgentSession.State], width: CGFloat) -> [[CGRect]] {
        func centered(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
            CGRect(x: x - width / 2, y: y - height / 2, width: width, height: height)
        }
        let count = CGFloat(states.count)
        switch style {
        case .off:
            return states.map { _ in [] }
        case .glow:
            let share = width / count
            return states.enumerated().map { index, state in
                let isWaiting = state == .waiting
                // Neighbors run into each other a little, as they fade toward their ends.
                let overlap: CGFloat = count == 1 ? 0 : isWaiting ? 18 : 6
                let x = (CGFloat(index) + 0.5) * share - width / 2
                return [centered(x, 0, share + overlap, isWaiting ? 28 : 22)]
            }
        case .line:
            // Each part fades out over the stretch where the next one fades in.
            let span = max(0, width - 2 * Line.inset)
            let share = span / (count - 1 + Line.reach)
            return states.enumerated().map { index, state in
                let x = (CGFloat(index) - (count - 1) / 2) * share
                let reach = share * Line.reach
                return [
                    centered(x, 0, reach, state == .waiting ? 18 : 14),
                    centered(x, -Line.thickness / 2, reach, Line.thickness),
                ]
            }
        case .pills:
            let widths: [CGFloat] = states.map { $0 == .waiting ? 26 : 12 }
            var x = -(widths.reduce(0, +) + Pill.spacing * (count - 1)) / 2
            return widths.map { width in
                defer { x += width + Pill.spacing }
                return [CGRect(x: x, y: -Pill.gap - Pill.height, width: width, height: Pill.height)]
            }
        }
    }

    private enum Line {
        static let thickness: CGFloat = 1.5
        /// Kept clear of the shape's rounded corners.
        static let inset: CGFloat = 8
        /// A part's width, fading ends included, in shares of the line.
        static let reach: CGFloat = 1.3
    }

    private enum Pill {
        static let height: CGFloat = 2.5
        static let spacing: CGFloat = 5
        static let gap: CGFloat = 2
    }

    // MARK: Layers

    /// A pool of light, strongest in the middle: a gradient, as a blur would cost more to draw.
    private final class PoolLayer: CAGradientLayer {
        var strength: CGFloat = 1

        static let falloff: [(at: Double, alpha: CGFloat)] = [
            (0, 1), (0.25, 0.9), (0.45, 0.62), (0.65, 0.3), (0.83, 0.08), (1, 0),
        ]
    }

    private func makeLayers() -> [CALayer] {
        switch style {
        case .off: []
        case .glow: [makePool(strength: 1)]
        case .line: [makePool(strength: 0.45), makeLine()]
        case .pills: [makePill()]
        }
    }

    private func makePool(strength: CGFloat) -> CALayer {
        let layer = PoolLayer()
        layer.strength = strength
        layer.type = .radial
        layer.startPoint = CGPoint(x: 0.5, y: 0.5)
        layer.endPoint = CGPoint(x: 1, y: 1)
        layer.locations = PoolLayer.falloff.map { NSNumber(value: $0.at) }
        return layer
    }

    private func makeLine() -> CALayer {
        let layer = CAGradientLayer()
        layer.startPoint = CGPoint(x: 0, y: 0.5)
        layer.endPoint = CGPoint(x: 1, y: 0.5)
        let fade = Double((Line.reach - 1) / Line.reach)
        layer.locations = [0, NSNumber(value: fade), NSNumber(value: 1 - fade), 1]
        return layer
    }

    private func makePill() -> CALayer {
        let layer = CALayer()
        layer.cornerRadius = Pill.height / 2
        layer.shadowOffset = .zero
        layer.shadowRadius = 3
        layer.shadowOpacity = 0.9
        return layer
    }

    private func tint(_ layer: CALayer, _ color: NSColor, animated: Bool) {
        func change(_ keyPath: String, to value: Any) {
            if animated {
                let change = CABasicAnimation(keyPath: keyPath)
                change.fromValue = (layer.presentation() ?? layer).value(forKeyPath: keyPath)
                change.toValue = value
                change.duration = 0.4
                layer.add(change, forKey: keyPath)
            }
            layer.setValue(value, forKeyPath: keyPath)
        }
        if let pool = layer as? PoolLayer {
            change("colors", to: PoolLayer.falloff.map { color.withAlphaComponent($0.alpha * pool.strength).cgColor })
        } else if layer is CAGradientLayer {
            let clear = color.withAlphaComponent(0).cgColor
            change("colors", to: [clear, color.cgColor, color.cgColor, clear])
        } else {
            change("backgroundColor", to: color.cgColor)
            change("shadowColor", to: color.cgColor)
        }
    }

    /// Slowly dims and brightens `layer`, in step with every other part. The window server plays
    /// it, ten small steps a second: nothing moves, so it looks the same as a smooth fade, which
    /// had it draw the notch again 30 times a second for as long as an agent works.
    private func breathe(_ layer: CALayer, _ on: Bool) {
        guard on else {
            layer.removeAnimation(forKey: "breathe")
            return
        }
        guard layer.animation(forKey: "breathe") == nil else { return }
        let period = 3.2, steps = 32
        let breath = CAKeyframeAnimation(keyPath: "opacity")
        breath.values = (0..<steps).map { 0.7 + 0.3 * cos(2 * .pi * Double($0) / Double(steps)) }
        breath.keyTimes = (0...steps).map { NSNumber(value: Double($0) / Double(steps)) }
        breath.calculationMode = .discrete
        breath.duration = period
        breath.repeatCount = .infinity
        breath.beginTime = (CACurrentMediaTime() / period).rounded(.down) * period
        layer.add(breath, forKey: "breathe")
    }

    private func withoutActions(_ changes: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        changes()
        CATransaction.commit()
    }
}
