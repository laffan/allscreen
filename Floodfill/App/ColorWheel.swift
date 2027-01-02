// ColorWheel.swift
//
// The color picker of a color group (and of the canvas): a wheel, hues
// around the outside and a square inside for saturation (left to right)
// and brightness (top to bottom) of the chosen hue, with the color before
// and now above it and the recent colors and palettes under it. Colors
// change as the finger or Pencil moves. And the field a swatch in the top
// bar opens into while it is held (HeldColorField), for a color at once.

import UIKit

/// A color group's (or the canvas's) color picker: the color before
/// and now side by side at the top (tap the one before to go back to
/// it), the wheel, and under it the colors used last and the palettes
/// (tap a color to take it). `onChange` follows every change; `onDone`
/// gets the color once the picker closes.
final class GroupColorViewController: UIViewController {

    var onChange: (([Float]) -> Void)?
    var onDone: (([Float]) -> Void)?
    /// The eyedropper at the top right was tapped: the canvas is picked
    /// from while the picker stays open (set before it shows); the color
    /// picked comes back through takePicked.
    var onEyedropper: (() -> Void)?
    /// The picker has closed (after onDone).
    var onClose: (() -> Void)?
    /// An opacity to set with the color (0...1, set before it shows; nil:
    /// none, as for a group or the paper), and its changes.
    var opacity: Float?
    var onOpacity: ((Float) -> Void)?
    private let opacitySlider = UISlider()
    private let opacityLabel = UILabel()
    private let original: UIColor
    private let heading: String
    private let wheel = ColorWheelView()
    private let before = UIView()
    private let now = UIView()
    private let content = UIStackView()
    private var changed = false

