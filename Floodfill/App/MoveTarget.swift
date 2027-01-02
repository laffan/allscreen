// MoveTarget.swift
//
// What the move tool moves: the open layer, or its whole color group. The
// choice sits under the Move button while Move is on, and is kept between
// launches (see CanvasViewController's groupDragged and moveLayers).

import UIKit

enum MoveTarget: String, CaseIterable {
    case layer, color

    var title: String { self == .layer ? "Layer" : "Color" }
    /// What it is called aloud.
    var spoken: String { self == .layer ? "Move layer" : "Move color group" }

    private static let key = "moveTarget"
    static var chosen: MoveTarget {
        get { UserDefaults.standard.string(forKey: key).flatMap { MoveTarget(rawValue: $0) } ?? .layer }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }
}

/// The two of them, one over the other (the sidebar is too narrow for
/// them side by side), the one chosen filled with the tint color.
final class MoveTargetControl: UIView {
    /// The other one was tapped.
    var onChange: ((MoveTarget) -> Void)?
    private var buttons: [(target: MoveTarget, button: UIButton)] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(white: 1, alpha: 0.1)
        layer.cornerRadius = 8
        layer.cornerCurve = .continuous
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        for t in MoveTarget.allCases {
            var config = UIButton.Configuration.plain()
            config.title = t.title
            config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0)
            config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { a in
                var a = a
                a.font = UIFont.preferredFont(forTextStyle: .caption2)
                return a
            }
            config.background.cornerRadius = 6
            let b = UIButton(configuration: config)
            b.accessibilityLabel = t.spoken
            b.addAction(UIAction { [weak self] _ in self?.choose(t) }, for: .touchUpInside)
            b.heightAnchor.constraint(greaterThanOrEqualToConstant: 32).isActive = true
            stack.addArrangedSubview(b)
            buttons.append((t, b))
        }
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
        ])
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func choose(_ t: MoveTarget) {
        guard MoveTarget.chosen != t else { return }
        MoveTarget.chosen = t
        refresh()
        UISelectionFeedbackGenerator().selectionChanged()
        onChange?(t)
    }

    private func refresh() {
        for (t, b) in buttons {
            let on = t == MoveTarget.chosen
            var config = b.configuration
            config?.background.backgroundColor = on ? UIColor.tintColor : UIColor.clear
            config?.baseForegroundColor = on ? UIColor.white : UIColor.secondaryLabel
            b.configuration = config
            b.accessibilityTraits = on ? [.button, .selected] : .button
        }
    }
}
