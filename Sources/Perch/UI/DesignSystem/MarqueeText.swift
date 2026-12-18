import AppKit
import SwiftUI

/// One line of text that scrolls round and round when it's wider than its room, instead of being
/// cut short with "…". It moves the way it's read: to the left in English, to the right in
/// Persian or Arabic. Text that fits stays still.
///
/// The text is drawn once and Core Animation moves it, so it costs the app nothing while it
/// scrolls. With Reduce Motion on it stays at its start.
struct MarqueeText: NSViewRepresentable, Equatable {
    /// A stretch of text in one color.
    struct Run: Equatable {
        var text: String
        var color: Color
    }

    var runs: [Run]
    var size: CGFloat = 12.5
    var weight: NSFont.Weight = .regular

    init(runs: [Run], size: CGFloat = 12.5, weight: NSFont.Weight = .regular) {
        self.runs = runs
        self.size = size
        self.weight = weight
    }

    init(_ text: String, color: Color, size: CGFloat = 12.5, weight: NSFont.Weight = .regular) {
        self.init(runs: [Run(text: text, color: color)], size: size, weight: weight)
    }

    func makeNSView(context: Context) -> MarqueeView {
        MarqueeView()
    }

    func updateNSView(_ view: MarqueeView, context: Context) {
        view.show(self)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: MarqueeView, context: Context) -> CGSize? {
        let text = Self.measure(attributed)
        return CGSize(width: min(text.width, proposal.width ?? text.width), height: text.height)
    }

    var isRightToLeft: Bool {
        Self.isRightToLeft(runs.map(\.text).joined())
    }

    /// The direction of the first letter that has one, as Unicode picks a paragraph's.
    static func isRightToLeft(_ text: String) -> Bool {
        for scalar in text.unicodeScalars where scalar.properties.isAlphabetic {
            // Hebrew, Arabic, Syriac…, then the Arabic presentation forms.
            return (0x0590...0x08FF).contains(scalar.value) || (0xFB1D...0xFEFC).contains(scalar.value)
        }
        return false
    }

    var attributed: NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.baseWritingDirection = isRightToLeft ? .rightToLeft : .leftToRight
        style.alignment = .left
        style.lineBreakMode = .byClipping
        let line = NSMutableAttributedString()
        for run in runs {
            line.append(NSAttributedString(string: run.text, attributes: [
                .font: NSFont.systemFont(ofSize: size, weight: weight),
                .foregroundColor: NSColor(run.color),
                .paragraphStyle: style,
            ]))
        }
        return line
    }

    static func measure(_ text: NSAttributedString) -> CGSize {
        let size = text.size()
        return CGSize(width: ceil(size.width), height: ceil(size.height))
    }

    /// How long one round takes in `room`; 0 when the text fits.
    func roundDuration(in room: CGFloat) -> TimeInterval {
        let width = Self.measure(attributed).width
        return width > room ? MarqueeView.hold + (width + MarqueeView.gap) / MarqueeView.speed : 0
    }
}

final class MarqueeView: NSView {
    /// How long it rests at the start of each round, to be read from there.
    static let hold: TimeInterval = 1.2
    /// Points per second.
    static let speed: CGFloat = 48
    /// Between the end of the text and its start coming round again.
    static let gap: CGFloat = 40
    /// The text fades out over this much at both edges.
    static let fade: CGFloat = 10

    /// How long one text takes to give way to the next, and how far both move.
    static let change: TimeInterval = 0.28
    static let rise: CGFloat = 8

    /// Holds the strip, so a new text can come in while the strip scrolls or is laid out again.
    private let line = CALayer()
    /// The text before, on its way out.
    private var leaving: CALayer?
    private let strip = CALayer()
    private let edges = CAGradientLayer()
    private var shown: MarqueeText?
    private var laidOutSize: CGSize?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.addSublayer(line)
        line.addSublayer(strip)
        edges.startPoint = CGPoint(x: 0, y: 0.5)
        edges.endPoint = CGPoint(x: 1, y: 0.5)
        edges.colors = [NSColor.clear, .black, .black, .clear].map(\.cgColor)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // Clicks belong to the row it's in.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Leaves text that's already there scrolling where it is.
    func show(_ text: MarqueeText) {
        guard text != shown else { return }
        // A new color alone isn't a new text.
        let isNewText = shown.map { $0.runs.map(\.text) != text.runs.map(\.text) } ?? false
        if isNewText, window != nil { sendOff() }
        shown = text
        rebuild()
        if isNewText, window != nil { bringIn() }
    }