    init(color: UIColor, title: String) {
        original = color
        heading = title
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = CGSize(width: 340, height: 620)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = BarView.fill.withAlphaComponent(1)
        wheel.color = original
        wheel.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            self.take(self.wheel.color, fromWheel: true)
        }, for: .valueChanged)

        // Original | new, at the top.
        before.backgroundColor = original
        now.backgroundColor = original
        before.isAccessibilityElement = true
        before.accessibilityLabel = "Previous color"
        before.accessibilityTraits = .button
        before.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(revert)))
        now.isAccessibilityElement = true
        now.accessibilityLabel = "New color"
        let compare = UIStackView(arrangedSubviews: [before, now])
        compare.distribution = .fillEqually
        compare.layer.cornerRadius = 10
        compare.clipsToBounds = true
        compare.heightAnchor.constraint(equalToConstant: 44).isActive = true

        let title = UILabel()
        title.text = heading
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        // The eyedropper, at the top right.
        var dropConfig = UIButton.Configuration.gray()
        dropConfig.image = UIImage(systemName: "eyedropper",
                                   withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium))
        dropConfig.cornerStyle = .capsule
        dropConfig.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 10, bottom: 7, trailing: 10)
        let dropper = UIButton(configuration: dropConfig)
        dropper.accessibilityLabel = "Eyedropper"
        dropper.accessibilityHint = "Picks a color from the canvas."
        dropper.addAction(UIAction { [weak self] _ in self?.onEyedropper?() }, for: .touchUpInside)
        dropper.isHidden = onEyedropper == nil
        let titleRow = UIStackView(arrangedSubviews: [title, UIView(), dropper])
        titleRow.alignment = .center

        wheel.translatesAutoresizingMaskIntoConstraints = false
        let wheelRow = UIView()
        wheelRow.addSubview(wheel)
        NSLayoutConstraint.activate([
            wheel.topAnchor.constraint(equalTo: wheelRow.topAnchor),
            wheel.bottomAnchor.constraint(equalTo: wheelRow.bottomAnchor),
            wheel.centerXAnchor.constraint(equalTo: wheelRow.centerXAnchor),
            wheel.widthAnchor.constraint(equalToConstant: 280),
            wheel.heightAnchor.constraint(equalToConstant: 280),
        ])

        content.axis = .vertical
        content.spacing = 10
        content.addArrangedSubview(titleRow)
        content.addArrangedSubview(compare)
        content.addArrangedSubview(wheelRow)
        content.setCustomSpacing(14, after: compare)
        content.setCustomSpacing(14, after: wheelRow)
        if let o = opacity {
            let row = opacityRow(o)
            content.addArrangedSubview(row)
            content.setCustomSpacing(14, after: row)
        }

        // Recent colors, then the palettes.
        let recent = Recents.loadColors()
        if !recent.isEmpty {
            content.addArrangedSubview(sectionLabel("Recent"))
            content.addArrangedSubview(chipRows(recent, perRow: 8))
        }
        let yours = Palettes.yours()
        if !yours.isEmpty {
            content.addArrangedSubview(sectionLabel("Your palettes"))
            for p in yours where !p.colors.isEmpty { content.addArrangedSubview(chipRows(p.colors, perRow: 8)) }
        }
        for source in Palettes.sources {
            content.addArrangedSubview(sectionLabel(source.name))
            for p in source.palettes { content.addArrangedSubview(chipRows(Palettes.colors(p), perRow: 8)) }
        }

        // It scrolls from its gray background only: a touch on the wheel,
        // a swatch or the colors compared is theirs alone.
        let scroll = BackgroundScrollView()
        scroll.owned = opacity == nil ? [wheel, compare] : [wheel, compare, opacitySlider]
        scroll.delaysContentTouches = false
        scroll.alwaysBounceVertical = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        content.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        scroll.addSubview(content)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            content.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 14),
            content.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -14),
            content.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: 16),
            content.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -16),
        ])
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard isBeingDismissed || presentingViewController == nil else { return }
        let rgb = Self.rgb(now.backgroundColor ?? original)
        if changed {
            Recents.saveColors(Recents.adding(rgb, to: Recents.loadColors()))
        }
        onDone?(rgb)
        onDone = nil
        onClose?()
        onClose = nil
    }

    /// A color picked from the canvas with the eyedropper: as if chosen here.
    func takePicked(_ c: UIColor) { take(c, fromWheel: false) }

    /// "Opacity", its slider and its amount, under the wheel.
    private func opacityRow(_ start: Float) -> UIView {
        opacitySlider.value = start
        opacitySlider.accessibilityLabel = "Opacity"
        opacitySlider.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            self.showOpacity()
            self.onOpacity?((self.opacitySlider.value * 100).rounded() / 100)
        }, for: .valueChanged)
        opacityLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        opacityLabel.textAlignment = .right
        opacityLabel.widthAnchor.constraint(equalToConstant: 44).isActive = true
        showOpacity()
        let row = UIStackView(arrangedSubviews: [sectionLabel("Opacity"), opacitySlider, opacityLabel])
        row.spacing = 12
        row.alignment = .center
        return row
    }

    private func showOpacity() {
        opacityLabel.text = "\(Int((opacitySlider.value * 100).rounded()))%"
        opacitySlider.accessibilityValue = opacityLabel.text
    }

    private func sectionLabel(_ text: String) -> UILabel {
        let l = UILabel()
        l.text = text
        l.font = .systemFont(ofSize: 13, weight: .semibold)
        l.textColor = .secondaryLabel
        return l
    }

    /// Chips of colors, `perRow` to a row.
    private func chipRows(_ colors: [[Float]], perRow: Int) -> UIView {
        let rows = UIStackView()
        rows.axis = .vertical
        rows.spacing = 6
        var i = 0
        while i < colors.count {
            let row = UIStackView()
            row.spacing = 6
            row.distribution = .fillEqually
            for c in colors[i..<min(i + perRow, colors.count)] {
                let chip = UIButton(type: .custom)
                chip.backgroundColor = ColorPresets.uiColor(c)
                chip.layer.cornerRadius = 6
                chip.layer.borderWidth = 1
                chip.layer.borderColor = UIColor(white: 1, alpha: 0.2).cgColor
                chip.heightAnchor.constraint(equalToConstant: 30).isActive = true
                chip.accessibilityLabel = "Color"
                chip.addAction(UIAction { [weak self] _ in self?.take(ColorPresets.uiColor(c), fromWheel: false) },
                               for: .touchUpInside)
                row.addArrangedSubview(chip)
            }
            // Short rows keep their chips' width.
            for _ in 0..<(perRow - min(perRow, colors.count - i)) { row.addArrangedSubview(UIView()) }
            rows.addArrangedSubview(row)
            i += perRow
        }
        return rows
    }

    private func take(_ c: UIColor, fromWheel: Bool) {
        if !fromWheel { wheel.color = c }
        now.backgroundColor = c
        changed = true
        onChange?(Self.rgb(c))
    }

    @objc private func revert() {
        wheel.color = original
        now.backgroundColor = original
        changed = false
        onChange?(Self.rgb(original))
    }

    static func rgb(_ c: UIColor) -> [Float] {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getRed(&r, green: &g, blue: &b, alpha: &a)
        return [Float(r), Float(g), Float(b)].map { min(max($0, 0), 1) }
    }
}

