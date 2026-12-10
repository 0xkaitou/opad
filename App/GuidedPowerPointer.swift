import SwiftUI
import UIKit

/// Position relative to this window’s interface, even with rotation lock enabled.
enum PowerButtonEdge: Equatable {
    case topRight, bottomLeft, upperLeft, lowerRight

    init(orientation: UIInterfaceOrientation) {
        switch orientation {
        case .landscapeRight: self = .upperLeft
        case .landscapeLeft: self = .lowerRight
        case .portraitUpsideDown: self = .bottomLeft
        default: self = .topRight
        }
    }

}

struct GuidedPowerPointer: UIViewRepresentable {
    let theme: Theme

    final class Overlay: UIView {
        private let arrow = CAShapeLayer()
        private let powerButtonInset: CGFloat = 0.12
        let label = UILabel()
        func apply(_ theme: Theme) {
            arrow.strokeColor = theme.accent.cgColor
            label.textColor = theme.accent
            label.layer.borderColor = theme.accent.cgColor
            label.backgroundColor = theme.bg
            setNeedsLayout()
        }
        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            label.textAlignment = .center
            let font = UIFont(name: "JetBrainsMonoNF-Bold", size: 13) ?? .monospacedSystemFont(ofSize: 13, weight: .bold)
            label.attributedText = NSAttributedString(string: "TRIPLE-CLICK POWER BUTTON", attributes: [.font: font, .kern: 0.5])
            arrow.fillColor = nil
            arrow.lineWidth = 2
            arrow.lineCap = .square
            arrow.lineJoin = .miter
            layer.addSublayer(arrow)
            label.layer.borderWidth = 2
            label.accessibilityIdentifier = "guided-power-pointer"
            addSubview(label)
        }
        required init?(coder: NSCoder) { fatalError("Programmatic overlay") }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard let scene = window?.windowScene else { return }
            let edge = PowerButtonEdge(orientation: scene.interfaceOrientation)
            let tip: CGPoint
            let inward: CGVector
            switch edge {
            case .upperLeft:
                tip = CGPoint(x: 4, y: bounds.height * powerButtonInset)
                inward = CGVector(dx: 1, dy: 0)
            case .lowerRight:
                tip = CGPoint(x: bounds.width - 4, y: bounds.height * (1 - powerButtonInset))
                inward = CGVector(dx: -1, dy: 0)
            case .topRight:
                tip = CGPoint(x: bounds.width * (1 - powerButtonInset), y: 4)
                inward = CGVector(dx: 0, dy: 1)
            case .bottomLeft:
                tip = CGPoint(x: bounds.width * powerButtonInset, y: bounds.height - 4)
                inward = CGVector(dx: 0, dy: -1)
            }
            func point(_ distance: CGFloat, side: CGFloat = 0) -> CGPoint {
                CGPoint(x: tip.x + distance * inward.dx - side * inward.dy,
                        y: tip.y + distance * inward.dy + side * inward.dx)
            }
            let shaft = Path { path in
                path.move(to: point(40))
                path.addLine(to: tip)
                path.move(to: point(10, side: 10))
                path.addLine(to: tip)
                path.addLine(to: point(10, side: -10))
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            arrow.path = shaft.cgPath
            CATransaction.commit()
            let size = label.intrinsicContentSize
            let w = min(bounds.width - 20, ceil(size.width) + 16)
            let h = ceil(size.height) + 8
            let anchor = point(48)
            let x = anchor.x - w * (1 - inward.dx) / 2
            let y = anchor.y - h * (1 - inward.dy) / 2
            label.frame = CGRect(x: max(10, min(x, bounds.width - w - 10)),
                                 y: max(10, min(y, bounds.height - h - 10)), width: w, height: h)

        }
    }

    func makeUIView(context: Context) -> Overlay { Overlay() }
    func updateUIView(_ view: Overlay, context: Context) {
        view.apply(theme)
    }
}
