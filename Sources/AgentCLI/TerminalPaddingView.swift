import AppKit
import SwiftTerm

/// Holds a Terminal tab's view with a margin of about two characters on every side,
/// painted in the terminal's background color.
final class TerminalPaddingView: NSView {
    let terminal: LocalProcessTerminalView

    init(frame: NSRect, terminal: LocalProcessTerminalView) {
        self.terminal = terminal
        super.init(frame: frame)
        addSubview(terminal)
        update()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Call after the font or background color changes.
    func update() {
        layoutTerminal()
        needsDisplay = true
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        layoutTerminal()
        needsDisplay = true
    }

    private func layoutTerminal() {
        let characterWidth = ("M" as NSString).size(withAttributes: [.font: terminal.font]).width
        let margin = (characterWidth * 2).rounded()
        let frame = bounds.insetBy(dx: margin, dy: margin)
        if terminal.frame != frame { terminal.frame = frame }
    }

    /// Only the margin is painted: a translucent background painted under the terminal
    /// too would show darker there than in the margin.
    override func draw(_ dirtyRect: NSRect) {
        let margin = NSBezierPath(rect: bounds)
        margin.appendRect(terminal.frame)
        margin.windingRule = .evenOdd
        terminal.nativeBackgroundColor.setFill()
        margin.fill()
    }
}