/// Hue ring around a saturation and brightness square.
final class ColorWheelView: UIControl {

    private(set) var hue: CGFloat = 0
    private(set) var saturation: CGFloat = 0
    private(set) var brightness: CGFloat = 0

    /// The chosen color (sRGB). Setting it moves the knobs; a grey keeps
    /// the hue the wheel had.
    var color: UIColor {
        get { UIColor(hue: hue, saturation: saturation, brightness: brightness, alpha: 1) }
        set {
            var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            if newValue.getHue(&h, saturation: &s, brightness: &b, alpha: &a) {
                if s > 0.001 && b > 0.001 { hue = min(max(h, 0), 1) }
                saturation = min(max(s, 0), 1)
                brightness = min(max(b, 0), 1)
            }
            setNeedsLayout()
        }
    }

    private let ring = UIImageView()
    private let square = UIView()
    private let whiteFade = CAGradientLayer()
    private let blackFade = CAGradientLayer()
    private let hueKnob = Knob()
    private let squareKnob = Knob()
    private var ringSize: CGSize = .zero

    private enum Drag { case hue, square }
    private var drag: Drag?

    // Geometry, from the bounds.
    private var wheelCenter: CGPoint { CGPoint(x: bounds.midX, y: bounds.midY) }
    private var outer: CGFloat { min(bounds.width, bounds.height) / 2 - 2 }
    private var thickness: CGFloat { outer * 0.17 }
    private var inner: CGFloat { outer - thickness }
    private var squareRect: CGRect {
        let side = (inner - 10) * sqrt(2)
        return CGRect(x: wheelCenter.x - side / 2, y: wheelCenter.y - side / 2, width: side, height: side)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = false
        whiteFade.colors = [UIColor.white.cgColor, UIColor.white.withAlphaComponent(0).cgColor]
        whiteFade.startPoint = CGPoint(x: 0, y: 0.5)
        whiteFade.endPoint = CGPoint(x: 1, y: 0.5)
        blackFade.colors = [UIColor.black.withAlphaComponent(0).cgColor, UIColor.black.cgColor]
        blackFade.startPoint = CGPoint(x: 0.5, y: 0)
        blackFade.endPoint = CGPoint(x: 0.5, y: 1)
        square.layer.addSublayer(whiteFade)
        square.layer.addSublayer(blackFade)
        square.layer.cornerRadius = 4
        square.clipsToBounds = true
        for v in [ring, square, hueKnob, squareKnob] as [UIView] {
            v.isUserInteractionEnabled = false
            addSubview(v)
        }
        isAccessibilityElement = true
        accessibilityLabel = "Color wheel"
        accessibilityTraits = .adjustable
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != ringSize {
            ringSize = bounds.size
            ring.frame = bounds
            ring.image = Self.hueRing(size: bounds.size, outer: outer, inner: inner,
                                      scale: max(traitCollection.displayScale, 1))
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        square.frame = squareRect
        whiteFade.frame = square.bounds
        blackFade.frame = square.bounds
        square.backgroundColor = UIColor(hue: hue, saturation: 1, brightness: 1, alpha: 1)
        let a = hue * 2 * .pi
        let mid = (outer + inner) / 2
        hueKnob.bounds = CGRect(x: 0, y: 0, width: thickness + 6, height: thickness + 6)
        hueKnob.center = CGPoint(x: wheelCenter.x + cos(a) * mid, y: wheelCenter.y - sin(a) * mid)
        hueKnob.fill = UIColor(hue: hue, saturation: 1, brightness: 1, alpha: 1)
        let r = squareRect
        squareKnob.bounds = CGRect(x: 0, y: 0, width: 26, height: 26)
        squareKnob.center = CGPoint(x: r.minX + saturation * r.width, y: r.minY + (1 - brightness) * r.height)
        squareKnob.fill = color
        CATransaction.commit()
        accessibilityValue = String(format: "Hue %.0f degrees, saturation %.0f%%, brightness %.0f%%",
                                    hue * 360, saturation * 100, brightness * 100)
    }

    // MARK: Touch

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        let p = touch.location(in: self)
        let d = hypot(p.x - wheelCenter.x, p.y - wheelCenter.y)
        if d >= inner - 12 && d <= outer + 14 {
            drag = .hue
        } else if squareRect.insetBy(dx: -16, dy: -16).contains(p) {
            drag = .square
        } else {
            return false
        }
        move(to: p)
        return true
    }

    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        move(to: touch.location(in: self))
        return true
    }

    override func endTracking(_ touch: UITouch?, with event: UIEvent?) { drag = nil }
    override func cancelTracking(with event: UIEvent?) { drag = nil }

    private func move(to p: CGPoint) {
        switch drag {
        case .hue:
            var a = atan2(wheelCenter.y - p.y, p.x - wheelCenter.x) / (2 * .pi)
            if a < 0 { a += 1 }
            hue = a
        case .square:
            let r = squareRect
            saturation = min(max((p.x - r.minX) / r.width, 0), 1)
            brightness = 1 - min(max((p.y - r.minY) / r.height, 0), 1)
        case nil:
            return
        }
        setNeedsLayout()
        layoutIfNeeded()
        sendActions(for: .valueChanged)
    }

    // VoiceOver: swipe up and down to step the brightness.
    override func accessibilityIncrement() {
        brightness = min(brightness + 0.05, 1)
        setNeedsLayout()
        sendActions(for: .valueChanged)
    }

    override func accessibilityDecrement() {
        brightness = max(brightness - 0.05, 0)
        setNeedsLayout()
        sendActions(for: .valueChanged)
    }

    // MARK: Drawing

    /// Hues around a ring, red at the right, turning anticlockwise, edges
    /// antialiased.
    private static func hueRing(size: CGSize, outer: CGFloat, inner: CGFloat, scale: CGFloat) -> UIImage? {
        let w = Int(size.width * scale), h = Int(size.height * scale)
        guard w > 0, h > 0 else { return nil }
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let cx = CGFloat(w) / 2, cy = CGFloat(h) / 2
        let ro = outer * scale, ri = inner * scale
        for y in 0..<h {
            for x in 0..<w {
                let dx = CGFloat(x) + 0.5 - cx, dy = cy - (CGFloat(y) + 0.5)
                let d = hypot(dx, dy)
                let alpha = min(max(ro - d + 0.5, 0), 1) * min(max(d - ri + 0.5, 0), 1)
                guard alpha > 0 else { continue }
                var a = atan2(dy, dx) / (2 * .pi)
                if a < 0 { a += 1 }
                let (r, g, b) = rgb(hue: a)
                let i = (y * w + x) * 4
                // Premultiplied RGBA.
                pixels[i] = UInt8(r * alpha * 255 + 0.5)
                pixels[i + 1] = UInt8(g * alpha * 255 + 0.5)
                pixels[i + 2] = UInt8(b * alpha * 255 + 0.5)
                pixels[i + 3] = UInt8(alpha * 255 + 0.5)
            }
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                                  space: space,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true,
                                  intent: .defaultIntent) else { return nil }
        return UIImage(cgImage: image, scale: scale, orientation: .up)
    }

    /// Fully saturated, full brightness sRGB of a hue (0...1).
    private static func rgb(hue: CGFloat) -> (CGFloat, CGFloat, CGFloat) {
        let h = hue * 6
        let x = 1 - abs(h.truncatingRemainder(dividingBy: 2) - 1)
        switch Int(h) % 6 {
        case 0: return (1, x, 0)
        case 1: return (x, 1, 0)
        case 2: return (0, 1, x)
        case 3: return (0, x, 1)
        case 4: return (x, 0, 1)
        default: return (1, 0, x)
        }
    }
}

