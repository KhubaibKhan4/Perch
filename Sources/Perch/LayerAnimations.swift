import AppKit
import SwiftUI

// Endless animations (a working agent's glow, spinners) drawn with Core Animation.
// The render server runs these loops on its own, so Perch's main thread stays idle;
// the same loops in SwiftUI re-render the view tree every frame (~13% CPU while an agent works).

enum LayerAnimations {
    /// Snapshots and promo renders can't capture Core Animation layers, so they draw still versions.
    static var stillFrames = false
}

/// A working agent's spinner: Core Animation live, a still arc in renders.
struct WorkingSpinner: View {
    var color: Color = .white
    var body: some View {
        Group {
            if LayerAnimations.stillFrames {
                Circle().trim(from: 0, to: 0.7).stroke(color, style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
            } else {
                LayerSpinner(color: color)
            }
        }
        .frame(width: 12, height: 12)
    }
}

/// A glowing ring that slowly breathes, for an agent that's working.
struct BreathingRing: NSViewRepresentable {
    let color: Color
    var lineWidth: CGFloat = 1.2
    var active = true

    func makeNSView(context: Context) -> RingView { RingView() }
    func updateNSView(_ view: RingView, context: Context) {
        view.configure(color: NSColor(color), lineWidth: lineWidth, active: active)
    }

    final class RingView: NSView {
        private let ring = CAShapeLayer()
        private var isActive = false

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.masksToBounds = false
            ring.fillColor = nil
            ring.shadowOpacity = 1
            ring.shadowRadius = 4
            ring.shadowOffset = .zero
            layer?.addSublayer(ring)
        }
        required init?(coder: NSCoder) { fatalError() }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func configure(color: NSColor, lineWidth: CGFloat, active: Bool) {
            ring.strokeColor = color.cgColor
            ring.shadowColor = color.cgColor
            ring.lineWidth = lineWidth
            guard active != isActive else { return }
            isActive = active
            ring.removeAllAnimations()
            ring.opacity = active ? 1 : 0
            if active {
                let a = CABasicAnimation(keyPath: "opacity")
                a.fromValue = 1
                a.toValue = 0.3
                a.duration = 0.9
                a.autoreverses = true
                a.repeatCount = .infinity
                a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                ring.add(a, forKey: "breathe")
            }
        }

        override func layout() {
            super.layout()
            let inset = ring.lineWidth / 2
            ring.frame = bounds
            ring.path = CGPath(ellipseIn: bounds.insetBy(dx: inset, dy: inset), transform: nil)
            ring.shadowPath = ring.path?.copy(strokingWithWidth: ring.lineWidth, lineCap: .round, lineJoin: .round, miterLimit: 1)
        }

        // Core Animation drops animations when a layer leaves the window; restart them on return.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil, isActive {
                isActive = false
                configure(color: NSColor(cgColor: ring.strokeColor!) ?? .white, lineWidth: ring.lineWidth, active: true)
            }
        }
    }
}

/// A small spinning arc, in place of SwiftUI's ProgressView spinner.
struct LayerSpinner: NSViewRepresentable {
    var color: Color = .white
    var lineWidth: CGFloat = 1.8

    func makeNSView(context: Context) -> SpinnerView { SpinnerView() }
    func updateNSView(_ view: SpinnerView, context: Context) {
        view.arc.strokeColor = NSColor(color).cgColor
        view.arc.lineWidth = lineWidth
    }

    final class SpinnerView: NSView {
        let arc = CAShapeLayer()

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            arc.fillColor = nil
            arc.lineCap = .round
            arc.strokeStart = 0
            arc.strokeEnd = 0.7
            layer?.addSublayer(arc)
        }
        required init?(coder: NSCoder) { fatalError() }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func layout() {
            super.layout()
            arc.frame = bounds
            let inset = arc.lineWidth / 2
            arc.path = CGPath(ellipseIn: bounds.insetBy(dx: inset, dy: inset), transform: nil)
            spin()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { spin() }
        }

        private func spin() {
            guard arc.animation(forKey: "spin") == nil else { return }
            let a = CABasicAnimation(keyPath: "transform.rotation.z")
            a.fromValue = 0
            a.toValue = -2 * Double.pi
            a.duration = 0.9
            a.repeatCount = .infinity
            arc.add(a, forKey: "spin")
        }
    }
}
