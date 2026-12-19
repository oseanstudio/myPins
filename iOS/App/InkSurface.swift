// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import UIKit

struct InkSurface: UIViewRepresentable {
    let finger: Bool
    let sample: (CGPoint, CGFloat) -> Void
    let finish: (Bool) -> Void
    let pan: (CGPoint) -> Void
    let zoom: (CGFloat, CGPoint) -> Void

    func makeUIView(context: Context) -> Surface { Surface(input: self) }
    func updateUIView(_ view: Surface, context: Context) { view.input = self }

    final class Surface: UIView, UIGestureRecognizerDelegate {
        var input: InkSurface
        private weak var active: UITouch?
        private var navigating = false
        private let movement = UIPanGestureRecognizer()
        private let magnification = UIPinchGestureRecognizer()

        init(input: InkSurface) {
            self.input = input
            super.init(frame: .zero)
            isMultipleTouchEnabled = true
            backgroundColor = .clear
            movement.addTarget(self, action: #selector(moveBoard(_:)))
            movement.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            movement.minimumNumberOfTouches = input.finger ? 2 : 1
            movement.maximumNumberOfTouches = input.finger ? 2 : 1
            magnification.addTarget(self, action: #selector(zoomBoard(_:)))
            movement.delegate = self
            magnification.delegate = self
            addGestureRecognizer(movement)
            addGestureRecognizer(magnification)
        }

        required init?(coder: NSCoder) { nil }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            (gestureRecognizer === movement && otherGestureRecognizer === magnification)
                || (gestureRecognizer === magnification && otherGestureRecognizer === movement)
        }

        @objc private func moveBoard(_ sender: UIPanGestureRecognizer) {
            guard active?.type != .pencil else { return }
            navigating = sender.state == .began || sender.state == .changed
            if navigating {
                input.pan(sender.translation(in: self))
                sender.setTranslation(.zero, in: self)
            }
        }

        @objc private func zoomBoard(_ sender: UIPinchGestureRecognizer) {
            guard active?.type != .pencil else { return }
            navigating = sender.state == .began || sender.state == .changed
            if navigating {
                input.zoom(sender.scale, sender.location(in: self))
                sender.scale = 1
            }
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard !navigating else { return }
            if let pencil = touches.first(where: { $0.type == .pencil }) {
                if active != nil { input.finish(false) }
                active = pencil
            } else if input.finger, active?.type != .pencil {
                guard event?.allTouches?.filter({ $0.type == .direct }).count == 1 else {
                    active = nil
                    input.finish(false)
                    return
                }
                active = touches.first
            }
            if let active, touches.contains(active) { emit(active) }
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let active, touches.contains(active) else { return }
            for sample in event?.coalescedTouches(for: active) ?? [active] { emit(sample) }
        }

        private func emit(_ touch: UITouch) {
            let force = touch.type == .pencil && touch.maximumPossibleForce > 0
                ? 0.55 + min(1, touch.force / touch.maximumPossibleForce) * 1.45 : 1
            input.sample(touch.preciseLocation(in: self), force)
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let active, touches.contains(active) else { return }
            emit(active)
            self.active = nil
            input.finish(true)
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let active, touches.contains(active) else { return }
            self.active = nil
            input.finish(false)
        }
    }
}