/// The colors a held swatch grows into, over the page under its chip: the
/// hue across and the lightness down (white at the top, black at the
/// bottom), at the color's own saturation (a grey's: full). It is there
/// for as long as the touch lasts. The color stays as it was until the
/// finger comes down into the field; from then on it follows the finger,
/// the ring on it. Carnet's color strip, held.
final class HeldColorField: UIView {
    private static let size = CGSize(width: 400, height: 160)
    /// Between the chip and the field, and between it and the screen's edges.
    private static let gap: CGFloat = 8, margin: CGFloat = 12
    /// Under this saturation a color is a grey, which has no hue to keep.
    private static let grey: CGFloat = 0.1

    /// The color picked (nil: the finger has not come into the field yet).
    private(set) var picked: [Float]?
    private var hue: CGFloat
    private var lightness: CGFloat
    private let saturation: CGFloat
    /// Where it grew from, and is, in the window.
    private let home: CGRect
    private let place: CGRect
    private let image = UIImageView()
    private let ring = UIView()

    /// Grows out of `swatch`, under it, in its window (nil: it is in none).
    init?(from swatch: UIView, color: UIColor) {
        guard let window = swatch.window else { return nil }
        let c = Self.hsl(of: color)
        hue = c.h
        lightness = c.l
        saturation = c.s < Self.grey ? 1 : c.s
        home = swatch.convert(swatch.bounds, to: window)
        let room = window.bounds.inset(by: window.safeAreaInsets).insetBy(dx: Self.margin, dy: 0)
        let width = min(Self.size.width, room.width)
        place = CGRect(x: max(min(home.minX, room.maxX - width), room.minX), y: home.maxY + Self.gap,
                       width: width, height: Self.size.height)
        super.init(frame: home)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.4
        layer.shadowRadius = 8
        layer.shadowOffset = CGSize(width: 0, height: 3)
        image.image = Self.picture(saturation: saturation)
        image.contentMode = .scaleToFill
        image.layer.cornerRadius = 7
        image.layer.cornerCurve = .continuous
        image.clipsToBounds = true
        image.frame = bounds
        image.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(image)
        ring.bounds = CGRect(x: 0, y: 0, width: 22, height: 22)
        ring.layer.cornerRadius = 11
        ring.layer.borderWidth = 3
        ring.layer.borderColor = UIColor.white.cgColor
        ring.layer.shadowColor = UIColor.black.cgColor
        ring.layer.shadowOpacity = 0.5
        ring.layer.shadowRadius = 1.5
        ring.layer.shadowOffset = .zero
        ring.backgroundColor = color
        addSubview(ring)
        placeRing()
        window.addSubview(self)
        alpha = 0
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseOut], animations: {
            self.alpha = 1
            self.frame = self.place
            self.placeRing()
        }, completion: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The finger is at `p` in the window. True once it has a color picked:
    /// off the field's edge it keeps to the edge.
    func move(to p: CGPoint) -> Bool {
        guard picked != nil || place.contains(p) else { return false }
        hue = min(max((p.x - place.minX) / place.width, 0), 0.9999)
        lightness = 1 - min(max((p.y - place.minY) / place.height, 0), 1)
        let c = Self.rgb(h: hue, s: saturation, l: lightness)
        picked = [Float(c.r), Float(c.g), Float(c.b)]
        ring.backgroundColor = UIColor(red: c.r, green: c.g, blue: c.b, alpha: 1)
        placeRing()
        return true
    }

