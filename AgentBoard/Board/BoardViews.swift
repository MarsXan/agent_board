import AppKit
import SwiftUI

/// The board's viewport: pinch or ⌘-scroll to zoom, scroll or drag the background to pan.
final class BoardScrollView: NSScrollView {
    /// Called once, on the next run loop turn after the view lands in a window and has a size.
    var onAttach: (() -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, let callback = onAttach else { return }
        onAttach = nil
        DispatchQueue.main.async(execute: callback)
    }

    override func scrollWheel(with event: NSEvent) {
        guard event.modifierFlags.contains(.command), let documentView else {
            return super.scrollWheel(with: event)
        }
        let delta = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.01 : 0.1)
        setMagnification(magnification * exp(delta), centeredAt: documentView.convert(event.locationInWindow, from: nil))
    }
}

/// The document view the tiles live on. Draws a dot grid and pans when its background is dragged.
final class CanvasView: NSView {
    var onBackgroundMouseDown: (() -> Void)?
    private var panAnchor: NSPoint?

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        Theme.canvas.setFill()
        dirtyRect.fill()

        // Keep dots at least ~18 screen points apart and ~1.6 points wide at any zoom.
        let scale = enclosingScrollView?.magnification ?? 1
        var step: CGFloat = 32
        while step * scale < 18 { step *= 2 }
        let size = max(1, 1.6 / scale)
        let dots = NSBezierPath()
        var x = (dirtyRect.minX / step).rounded(.down) * step
        while x <= dirtyRect.maxX {
            var y = (dirtyRect.minY / step).rounded(.down) * step
            while y <= dirtyRect.maxY {
                dots.appendRect(NSRect(x: x - size / 2, y: y - size / 2, width: size, height: size))
                y += step
            }
            x += step
        }
        Theme.gridDot.setFill()
        dots.fill()
    }

    override func mouseDown(with event: NSEvent) {
        onBackgroundMouseDown?()
        panAnchor = convert(event.locationInWindow, from: nil)
        NSCursor.closedHand.push()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let anchor = panAnchor, let scrollView = enclosingScrollView else { return }
        // Shift the viewport so the canvas point grabbed on mouse-down stays under the cursor.
        let current = convert(event.locationInWindow, from: nil)
        let clip = scrollView.contentView
        clip.scroll(to: NSPoint(x: clip.bounds.minX + anchor.x - current.x, y: clip.bounds.minY + anchor.y - current.y))
        scrollView.reflectScrolledClipView(clip)
    }

    override func mouseUp(with event: NSEvent) {
        guard panAnchor != nil else { return }
        panAnchor = nil
        NSCursor.pop()
    }
}

struct BoardCanvas: NSViewRepresentable {
    let board: BoardController
    var isShown = true

    func makeNSView(context: Context) -> BoardScrollView { board.scrollView }
    func updateNSView(_ nsView: BoardScrollView, context: Context) {
        nsView.isHidden = !isShown
    }
}
