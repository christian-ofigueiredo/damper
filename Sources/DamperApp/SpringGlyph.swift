import AppKit
import DamperCore
import SwiftUI

/// The app icon's spring at menu bar size (App Icons - Design.sketch, page Menu Bar, "Damper calm",
/// "pressed" and "at the stop"): the harder the Mac draws, the further the spring is pressed together.
/// Both ends move, so its middle stays on the middle of the digits beside it. All three states have the same corners, so one can turn into another.
struct SpringGlyph: Equatable {
    /// x, y (down) and radius of every corner, four to a part: terminal, top, three coils, bottom.
    private var corners: [SIMD3<Double>]

    init(_ severity: PowerSeverity) {
        corners = switch severity {
        case .calm: Self.spring(terminal: 1, topEnd: (4.25, 5.35), coils: [(6.268, 5.332), (8.918, 7.982), (11.568, 10.633)],
                                coil: 1.65, bottom: (14.3, 13.2), base: 16)
        case .elevated: Self.spring(terminal: 2.5, topEnd: (5.75, 6.85), coils: [(7.317, 6.383), (9.367, 8.432), (11.417, 10.482)],
                                    coil: 1.5, bottom: (13.55, 12.45), base: 15)
        case .high: Self.spring(terminal: 3.5, topEnd: (6.4, 7.35), coils: [(7.779, 6.971), (9.429, 8.621), (11.079, 10.271)],
                                coil: 1.15, bottom: (12.8, 11.85), base: 14)
        }
    }

    private static func spring(terminal y: Double, topEnd: (right: Double, left: Double), coils: [(left: Double, right: Double)],
                               coil thickness: Double, bottom: (left: Double, right: Double), base: Double) -> [SIMD3<Double>] {
        var all: [SIMD3<Double>] = [[7, y, 0.7], [11, y, 0.7], [11, y + 2.5, 0.7], [7, y + 2.5, 0.7],
                                    [4, y + 1.5, 1.6], [14, y + 1.5, 1.6], [14, topEnd.right, 0.45], [4, topEnd.left, 0.45]]
        for c in coils {
            all += [[4.75, c.left, 0.45], [13.25, c.right, 0.45], [13.25, c.right + thickness, 0.45], [4.75, c.left + thickness, 0.45]]
        }
        return all + [[4, bottom.left, 0.45], [14, bottom.right, 0.45], [14, base, 1.6], [4, base, 1.6]]
    }

    /// The spring part of the way (0 … 1) to another state.
    func blended(to end: SpringGlyph, _ part: Double) -> SpringGlyph {
        var glyph = self
        glyph.corners = zip(corners, end.corners).map { $0 + ($1 - $0) * part }
        return glyph
    }

    /// Adds a part with rounded corners. Where a side is too short for both of its curves, they share it,
    /// as in Sketch: otherwise they would cross and leave a spur.
    private static func add(_ part: [SIMD3<Double>], to path: CGMutablePath) {
        let points = part.map { CGPoint(x: $0.x, y: $0.y) }
        func side(_ i: Int) -> (dx: Double, dy: Double, length: Double) {
            let a = points[i % 4], b = points[(i + 1) % 4]
            return (b.x - a.x, b.y - a.y, hypot(b.x - a.x, b.y - a.y))
        }
        // How far along its sides a corner's curve reaches, for its radius.
        let reach = (0..<4).map { i -> Double in
            let before = side(i + 3), after = side(i)
            let cosine = -(before.dx * after.dx + before.dy * after.dy) / (before.length * after.length)
            return part[i].z * ((1 + cosine) / (1 - cosine)).squareRoot()
        }
        let room = (0..<4).map { i in min(1, side(i).length / (reach[i] + reach[(i + 1) % 4])) }
        path.move(to: CGPoint(x: (points[3].x + points[0].x) / 2, y: (points[3].y + points[0].y) / 2))
        for i in 0..<4 {
            path.addArc(tangent1End: points[i], tangent2End: points[(i + 1) % 4], radius: part[i].z * min(room[i], room[(i + 3) % 4]))
        }
        path.closeSubpath()
    }

    /// A template image, so the menu bar gives it its colour.
    var image: NSImage {
        let path = CGMutablePath()
        for first in stride(from: 0, to: corners.count, by: 4) { Self.add(Array(corners[first..<first + 4]), to: path) }
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.setFillColor(.black)
            context.addPath(path)
            context.fillPath()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Damper"
        return image
    }
}

/// Keeps the menu bar's spring in step with the severity. It moves only when the severity changes and
/// does nothing once it has arrived.
@MainActor
final class SpringIcon {
    private weak var button: NSStatusBarButton?
    private var glyph: SpringGlyph
    private var severity: PowerSeverity
    private var moving: Task<Void, Never>?

    init(button: NSStatusBarButton, severity: PowerSeverity) {
        self.button = button
        self.severity = severity
        glyph = SpringGlyph(severity)
        button.image = glyph.image
    }

    func show(_ next: PowerSeverity) {
        guard next != severity else { return }
        severity = next
        moving?.cancel()
        moving = nil
        let start = glyph, end = SpringGlyph(next)
        guard !Motion.reduced, CGDisplayIsAsleep(CGMainDisplayID()) == 0 else { return set(end) }

        let move = Spring(duration: 0.35, bounce: 0), began = ProcessInfo.processInfo.systemUptime
        moving = Task { [weak self] in
            var part = 0.0
            while part < 0.995 {
                try? await Task.sleep(for: .milliseconds(16))
                guard let self, !Task.isCancelled else { return }
                part = move.value(target: 1.0, time: ProcessInfo.processInfo.systemUptime - began)
                self.set(part < 0.995 ? start.blended(to: end, part) : end)
            }
            self?.moving = nil
        }
    }

    private func set(_ glyph: SpringGlyph) {
        self.glyph = glyph
        button?.image = glyph.image
    }
}
