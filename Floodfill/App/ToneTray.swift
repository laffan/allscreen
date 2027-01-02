// ToneTray.swift
//
// A layer's levels or threshold being set (LayerTone): a tray at
// the bottom of the canvas, where the selection's tools show. The layer
// shows each change as it is made; Done keeps it, Cancel puts it back.

import UIKit

/// Which part of a LayerTone a tray sets: the contrast button's menu.
enum ToneKind: CaseIterable {
    case levels, threshold

    var title: String {
        switch self {
        case .levels: return "Levels"
        case .threshold: return "Threshold"
        }
    }

    var symbol: String {
        switch self {
        case .levels: return "chart.bar.xaxis"
        case .threshold: return "square.lefthalf.filled"
        }
    }

    /// Whether `tone` has this part.
    func isSet(in tone: LayerTone?) -> Bool {
        switch self {
        case .levels: return tone?.levels != nil
        case .threshold: return tone?.threshold != nil
        }
    }
}

final class ToneTray: UIView {
    /// Each change, live (nil: nothing left to lay over the layer).
    var onChange: ((LayerTone?) -> Void)?
    var onDone: (() -> Void)?
    var onCancel: (() -> Void)?

    /// How much of the layer holds each tone, once it has been read.
    var histogram: [Int]? { didSet { strip.histogram = histogram } }

    private let kind: ToneKind
    private(set) var tone: LayerTone
    private let strip = ToneStrip()
    private let readout = UILabel()

    /// `tone`: the layer's as it is. A threshold starts at the middle.
    init(kind: ToneKind, layer: String, tone: LayerTone?) {
        self.kind = kind
        self.tone = tone ?? LayerTone()
        super.init(frame: .zero)
        switch kind {
        case .levels: if self.tone.levels == nil { self.tone.levels = LayerTone.Levels() }
        case .threshold: if self.tone.threshold == nil { self.tone.threshold = LayerTone.usualThreshold }
        }
        translatesAutoresizingMaskIntoConstraints = false
        build(layer: layer)
        show()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func build(layer: String) {
        let back = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial))
        back.layer.cornerRadius = 20
        back.clipsToBounds = true
        back.translatesAutoresizingMaskIntoConstraints = false
        addSubview(back)

        let title = UILabel()
        title.font = .preferredFont(forTextStyle: .subheadline)
        title.text = "\(kind.title) · \(layer)"
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        readout.font = .monospacedDigitSystemFont(ofSize: 15, weight: .regular)
        readout.textAlignment = .right
        readout.setContentCompressionResistancePriority(.required, for: .horizontal)
        let heading = UIStackView(arrangedSubviews: [title, UIView(), readout])
        heading.spacing = 8

        strip.heightAnchor.constraint(equalToConstant: 124).isActive = true
        strip.onMove = { [weak self] i, x in self?.moveHandle(i, to: x) }

        let remove = PieceOverlay.iconButton("trash", label: "Remove \(kind.title)")
        remove.addAction(UIAction { [weak self] _ in self?.removePart() }, for: .touchUpInside)
        let reset = PieceOverlay.resetButton("Reset") { [weak self] in self?.reset() }
        let cancel = PieceOverlay.iconButton("xmark", label: "Cancel")
        cancel.addAction(UIAction { [weak self] _ in self?.onCancel?() }, for: .touchUpInside)
        let done = PieceOverlay.iconButton("checkmark", label: "Done", filled: true)
        done.addAction(UIAction { [weak self] _ in self?.onDone?() }, for: .touchUpInside)
        let bar = UIStackView(arrangedSubviews: [remove, PieceOverlay.divider(), reset, UIView(),
                                                 PieceOverlay.divider(), cancel, done])
        bar.spacing = 8
        bar.alignment = .center

