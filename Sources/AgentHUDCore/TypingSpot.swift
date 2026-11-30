import CoreGraphics

/// Where you're typing, as far as desk pets care: the caret of a focused text field that sits down in the pets'
/// strip of the screen. Accessibility reports frames top-left-origin from the main screen's top; pets live in
/// AppKit's bottom-left space, so frames are flipped first.
public enum TypingSpot {
    /// The x (AppKit global coordinates) pets should treat like a pointer, or nil when the field is elsewhere.
    /// - Parameters:
    ///   - field: the focused text field's frame, as Accessibility reports it.
    ///   - caret: the caret's (or the last typed character's) bounds, when the app reports them.
    ///   - flipHeight: the main screen's height, for turning Accessibility frames into AppKit ones.
    ///   - band: the pets' window frame, in AppKit coordinates.
    public static func spot(field: CGRect, caret: CGRect?, flipHeight: CGFloat, band: CGRect) -> CGFloat? {
        guard field.width > 0, field.height > 0 else { return nil }
        let f = flip(field, flipHeight)
        guard f.intersects(band) else { return nil }
        // Some apps answer with an empty or made-up rect; only a caret inside the field counts.
        if let caret, caret != .zero, caret.height > 0 {
            let c = flip(caret, flipHeight)
            if c.midX >= f.minX - 4 && c.midX <= f.maxX + 4 { return c.midX }
        }
        // No caret: where text starts, a little way into the field.
        return f.minX + min(f.width / 2, 60)
    }

    static func flip(_ r: CGRect, _ height: CGFloat) -> CGRect {
        CGRect(x: r.minX, y: height - r.maxY, width: r.width, height: r.height)
    }
}