    /// The text moves up and fades, from wherever it had scrolled to.
    private func sendOff() {
        leaving?.removeFromSuperlayer()
        let old = CALayer()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        old.contents = strip.contents
        old.contentsScale = strip.contentsScale
        old.frame = strip.presentation()?.frame ?? strip.frame
        old.opacity = 0
        layer?.addSublayer(old)
        CATransaction.commit()
        leaving = old

        // Nearly gone before the new one comes, so they're never read through each other.
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self, weak old] in
            old?.removeFromSuperlayer()
            if self?.leaving === old { self?.leaving = nil }
        }
        old.add(Self.move(opacity: (1, 0), y: (0, Self.rise), duration: Self.change * 0.5, timing: .easeOut), forKey: "leave")
        CATransaction.commit()
    }

    private func bringIn() {
        let enter = Self.move(opacity: (0, 1), y: (-Self.rise, 0), duration: Self.change * 0.7, timing: .easeOut)
        enter.beginTime = line.convertTime(CACurrentMediaTime(), from: nil) + Self.change * 0.3
        enter.fillMode = .backwards
        line.add(enter, forKey: "enter")
    }

    private static func move(
        opacity: (CGFloat, CGFloat), y: (CGFloat, CGFloat), duration: TimeInterval, timing: CAMediaTimingFunctionName
    ) -> CAAnimationGroup {
        func change(_ keyPath: String, _ values: (CGFloat, CGFloat)) -> CABasicAnimation {
            let animation = CABasicAnimation(keyPath: keyPath)
            animation.fromValue = values.0
            animation.toValue = values.1
            return animation
        }
        let group = CAAnimationGroup()
        group.animations = [change("opacity", opacity)]
        // Only fades with Reduce Motion on.
        if !Motion.reduceMotion { group.animations?.append(change("transform.translation.y", y)) }
        group.duration = duration
        group.timingFunction = CAMediaTimingFunction(name: timing)
        return group
    }

    override func layout() {
        super.layout()
        guard bounds.size != laidOutSize else { return }
        rebuild()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { rebuild() }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        rebuild()
    }

    private func rebuild() {
        guard let shown, bounds.width > 0 else { return }
        laidOutSize = bounds.size
        let text = shown.attributed
        let size = MarqueeText.measure(text)
        let scrolls = size.width > bounds.width
        let round = size.width + Self.gap
        let length = scrolls ? round + size.width : size.width
        let scale = window?.backingScaleFactor ?? 2

        let image = NSImage(size: CGSize(width: length, height: size.height), flipped: false) { _ in
            // Two copies when it scrolls: one leaves as the other arrives.
            for x in scrolls ? [0, round] : [0] {
                text.draw(with: CGRect(x: x, y: 0, width: size.width + 1, height: size.height), options: .usesLineFragmentOrigin)
            }
            return true
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        strip.removeAllAnimations()
        NSAppearance(named: .darkAqua)?.performAsCurrentDrawingAppearance {
            strip.contents = image.layerContents(forContentsScale: scale)
        }
        strip.contentsScale = scale
        let rightToLeft = shown.isRightToLeft
        let start: CGFloat = if !scrolls { 0 } else if rightToLeft { bounds.width - Self.fade - length } else { Self.fade }
        let y = ((bounds.height - size.height) / 2 * scale).rounded() / scale
        strip.frame = CGRect(x: start, y: y, width: length, height: size.height)

        if scrolls {
            let inset = NSNumber(value: Double(min(0.5, Self.fade / bounds.width)))
            edges.locations = [0, inset, NSNumber(value: 1 - inset.doubleValue), 1]
            edges.frame = bounds
            layer?.mask = edges
        } else {
            layer?.mask = nil
        }
        CATransaction.commit()

        guard scrolls, window != nil, !Motion.reduceMotion else { return }
        let duration = Self.hold + round / Self.speed
        let scroll = CAKeyframeAnimation(keyPath: "transform.translation.x")
        scroll.values = [0, 0, rightToLeft ? round : -round]
        scroll.keyTimes = [0, NSNumber(value: Self.hold / duration), 1]
        scroll.duration = duration
        scroll.repeatCount = .infinity
        scroll.isRemovedOnCompletion = false
        strip.add(scroll, forKey: "scroll")
    }
}
