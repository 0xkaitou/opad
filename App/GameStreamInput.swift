import Foundation
import SwiftUI
import UIKit
import AVFoundation
import GameController

// MARK: - 120 Hz Bluetooth Gamepad Monitor (DualSense / Xbox / MFi)

/// Observes `GCController` connections and samples `extendedGamepad` at up to 120 Hz,
/// emitting `OPS1.GamepadState` updates whenever state changes (plus a 50 ms heartbeat).
@MainActor final class GameStreamGamepadMonitor {
    var onStateChange: ((OPS1.GamepadState) -> Void)?
    var onControllerCountChange: ((Int) -> Void)?

    private var active = false
    private var displayLink: CADisplayLink?
    private var lastState = OPS1.GamepadState()
    private var lastSendTime: CFTimeInterval = 0
    private var connectObserver: NSObjectProtocol?
    private var disconnectObserver: NSObjectProtocol?

    init() {
        connectObserver = NotificationCenter.default.addObserver(
            forName: .GCControllerDidConnect,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshControllers()
            }
        }
        disconnectObserver = NotificationCenter.default.addObserver(
            forName: .GCControllerDidDisconnect,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshControllers()
            }
        }
    }

    deinit {
        if let connectObserver { NotificationCenter.default.removeObserver(connectObserver) }
        if let disconnectObserver { NotificationCenter.default.removeObserver(disconnectObserver) }
        displayLink?.invalidate()
    }

    func start() {
        active = true
        lastState = OPS1.GamepadState()
        lastSendTime = 0
        refreshControllers()
    }

    func stop() {
        active = false
        stopDisplayLink()
    }

    private func refreshControllers() {
        let count = GCController.controllers().filter { $0.extendedGamepad != nil }.count
        onControllerCountChange?(count)
        guard active else {
            stopDisplayLink()
            return
        }
        if count > 0 {
            startDisplayLinkIfNeeded()
        } else {
            stopDisplayLink()
            // Send a neutral frame when the last controller disconnects so sticks/buttons never stick.
            if lastState != OPS1.GamepadState() {
                lastState = OPS1.GamepadState()
                onStateChange?(lastState)
            }
        }
    }

    private func startDisplayLinkIfNeeded() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(sampleTick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func sampleTick(_ link: CADisplayLink) {
        guard active,
              let pad = GCController.controllers().compactMap(\.extendedGamepad).first else {
            return
        }
        let sampled = Self.read(pad)
        let now = link.timestamp
        if sampled != lastState || (now - lastSendTime) >= 0.05 {
            lastState = sampled
            lastSendTime = now
            onStateChange?(sampled)
        }
    }

    static func read(_ pad: GCExtendedGamepad) -> OPS1.GamepadState {
        var buttons: OPS1.GamepadButtons = []
        if pad.buttonA.isPressed { buttons.insert(.a) }
        if pad.buttonB.isPressed { buttons.insert(.b) }
        if pad.buttonX.isPressed { buttons.insert(.x) }
        if pad.buttonY.isPressed { buttons.insert(.y) }
        if pad.leftShoulder.isPressed { buttons.insert(.lb) }
        if pad.rightShoulder.isPressed { buttons.insert(.rb) }
        if pad.buttonOptions?.isPressed == true { buttons.insert(.back) }
        if pad.buttonMenu.isPressed { buttons.insert(.start) }
        if pad.buttonHome?.isPressed == true { buttons.insert(.guide) }
        if pad.leftThumbstickButton?.isPressed == true { buttons.insert(.ls) }
        if pad.rightThumbstickButton?.isPressed == true { buttons.insert(.rs) }
        if pad.dpad.up.isPressed { buttons.insert(.up) }
        if pad.dpad.down.isPressed { buttons.insert(.down) }
        if pad.dpad.left.isPressed { buttons.insert(.left) }
        if pad.dpad.right.isPressed { buttons.insert(.right) }

        return OPS1.GamepadState(
            buttons: buttons,
            lt: quantizeTrigger(pad.leftTrigger.value),
            rt: quantizeTrigger(pad.rightTrigger.value),
            lx: quantizeAxis(pad.leftThumbstick.xAxis.value),
            ly: quantizeAxis(pad.leftThumbstick.yAxis.value),
            rx: quantizeAxis(pad.rightThumbstick.xAxis.value),
            ry: quantizeAxis(pad.rightThumbstick.yAxis.value)
        )
    }

    private static func quantizeTrigger(_ value: Float) -> UInt8 {
        let clamped = max(0, min(1, value))
        return UInt8((clamped * 255.0).rounded())
    }

    private static func quantizeAxis(_ value: Float) -> Int16 {
        let clamped = max(-1, min(1, value))
        return Int16((clamped * 32767.0).rounded())
    }
}

// MARK: - Full-Bleed Hardware Video Surface + Pointer/Touch Input

/// Hosts `AVSampleBufferDisplayLayer` full-bleed and translates iPadOS touch, trackpad hover,
/// drag, click, and scroll gestures into `OPS1` mouse events.
final class GameStreamSurfaceView: UIView, UIGestureRecognizerDelegate {
    private weak var videoLayer: AVSampleBufferDisplayLayer?
    var onFocus: (() -> Void)?
    var onMouseAbs: ((UInt16, UInt16, OPS1.MouseButtons) -> Void)?
    var onMouseRel: ((Int16, Int16, Int16, OPS1.MouseButtons) -> Void)?