    /// The touch is over: back into the swatch, and gone.
    func close() {
        UIView.animate(withDuration: 0.18, delay: 0, options: [.curveEaseOut, .beginFromCurrentState], animations: {
            self.alpha = 0
            self.frame = self.home
            self.placeRing()
        }, completion: { _ in self.removeFromSuperview() })
    }

    private func placeRing() {
        ring.center = CGPoint(x: hue * bounds.width, y: (1 - lightness) * bounds.height)
    }

    private static func picture(saturation: CGFloat) -> UIImage? {
        let w = 120, h = 32
        var px = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            let l = 1 - (CGFloat(y) + 0.5) / CGFloat(h)
            for x in 0..<w {
                let c = rgb(h: (CGFloat(x) + 0.5) / CGFloat(w), s: saturation, l: l)
                let i = (y * w + x) * 4
                px[i] = UInt8(min(max(c.r, 0), 1) * 255 + 0.5)
                px[i + 1] = UInt8(min(max(c.g, 0), 1) * 255 + 0.5)
                px[i + 2] = UInt8(min(max(c.b, 0), 1) * 255 + 0.5)
            }
        }
        return SidebarIcons.cgImage(px, width: w, height: h, alpha: false).map { UIImage(cgImage: $0) }
    }

    /// HSL (each 0...1) to sRGB.
    static func rgb(h: CGFloat, s: CGFloat, l: CGFloat) -> (r: CGFloat, g: CGFloat, b: CGFloat) {
        let c = (1 - abs(2 * l - 1)) * s
        let hp = (h - h.rounded(.down)) * 6
        let x = c * (1 - abs(hp.truncatingRemainder(dividingBy: 2) - 1))
        let m = l - c / 2
        switch Int(hp) {
        case 0: return (c + m, x + m, m)
        case 1: return (x + m, c + m, m)
        case 2: return (m, c + m, x + m)
        case 3: return (m, x + m, c + m)
        case 4: return (x + m, m, c + m)
        default: return (c + m, m, x + m)
        }
    }

    /// sRGB to HSL (each 0...1); a grey has hue 0 and saturation 0.
    static func hsl(of color: UIColor) -> (h: CGFloat, s: CGFloat, l: CGFloat) {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        r = min(max(r, 0), 1)
        g = min(max(g, 0), 1)
        b = min(max(b, 0), 1)
        let hi = max(r, g, b), lo = min(r, g, b)
        let l = (hi + lo) / 2
        let d = hi - lo
        guard d > 1e-6 else { return (0, 0, l) }
        let s = d / max(1 - abs(2 * l - 1), 1e-6)
        var h: CGFloat
        if hi == r {
            h = (g - b) / d
        } else if hi == g {
            h = (b - r) / d + 2
        } else {
            h = (r - g) / d + 4
        }
        h /= 6
        if h < 0 { h += 1 }
        return (h, min(s, 1), l)
    }
}

