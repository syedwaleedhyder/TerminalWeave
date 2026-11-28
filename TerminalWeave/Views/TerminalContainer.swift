import AppKit
import SwiftUI

/// Hosts the selected session's terminal view. All terminal views stay alive in the
/// `AppModel`; switching sessions only swaps which one is attached here, so background
/// agents keep running and nothing is redrawn from scratch.
struct TerminalContainer: NSViewRepresentable {
    let terminal: TerminalSession

    func makeNSView(context: Context) -> ContainerView {
        let container = ContainerView()
        container.show(terminal.view)
        return container
    }

    func updateNSView(_ container: ContainerView, context: Context) {
        container.show(terminal.view)
    }

    final class ContainerView: NSView {
        private weak var current: NSView?

        override var isFlipped: Bool { true }

        func show(_ view: NSView) {
            guard current !== view else { return }
            current?.removeFromSuperview()
            view.removeFromSuperview()
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
                view.trailingAnchor.constraint(equalTo: trailingAnchor),
                view.topAnchor.constraint(equalTo: topAnchor, constant: 4),
                view.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
            current = view
            DispatchQueue.main.async { [weak view] in
                guard let view, let window = view.window else { return }
                window.makeFirstResponder(view)
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let current, let window { window.makeFirstResponder(current) }
        }
    }
}
