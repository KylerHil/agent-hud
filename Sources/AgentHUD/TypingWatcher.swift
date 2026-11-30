import AppKit
import AgentHUDCore
import ApplicationServices

/// Finds the caret of the text field you're typing in, through Accessibility, so desk pets can treat it like
/// the pointer. Reads run off the main thread with a short timeout (a hung app must never stall the pets), at
/// most every 0.3 s, and only while Agent HUD is trusted; without the permission it does nothing.
@MainActor
final class TypingWatcher {
    /// The caret's x in AppKit global coordinates, while a focused text field sits in the pets' strip.
    private(set) var caretX: CGFloat?
    private let queue = DispatchQueue(label: "agenthud.pets.typing", qos: .userInitiated)
    private var busy = false
    private var last = Date.distantPast

    func poll(band: CGRect) {
        let now = Date()
        guard !busy, now.timeIntervalSince(last) >= 0.3 else { return }
        last = now
        let trusted = AXIsProcessTrusted()
        let front = NSWorkspace.shared.frontmostApplication
        guard trusted, let app = front, app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              let flipHeight = NSScreen.screens.first?.frame.height else {
            Self.debug("trusted=\(trusted) front=\(front?.localizedName ?? "-") (skipped)")
            caretX = nil; return
        }
        busy = true
        let pid = app.processIdentifier, name = app.localizedName ?? "?"
        queue.async { [weak self] in
            let r = Self.read(pid: pid)
            let x = r.flatMap { TypingSpot.spot(field: $0.field, caret: $0.caret, flipHeight: flipHeight, band: band) }
            Self.debug("front=\(name) field=\(r.map { "\($0.field)" } ?? "none") caret=\(r?.caret.map { "\($0)" } ?? "none") band=\(band) → x=\(x.map { "\($0)" } ?? "nil")")
            DispatchQueue.main.async {
                self?.caretX = x
                self?.busy = false
            }
        }
    }

    /// `defaults write com.xeratec.agenthud deskPetsTypingDebug -bool YES` logs each check to
    /// ~/.agenthud/pets-typing.log, to see what Accessibility reports for an app.
    nonisolated private static func debug(_ line: String) {
        guard UserDefaults.standard.bool(forKey: "deskPetsTypingDebug") else { return }
        let url = URL(fileURLWithPath: NSHomeDirectory() + "/.agenthud/pets-typing.log")
        let data = Data("\(Date()) \(line)\n".utf8)
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(data); try? h.close() }
        else { try? data.write(to: url) }
    }

    nonisolated private static let textRoles: Set<String> = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole]

    /// The focused element's frame and caret bounds, when it's a text field.
    nonisolated private static func read(pid: pid_t) -> (field: CGRect, caret: CGRect?)? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &ref) == .success,
              let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        let el = ref as! AXUIElement
        AXUIElementSetMessagingTimeout(el, 0.15)
        let range: CFRange? = value(el, kAXSelectedTextRangeAttribute, .cfRange)
        let role: String? = { var r: CFTypeRef?; AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &r); return r as? String }()
        guard textRoles.contains(role ?? "") || range != nil else { return nil }
        guard let origin: CGPoint = value(el, kAXPositionAttribute, .cgPoint),
              let size: CGSize = value(el, kAXSizeAttribute, .cgSize) else { return nil }
        var caret: CGRect?
        if let range {
            // An empty selection has no width in most apps, so measure the character just before the caret
            // and take its right edge.
            // At the very start, measure the first character and use its left edge.
            let atStart = range.length == 0 && range.location == 0
            let probe = range.length == 0 ? CFRange(location: max(0, range.location - 1), length: 1) : range
            var r = probe
            if let arg = AXValueCreate(.cfRange, &r) {
                var b: CFTypeRef?
                if AXUIElementCopyParameterizedAttributeValue(el, kAXBoundsForRangeParameterizedAttribute as CFString, arg, &b) == .success,
                   let b, CFGetTypeID(b) == AXValueGetTypeID() {
                    var rect = CGRect.zero
                    if AXValueGetValue(b as! AXValue, .cgRect, &rect) {
                        caret = range.length > 0 ? rect
                            : CGRect(x: atStart ? rect.minX : rect.maxX, y: rect.minY, width: 1, height: rect.height)
                    }
                }
            }
        }
        return (CGRect(origin: origin, size: size), caret)
    }

    nonisolated private static func value<T>(_ el: AXUIElement, _ attr: String, _ type: AXValueType) -> T? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &ref) == .success, let ref,
              CFGetTypeID(ref) == AXValueGetTypeID() else { return nil }
        let v = ref as! AXValue
        switch type {
        case .cgPoint: var p = CGPoint.zero; return AXValueGetValue(v, type, &p) ? p as? T : nil
        case .cgSize: var s = CGSize.zero; return AXValueGetValue(v, type, &s) ? s as? T : nil
        case .cfRange: var r = CFRange(); return AXValueGetValue(v, type, &r) ? r as? T : nil
        default: return nil
        }
    }
}