/// A knob: a filled circle with a white rim and a dark outline, readable
/// on any color.
private final class Knob: UIView {
    var fill: UIColor = .white { didSet { setNeedsDisplay() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func draw(_ rect: CGRect) {
        let r = bounds.insetBy(dx: 2, dy: 2)
        let path = UIBezierPath(ovalIn: r)
        fill.setFill()
        path.fill()
        UIColor.white.setStroke()
        path.lineWidth = 3
        path.stroke()
        UIColor(white: 0, alpha: 0.45).setStroke()
        let rim = UIBezierPath(ovalIn: bounds.insetBy(dx: 0.5, dy: 0.5))
        rim.lineWidth = 1
        rim.stroke()
    }
}

/// A scroll view that scrolls only when the drag starts on its background:
/// not on a control (the wheel, a swatch, a button) or a view in `owned`.
final class BackgroundScrollView: UIScrollView {
    var owned: [UIView] = []

    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard g === panGestureRecognizer else { return super.gestureRecognizerShouldBegin(g) }
        // Where the drag began.
        let now = panGestureRecognizer.location(in: self)
        let moved = panGestureRecognizer.translation(in: self)
        let start = CGPoint(x: now.x - moved.x, y: now.y - moved.y)
        var v = hitTest(start, with: nil)
        while let view = v, view !== self {
            if view is UIControl || owned.contains(where: { $0 === view }) { return false }
            v = view.superview
        }
        return super.gestureRecognizerShouldBegin(g)
    }

    // A control's touch is never taken back for a scroll.
    override func touchesShouldCancel(in view: UIView) -> Bool { false }
}

/// The color picker's eyedropper, over the canvas until a touch lifts: a
/// ring round the touch shows the color under it (top) and the color now
/// (below), and beside it the canvas around it, magnified. Lifting takes
/// the color under it; Cancel (in the note at the top) takes none.
final class EyedropperOverlay: UIView {
    /// The color under a point (this view's points), as shown; nil off the
    /// canvas. `done` runs on the main queue.
    var pick: ((CGPoint, @escaping (UIColor?) -> Void) -> Void)?
    /// The canvas around a point, `diameter` points across, magnified.
    var magnify: ((CGPoint, CGFloat, @escaping (CGImage?) -> Void) -> Void)?
    /// The color picked (nil: cancelled, or lifted off the canvas).
    var onDone: ((UIColor?) -> Void)?
    /// The color now, under the picked one in the ring.
    var current: UIColor = .black