        let column = UIStackView(arrangedSubviews: [heading, strip, bar])
        column.axis = .vertical
        column.spacing = 8
        column.translatesAutoresizingMaskIntoConstraints = false
        back.contentView.addSubview(column)
        NSLayoutConstraint.activate([
            back.topAnchor.constraint(equalTo: topAnchor),
            back.bottomAnchor.constraint(equalTo: bottomAnchor),
            back.leadingAnchor.constraint(equalTo: leadingAnchor),
            back.trailingAnchor.constraint(equalTo: trailingAnchor),
            column.topAnchor.constraint(equalTo: back.contentView.topAnchor, constant: 14),
            column.bottomAnchor.constraint(equalTo: back.contentView.bottomAnchor, constant: -8),
            column.leadingAnchor.constraint(equalTo: back.contentView.leadingAnchor, constant: 16),
            column.trailingAnchor.constraint(equalTo: back.contentView.trailingAnchor, constant: -16),
        ])
    }

    /// The part as it is before anything is changed (a threshold: its
    /// middle).
    private func reset() {
        switch kind {
        case .levels: tone.levels = LayerTone.Levels()
        case .threshold: tone.threshold = LayerTone.usualThreshold
        }
        changed()
    }

    /// The part taken off the layer, and the tray done.
    private func removePart() {
        switch kind {
        case .levels: tone.levels = nil
        case .threshold: tone.threshold = nil
        }
        onChange?(tone.trimmed)
        onDone?()
    }

    private func changed() {
        show()
        onChange?(tone.trimmed)
    }

    /// Levels: black, midtones, white. Threshold: its one.
    private func moveHandle(_ i: Int, to x: Float) {
        if kind == .threshold {
            // In whole levels, one at least: at 0 nothing could be darker.
            tone.threshold = max((x * 255).rounded(), 1) / 255
            changed()
            return
        }
        var l = tone.levels ?? LayerTone.Levels()
        let step = (x * 255).rounded() / 255
        switch i {
        case 0: l.black = min(max(step, 0), l.white - LayerTone.Levels.gap)
        case 2: l.white = max(min(step, 1), l.black + LayerTone.Levels.gap)
        default:
            // Where the midtones' handle stands is the tone that becomes
            // the middle one.
            let p = min(max((x - l.black) / max(l.white - l.black, LayerTone.Levels.gap), 0.001), 0.999)
            let g = log(p) / log(0.5)
            l.gamma = min(max((g * 100).rounded() / 100, LayerTone.Levels.gammas.lowerBound),
                          LayerTone.Levels.gammas.upperBound)
        }
        tone.levels = l
        changed()
    }

    private func show() {
        switch kind {
        case .levels:
            let l = tone.levels ?? LayerTone.Levels()
            strip.handles = [(l.black, .black), (l.black + (l.white - l.black) * pow(0.5, l.gamma), .gray), (l.white, .white)]
        case .threshold:
            strip.handles = [(tone.threshold ?? LayerTone.usualThreshold, .gray)]
        }
        showReadout()
    }

    private func showReadout() {
        func level(_ v: Float) -> String { "\(Int((v * 255).rounded()))" }
        switch kind {
        case .levels:
            let l = tone.levels ?? LayerTone.Levels()
            readout.text = "\(level(l.black))   \(String(format: "%.2f", l.gamma))   \(level(l.white))"
            strip.accessibilityLabel = "Levels"
            strip.accessibilityValue = "Black \(level(l.black)), midtones \(String(format: "%.2f", l.gamma)), "
                + "white \(level(l.white))"
        case .threshold:
            readout.text = level(tone.threshold ?? LayerTone.usualThreshold)
            strip.accessibilityLabel = "Threshold"
            strip.accessibilityValue = readout.text
        }
    }
}

/// The histogram over a ramp from black to white, with handles under it
/// to slide: Levels' three, or Threshold's one.
final class ToneStrip: UIView {
    var histogram: [Int]? { didSet { setNeedsDisplay() } }
    /// The handle moved, and the tone it is at (0...1).
    var onMove: ((Int, Float) -> Void)?
    var handles: [(at: Float, color: UIColor)] = [] { didSet { setNeedsDisplay() } }
    private var held: Int?
    /// What VoiceOver's swipes move.
    private var lastHeld = 0
    /// How far from the handle's middle it was taken hold of.
    private var grip: CGFloat = 0
    /// Room at the sides for a handle at either end.
    private static let side: CGFloat = 12

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentMode = .redraw
        isMultipleTouchEnabled = false
        isAccessibilityElement = true
        accessibilityTraits = .adjustable
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private var graph: CGRect {
        CGRect(x: Self.side, y: 0, width: max(bounds.width - 2 * Self.side, 1), height: max(bounds.height - 38, 1))
    }

