// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import UIKit

/// An explicit Pencil recognizer keeps the stylus independent of finger navigation.
struct CanvasTouches: UIViewRepresentable {
    let tap: (CGPoint) -> Void
    let begin: (CGPoint, Bool) -> Void
    let drag: (CGPoint) -> Void
    let finish: (Bool) -> Void
    let magnify: (CGFloat, CGPoint) -> Void

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isMultipleTouchEnabled = true
        let owner = context.coordinator
        let tap = UITapGestureRecognizer(target: owner, action: #selector(Coordinator.tapped(_:)))
        view.addGestureRecognizer(tap)
        for type in [UITouch.TouchType.pencil, .direct, .indirectPointer] {
            let pan = UIPanGestureRecognizer(target: owner, action: #selector(Coordinator.panned(_:)))
            pan.maximumNumberOfTouches = 1
            pan.allowedTouchTypes = [NSNumber(value: type.rawValue)]
            view.addGestureRecognizer(pan)
        }
        let pinch = UIPinchGestureRecognizer(target: owner, action: #selector(Coordinator.pinched(_:)))
        pinch.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        pinch.delegate = owner
        view.addGestureRecognizer(pinch)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { context.coordinator.input = self }
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var input: CanvasTouches
        private weak var active: UIPanGestureRecognizer?
        private var zooming = false
        init(_ input: CanvasTouches) { self.input = input }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            gestureRecognizer is UIPinchGestureRecognizer && otherGestureRecognizer is UIPanGestureRecognizer
        }

        @objc func tapped(_ sender: UITapGestureRecognizer) {
            input.tap(sender.location(in: sender.view))
        }

        @objc func panned(_ sender: UIPanGestureRecognizer) {
            let point = sender.location(in: sender.view)
            if sender.state == .began, active == nil, !zooming {
                active = sender
                let delta = sender.translation(in: sender.view)
                let pencil = sender.allowedTouchTypes.first?.intValue == UITouch.TouchType.pencil.rawValue
                input.begin(CGPoint(x: point.x - delta.x, y: point.y - delta.y), pencil)
            }
            guard active === sender else { return }
            switch sender.state {
            case .began, .changed: input.drag(point)
            case .ended:
                input.drag(point)
                input.finish(true)
                active = nil
            case .cancelled, .failed:
                input.finish(false)
                active = nil
            default: break
            }
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            active?.allowedTouchTypes.first?.intValue != UITouch.TouchType.pencil.rawValue
        }

        @objc func pinched(_ sender: UIPinchGestureRecognizer) {
            switch sender.state {
            case .began, .changed:
                if active != nil { input.finish(false); active = nil }
                zooming = true
                input.magnify(sender.scale, sender.location(in: sender.view))
                sender.scale = 1
            default: zooming = false
            }
        }
    }
}