    private let loupe = EyedropperLoupe()
    private let magnifier = EyedropperMagnifier()
    private let note = UIStackView()
    private var touch: UITouch?
    private var picked: UIColor?
    private var pickInFlight = false, pendingPick: CGPoint?, liftAfterPick = false
    private var magnifyInFlight = false, pendingMagnify: CGPoint?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        loupe.isHidden = true
        magnifier.isHidden = true
        addSubview(loupe)
        addSubview(magnifier)
        let label = UILabel()
        label.text = "Touch the canvas to pick a color"
        label.font = .systemFont(ofSize: 15, weight: .medium)
        label.textColor = .white
        var cancelConfig = UIButton.Configuration.gray()
        cancelConfig.title = "Cancel"
        cancelConfig.cornerStyle = .capsule
        let cancel = UIButton(configuration: cancelConfig)
        cancel.addAction(UIAction { [weak self] _ in self?.finish(nil) }, for: .touchUpInside)
        note.addArrangedSubview(UIImageView(image: UIImage(systemName: "eyedropper")))
        note.addArrangedSubview(label)
        note.addArrangedSubview(cancel)
        note.spacing = 12
        note.alignment = .center
        note.isLayoutMarginsRelativeArrangement = true
        note.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 8)
        note.backgroundColor = UIColor(white: 0.12, alpha: 0.92)
        note.layer.cornerRadius = 22
        note.overrideUserInterfaceStyle = .dark
        note.tintColor = .white
        note.translatesAutoresizingMaskIntoConstraints = false
        addSubview(note)
        NSLayoutConstraint.activate([
            note.centerXAnchor.constraint(equalTo: centerXAnchor),
            note.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: 64),
            note.heightAnchor.constraint(equalToConstant: 44),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard touch == nil, let t = touches.first else { return }
        touch = t
        picked = nil
        let p = t.location(in: self)
        loupe.show(new: current, old: current)
        magnifier.clear()
        loupe.isHidden = false
        magnifier.isHidden = false
        note.isHidden = true
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        place(at: p)
        requestPick(at: p)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = touch, touches.contains(t) else { return }
        let p = t.location(in: self)
        place(at: p)
        requestPick(at: p)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = touch, touches.contains(t) else { return }
        liftAfterPick = true
        requestPick(at: t.location(in: self))
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = touch, touches.contains(t) else { return }
        touch = nil
        pendingPick = nil
        liftAfterPick = false
        loupe.isHidden = true
        magnifier.isHidden = true
        note.isHidden = false
    }

    /// The loupe round the point, the magnifier to its left (to its right
    /// near the screen's left edge).
    private func place(at p: CGPoint) {
        loupe.center = p
        let gap = loupe.bounds.width / 2 + magnifier.bounds.width / 2 + 10
        let left = p.x - gap
        let x = left - magnifier.bounds.width / 2 < safeAreaInsets.left + 4 ? p.x + gap : left
        let half = magnifier.bounds.height / 2
        let y = min(max(p.y, safeAreaInsets.top + half + 4), bounds.height - safeAreaInsets.bottom - half - 4)
        magnifier.center = CGPoint(x: x, y: y)
        requestMagnify(at: p)
    }

    /// One read at a time; the newest place waits for the one in flight.
    private func requestPick(at p: CGPoint) {
        if pickInFlight {
            pendingPick = p
            return
        }
        guard let pick = pick else { finish(nil); return }
        pickInFlight = true
        pick(p) { [weak self] c in
            guard let self = self else { return }
            self.pickInFlight = false
            if let c = c {
                self.picked = c
                self.loupe.show(new: c, old: self.current)
            }
            if let next = self.pendingPick {
                self.pendingPick = nil
                self.requestPick(at: next)
            } else if self.liftAfterPick {
                self.finish(self.picked)
            }
        }
    }