    private var lastPanPoint: CGPoint = .zero
    private var lastScrollY: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        isMultipleTouchEnabled = true
        installGestures()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func attach(_ layer: AVSampleBufferDisplayLayer) {
        if videoLayer === layer, layer.superlayer === self.layer {
            updateVideoFrame()
            return
        }
        videoLayer?.removeFromSuperlayer()
        layer.removeFromSuperlayer()
        layer.videoGravity = .resizeAspect
        layer.backgroundColor = UIColor.black.cgColor
        self.layer.insertSublayer(layer, at: 0)
        self.videoLayer = layer
        updateVideoFrame()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateVideoFrame()
    }

    private func updateVideoFrame() {
        guard let videoLayer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        videoLayer.frame = bounds
        CATransaction.commit()
    }

    private func installGestures() {
        // Single tap -> left click at normalized coordinates.
        let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap(_:)))
        singleTap.numberOfTapsRequired = 1
        singleTap.numberOfTouchesRequired = 1
        addGestureRecognizer(singleTap)

        // Two-finger tap -> right click.
        let rightTap = UITapGestureRecognizer(target: self, action: #selector(handleRightTap(_:)))
        rightTap.numberOfTapsRequired = 1
        rightTap.numberOfTouchesRequired = 2
        addGestureRecognizer(rightTap)

        // Single-finger drag -> relative mouse motion with left button held.
        let drag = UIPanGestureRecognizer(target: self, action: #selector(handleDrag(_:)))
        drag.minimumNumberOfTouches = 1
        drag.maximumNumberOfTouches = 1
        drag.allowedScrollTypesMask = []
        addGestureRecognizer(drag)

        // Two-finger scroll / trackpad two-finger scroll -> mouse wheel.
        let scroll = UIPanGestureRecognizer(target: self, action: #selector(handleScroll(_:)))
        scroll.minimumNumberOfTouches = 2
        scroll.maximumNumberOfTouches = 2
        scroll.allowedScrollTypesMask = [.continuous, .discrete]
        scroll.delegate = self
        addGestureRecognizer(scroll)

        // iPad trackpad / mouse pointer hover -> absolute pointer move without click.
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:)))
        addGestureRecognizer(hover)
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        false
    }

    @objc private func handleSingleTap(_ gr: UITapGestureRecognizer) {
        onFocus?()
        let (x, y) = normalized(gr.location(in: self))
        onMouseAbs?(x, y, .left)
        onMouseAbs?(x, y, [])
    }

    @objc private func handleRightTap(_ gr: UITapGestureRecognizer) {
        onFocus?()
        let (x, y) = normalized(gr.location(in: self))
        onMouseAbs?(x, y, .right)
        onMouseAbs?(x, y, [])
    }

    @objc private func handleDrag(_ gr: UIPanGestureRecognizer) {
        let pt = gr.location(in: self)
        switch gr.state {
        case .began:
            onFocus?()
            lastPanPoint = pt
            let (x, y) = normalized(pt)
            onMouseAbs?(x, y, .left)
        case .changed:
            let dx = clampI16((pt.x - lastPanPoint.x) * contentScaleFactor)
            let dy = clampI16((pt.y - lastPanPoint.y) * contentScaleFactor)
            lastPanPoint = pt
            if dx != 0 || dy != 0 {
                onMouseRel?(dx, dy, 0, .left)
            }
        case .ended, .cancelled:
            let (x, y) = normalized(pt)
            onMouseAbs?(x, y, [])
        default:
            break
        }
    }

    @objc private func handleScroll(_ gr: UIPanGestureRecognizer) {
        let translation = gr.translation(in: self)
        switch gr.state {
        case .began:
            onFocus?()
            lastScrollY = translation.y
        case .changed:
            let dy = translation.y - lastScrollY
            lastScrollY = translation.y
            let wheel = clampI16(dy * 2.0)
            if wheel != 0 {
                onMouseRel?(0, 0, wheel, [])
            }
        default:
            break
        }
    }

    @objc private func handleHover(_ gr: UIHoverGestureRecognizer) {
        guard gr.state == .began || gr.state == .changed else { return }
        let (x, y) = normalized(gr.location(in: self))
        onMouseAbs?(x, y, [])
    }

    private func normalized(_ point: CGPoint) -> (UInt16, UInt16) {
        let w = max(1, bounds.width)
        let h = max(1, bounds.height)
        let nx = max(0, min(1, point.x / w))
        let ny = max(0, min(1, point.y / h))
        return (UInt16((nx * 65535.0).rounded()), UInt16((ny * 65535.0).rounded()))
    }

    private func clampI16(_ value: CGFloat) -> Int16 {
        let rounded = Int(value.rounded())
        return Int16(max(Int(Int16.min), min(Int(Int16.max), rounded)))
    }
}

struct GameStreamVideoView: UIViewRepresentable {
    let displayLayer: AVSampleBufferDisplayLayer
    let onFocus: () -> Void
    let onMouseAbs: (UInt16, UInt16, OPS1.MouseButtons) -> Void
    let onMouseRel: (Int16, Int16, Int16, OPS1.MouseButtons) -> Void

    func makeUIView(context: Context) -> GameStreamSurfaceView {
        let view = GameStreamSurfaceView()
        view.attach(displayLayer)
        view.onFocus = onFocus
        view.onMouseAbs = onMouseAbs
        view.onMouseRel = onMouseRel
        return view
    }

    func updateUIView(_ uiView: GameStreamSurfaceView, context: Context) {
        uiView.attach(displayLayer)
        uiView.onFocus = onFocus
        uiView.onMouseAbs = onMouseAbs
        uiView.onMouseRel = onMouseRel
    }
}
