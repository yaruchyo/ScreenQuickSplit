import AppKit
import SessionCore

final class SessionComposite: NSView {
    var privateFirst = false { didSet { needsLayout = true } }
    var resolved: Geometry.Resolved? { didSet { needsLayout = true } }
    var feeds: [SessionFeed] = [] {
        didSet {
            oldValue.forEach { $0.layer.removeFromSuperlayer() }
            feeds.forEach { layer?.addSublayer($0.layer) }
            needsLayout = true
        }
    }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) unavailable") }
    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let rectangles = SessionDesktopLayout.compositionRects(
            in: bounds, split: feeds.count == 2, privateFirst: privateFirst,
            resolved: resolved)
        for (i, feed) in feeds.enumerated() {
            feed.layer.frame = rectangles[i]
            feed.layer.contentsScale = window?.backingScaleFactor ?? 2
        }
        CATransaction.commit()
    }
}