    private func requestMagnify(at p: CGPoint) {
        if magnifyInFlight {
            pendingMagnify = p
            return
        }
        guard let magnify = magnify else { return }
        magnifyInFlight = true
        magnify(p, magnifier.bounds.width) { [weak self] image in
            guard let self = self else { return }
            self.magnifyInFlight = false
            if self.touch != nil, let image = image { self.magnifier.show(image) }
            if let next = self.pendingMagnify {
                self.pendingMagnify = nil
                self.requestMagnify(at: next)
            }
        }
    }

    /// Takes no color and goes (its picker closed).
    func cancel() { finish(nil) }

    private func finish(_ color: UIColor?) {
        guard let done = onDone else { return }
        onDone = nil
        touch = nil
        removeFromSuperview()
        done(color)
    }
}

/// The eyedropper's ring around the touch: the color under it on top,
/// the color now below.
final class EyedropperLoupe: UIView {
    private let picked = CAShapeLayer()
    private let current = CAShapeLayer()
    private let rims = CAShapeLayer()

    init(diameter: CGFloat = 112) {
        super.init(frame: CGRect(x: 0, y: 0, width: diameter, height: diameter))
        isUserInteractionEnabled = false
        let ring: CGFloat = 18
        let centre = CGPoint(x: diameter / 2, y: diameter / 2)
        let radius = diameter / 2 - ring / 2 - 2
        // UIKit angles run clockwise from +x: pi to 2 pi is the top half.
        for (half, from, to) in [(picked, CGFloat.pi, 2 * CGFloat.pi), (current, CGFloat(0), CGFloat.pi)] {
            half.path = UIBezierPath(arcCenter: centre, radius: radius, startAngle: from, endAngle: to,
                                     clockwise: true).cgPath
            half.fillColor = nil
            half.lineWidth = ring
            layer.addSublayer(half)
        }
        let edges = UIBezierPath(arcCenter: centre, radius: radius + ring / 2, startAngle: 0,
                                 endAngle: 2 * .pi, clockwise: true)
        edges.append(UIBezierPath(arcCenter: centre, radius: radius - ring / 2, startAngle: 0,
                                  endAngle: 2 * .pi, clockwise: true))
        rims.path = edges.cgPath
        rims.fillColor = nil
        rims.strokeColor = UIColor.white.cgColor
        rims.lineWidth = 1.5
        layer.addSublayer(rims)
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.35
        layer.shadowRadius = 4
        layer.shadowOffset = .zero
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(new: UIColor, old: UIColor) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picked.strokeColor = new.cgColor
        current.strokeColor = old.cgColor
        CATransaction.commit()
    }
}

/// Beside the eyedropper's loupe: the canvas around it, magnified (each
/// canvas pixel a little square), with the spot read marked in the middle.
final class EyedropperMagnifier: UIView {
    /// How much larger than the canvas shows it.
    static let zoom: CGFloat = 4
    private let picture = UIImageView()
    private let mark = CAShapeLayer()

    init(diameter: CGFloat = 112) {
        super.init(frame: CGRect(x: 0, y: 0, width: diameter, height: diameter))
        isUserInteractionEnabled = false
        picture.frame = bounds
        picture.layer.cornerRadius = diameter / 2
        picture.layer.masksToBounds = true
        picture.layer.magnificationFilter = .nearest
        picture.layer.borderColor = UIColor.white.cgColor
        picture.layer.borderWidth = 2
        picture.backgroundColor = UIColor(white: 0.17, alpha: 1)
        addSubview(picture)
        // A small ring, white over a dark edge, where the color is read.
        let r: CGFloat = 6
        mark.path = UIBezierPath(ovalIn: CGRect(x: diameter / 2 - r, y: diameter / 2 - r, width: 2 * r,
                                                height: 2 * r)).cgPath
        mark.fillColor = nil
        mark.strokeColor = UIColor.white.cgColor
        mark.lineWidth = 1.5
        mark.shadowColor = UIColor.black.cgColor
        mark.shadowOpacity = 0.6
        mark.shadowRadius = 1
        mark.shadowOffset = .zero
        layer.addSublayer(mark)
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.35
        layer.shadowRadius = 4
        layer.shadowOffset = .zero
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ image: CGImage) { picture.image = UIImage(cgImage: image) }
    func clear() { picture.image = nil }
}