    private func x(of h: Float) -> CGFloat { graph.minX + graph.width * CGFloat(h) }

    /// The histogram in `r`, black at its left. Most of a drawing is solid
    /// ink, so the bars go by the square root, against the tallest of the
    /// tones that aren't solid.
    private func drawHistogram(in r: CGRect) {
        UIColor.label.withAlphaComponent(0.06).setFill()
        UIBezierPath(rect: r).fill()
        guard let h = histogram, h.count == 256 else { return }
        let peak = CGFloat(max(h.dropFirst().max() ?? 0, 1))
        let path = UIBezierPath()
        path.move(to: CGPoint(x: r.minX, y: r.maxY))
        for (i, n) in h.enumerated() {
            let top = r.maxY - r.height * min(sqrt(CGFloat(n) / peak), 1)
            path.addLine(to: CGPoint(x: r.minX + r.width * CGFloat(i) / 256, y: top))
            path.addLine(to: CGPoint(x: r.minX + r.width * CGFloat(i + 1) / 256, y: top))
        }
        path.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        path.close()
        UIColor.label.withAlphaComponent(0.35).setFill()
        path.fill()
    }

    override func draw(_ rect: CGRect) {
        let r = graph
        drawHistogram(in: r)
        // The ramp the handles stand along.
        let ramp = CGRect(x: r.minX, y: r.maxY + 4, width: r.width, height: 8)
        let steps = 64
        for i in 0..<steps {
            UIColor(white: CGFloat(i) / CGFloat(steps - 1), alpha: 1).setFill()
            UIBezierPath(rect: CGRect(x: ramp.minX + ramp.width * CGFloat(i) / CGFloat(steps), y: ramp.minY,
                                      width: ramp.width / CGFloat(steps) + 0.5, height: ramp.height)).fill()
        }
        for h in handles {
            let at = x(of: h.at)
            UIColor.label.withAlphaComponent(0.5).setFill()
            UIBezierPath(rect: CGRect(x: at - 0.5, y: r.minY, width: 1, height: r.height)).fill()
            let t = UIBezierPath()
            t.move(to: CGPoint(x: at, y: ramp.maxY - 1))
            t.addLine(to: CGPoint(x: at + 9, y: ramp.maxY + 15))
            t.addLine(to: CGPoint(x: at - 9, y: ramp.maxY + 15))
            t.close()
            h.color.setFill()
            t.fill()
            UIColor.secondaryLabel.setStroke()
            t.lineWidth = 1.5
            t.stroke()
        }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let p = touches.first?.location(in: self), !handles.isEmpty else { return }
        // The nearest; of two at one place, the one that can go the way
        // the touch is.
        var best = 0
        for i in handles.indices {
            let d = abs(x(of: handles[i].at) - p.x), least = abs(x(of: handles[best].at) - p.x)
            if d < least || (d == least && p.x > x(of: handles[i].at)) { best = i }
        }
        let off = x(of: handles[best].at) - p.x
        // Threshold's one comes to the touch; Levels' are taken hold of.
        guard handles.count == 1 || abs(off) < 44 else { return }
        held = best
        lastHeld = best
        grip = abs(off) < 22 ? off : 0
        if grip == 0 { move(to: p) }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let p = touches.first?.location(in: self) { move(to: p) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { held = nil }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { held = nil }

    private func move(to p: CGPoint) {
        guard let i = held else { return }
        onMove?(i, Float(min(max((p.x + grip - graph.minX) / graph.width, 0), 1)))
    }

    override func accessibilityIncrement() { nudge(1) }
    override func accessibilityDecrement() { nudge(-1) }

    private func nudge(_ by: Float) {
        guard lastHeld < handles.count else { return }
        onMove?(lastHeld, min(max(handles[lastHeld].at + by * 5 / 255, 0), 1))
    }
}
