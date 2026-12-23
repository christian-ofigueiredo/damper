import AppKit
import QuartzCore
import SwiftUI

/// Native macOS 27 Liquid Glass menu bar panel (`NSGlassEffectView` on macOS 26/27, `.popover`
/// `NSVisualEffectView` fallback on macOS 15) with Core Animation opening for 120 Hz ProMotion
/// smoothness — avoiding NSPopover's main-thread frame jitter while keeping native glass refraction.
@MainActor
final class GlassMenuPanel: NSObject {
    /// Concentric outer corner radius: 12 pt inner card + 16 pt outer padding = 28 pt.
    static let radius: CGFloat = 28
    private static let sideShadowRoom: CGFloat = 48
    private static let bottomShadowRoom: CGFloat = 60
    private static let topRoom: CGFloat = 1
    private static let arrowHeight: CGFloat = 12
    private static let arrowHalf: CGFloat = 18
    private static let menuBarGap: CGFloat = 2

    private let panel: DamperKeyPanel
    private let host: NSHostingController<AnyView>
    private let stage = NSView()
    private let glassHolder = NSView()
    private let glassMask = CAShapeLayer()
    private let glassContent = NSView()
    /// Sits between the glass and the text: glass alone takes the brightness of whatever is behind it, and
    /// Light Mode over a dark window ended up as black text on grey.
    private let legibilityBacking = NSView()
    private var glassEffectView: NSView?
    private let shadowLayer = CALayer()
    private let edgeShadowLayer = CALayer()
    private let shadowMask = CAShapeLayer()
    private let edgeShadowMask = CAShapeLayer()
    private let rim = PanelRimView()

    private var monitors: [Any] = []
    private var spaceObserver: NSObjectProtocol?
    private var sizeObservation: NSKeyValueObservation?
    private var measuredContentSize: CGSize = .zero
    private var pendingLayoutScheduled = false
    private weak var anchor: NSView?
    private var arrowTipX: CGFloat?
    private var closing = false
    private var warming = false
    private var previousApp: NSRunningApplication?

    var onClose: (() -> Void)?
    var isShown: Bool { panel.isVisible && !closing && !warming }
    var window: NSWindow { panel }

    init(rootView: AnyView) {
        self.host = NSHostingController(rootView: rootView)
        self.host.sizingOptions = .preferredContentSize
        self.panel = DamperKeyPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        super.init()

        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        // In this order: isFloatingPanel resets the level, and other apps' palettes then cover the panel.
        panel.isFloatingPanel = true
        panel.level = .popUpMenu
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.onCancel = { [weak self] in self?.close() }

        stage.wantsLayer = true
        panel.contentView = stage

        shadowLayer.shadowColor = NSColor.black.cgColor
        shadowLayer.shadowOpacity = 0.28
        shadowLayer.shadowRadius = 22
        shadowLayer.shadowOffset = CGSize(width: 0, height: -10)
        shadowMask.fillRule = .evenOdd
        shadowLayer.mask = shadowMask
        stage.layer?.addSublayer(shadowLayer)

        edgeShadowLayer.shadowColor = NSColor.black.cgColor
        edgeShadowLayer.shadowOpacity = 0.24
        edgeShadowLayer.shadowRadius = 4
        edgeShadowLayer.shadowOffset = CGSize(width: 0, height: -1.5)
        edgeShadowMask.fillRule = .evenOdd
        edgeShadowLayer.mask = edgeShadowMask
        stage.layer?.addSublayer(edgeShadowLayer)

        legibilityBacking.wantsLayer = true
        glassContent.addSubview(legibilityBacking)
        glassContent.addSubview(host.view)

        let glass: NSView
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let v = NSGlassEffectView()
            v.cornerRadius = 0
            v.style = .regular
            v.contentView = glassContent
            glass = v
        } else {
            let v = NSVisualEffectView()
            v.material = .popover
            v.blendingMode = .behindWindow
            v.state = .active
            glassContent.autoresizingMask = [.width, .height]
            v.addSubview(glassContent)
            glass = v
        }
        #else
        let v = NSVisualEffectView()
        v.material = .popover
        v.blendingMode = .behindWindow
        v.state = .active
        glassContent.autoresizingMask = [.width, .height]
        v.addSubview(glassContent)
        glass = v
        #endif
        self.glassEffectView = glass
        glass.autoresizingMask = [.width, .height]

        glassHolder.wantsLayer = true
        glassHolder.layer?.mask = glassMask
        glassHolder.addSubview(glass)
        stage.addSubview(glassHolder)
        stage.addSubview(rim)

        sizeObservation = host.observe(\.preferredContentSize, options: [.new]) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.scheduleLayout(keepTop: true) }
        }
    }

    /// Driven directly by SwiftUI `.onGeometryChange` so the panel always tracks exact view size
    /// even when `NSHostingController.preferredContentSize` KVO does not fire on subview swaps.
    func updateMeasuredContentSize(_ newSize: CGSize) {
        guard newSize.width > 100, newSize.height > 100 else { return }
        let dw = abs(newSize.width - measuredContentSize.width)
        let dh = abs(newSize.height - measuredContentSize.height)
        guard dw > 0.5 || dh > 0.5 else { return }
        measuredContentSize = newSize
        scheduleLayout(keepTop: true)
    }

    private func scheduleLayout(keepTop: Bool) {
        guard !pendingLayoutScheduled else { return }
        pendingLayoutScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pendingLayoutScheduled = false
            self.layout(keepTop: keepTop)
        }
    }

    func prewarm(below view: NSView) {
        anchor = view
        host.view.layoutSubtreeIfNeeded()
        layout(keepTop: false)
        warming = true
        stage.layer?.opacity = 0.01
        panel.orderFrontRegardless()
        panel.displayIfNeeded()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.warming else { return }
            self.warming = false
            self.panel.orderOut(nil)
        }
    }

    func show(below view: NSView, takeFocus: Bool = true) {
        anchor = view
        closing = false
        warming = false
        stage.layer?.removeAllAnimations()
        host.view.layoutSubtreeIfNeeded()
        layout(keepTop: false)
        panel.alphaValue = 1

        if takeFocus {
            let front = NSWorkspace.shared.frontmostApplication
            if front?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                previousApp = front
            } else {
                previousApp = nil
            }
            NSApp.activate()
            panel.makeKeyAndOrderFront(nil)
        } else {
            panel.orderFrontRegardless()
        }

        animate(appearing: true)
        installMonitors()
    }

    /// Shows the panel positioned at a fixed screen point for non-intrusive visual checks.
    func showForCheck(on screen: NSScreen, appearance: NSAppearance.Name) {
        closing = false
        warming = false
        panel.appearance = NSAppearance(named: appearance)
        host.view.layoutSubtreeIfNeeded()
        let size = resolvedContentSize(maxHeight: screen.visibleFrame.height - 40)
        let arrow = Self.arrowHeight
        let frameSize = NSSize(
            width: size.width + Self.sideShadowRoom * 2,
            height: Self.bottomShadowRoom + size.height + arrow + Self.topRoom
        )
        let vis = screen.visibleFrame
        let origin = NSPoint(
            x: vis.midX - frameSize.width / 2,
            y: vis.midY - frameSize.height / 2
        )
        arrowTipX = size.width / 2
        panel.setFrame(NSRect(origin: origin, size: frameSize), display: true)
        applyStageGeometry(contentSize: size, frameSize: frameSize, tipX: size.width / 2)
        stage.layer?.opacity = 1
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        panel.displayIfNeeded()
    }

    /// Re-measures and re-applies geometry cleanly (used by check mode after live state transitions).
    func relayoutNow(keepTop: Bool = true) {
        host.view.layoutSubtreeIfNeeded()
        layout(keepTop: keepTop)
        panel.displayIfNeeded()
    }

    /// Closes the glass menu panel.
    /// Pass `restoreFocus: false, immediate: true` when transitioning straight into another Damper window
    /// (such as History or Settings) so the fade completion can never re-activate the previous app over it.
    func close(restoreFocus: Bool = true, immediate: Bool = false) {
        guard !warming else { return }
        if !restoreFocus {
            previousApp = nil
        }

        if immediate {
            let wasShown = panel.isVisible || closing
            closing = false
            removeMonitors()
            stage.layer?.removeAllAnimations()
            stage.layer?.opacity = 0
            panel.orderOut(nil)
            previousApp = nil
            if wasShown {
                onClose?()
            }
            return
        }

        guard panel.isVisible, !closing else { return }
        closing = true
        removeMonitors()
        let shouldRestore = restoreFocus
        animate(appearing: false) { [weak self] in
            guard let self, self.closing else { return }
            self.panel.orderOut(nil)
            self.closing = false
            let hasOtherVisibleDamperWindow = NSApp.windows.contains { win in
                win !== self.panel && win.isVisible && !(win is NSPanel) && win.level == .normal
            }
            if shouldRestore, !hasOtherVisibleDamperWindow, NSApp.isActive,
               let prev = self.previousApp, !prev.isTerminated {
                prev.activate()
            }
            self.previousApp = nil
            self.onClose?()
        }
    }

    // MARK: - Layout

    private func resolvedContentSize(maxHeight: CGFloat? = nil) -> NSSize {
        let fitting = host.view.fittingSize
        let preferred = host.preferredContentSize
        let widthCandidates = [measuredContentSize.width, fitting.width, preferred.width].filter { $0 > 100 }
        let heightCandidates = [measuredContentSize.height, fitting.height, preferred.height].filter { $0 > 100 }
        let width = widthCandidates.first ?? 400
        var height = heightCandidates.max() ?? 620
        if let maxHeight, maxHeight > 240 {
            height = min(height, maxHeight)
        }
        return NSSize(width: ceil(width), height: ceil(height))
    }

    private func layout(keepTop: Bool) {
        host.view.layoutSubtreeIfNeeded()
        let anchorScreen = anchor?.window?.screen ?? panel.screen ?? NSScreen.main
        let maxBodyHeight = anchorScreen.map { $0.visibleFrame.height - Self.arrowHeight - Self.menuBarGap - 24 }
        let size = resolvedContentSize(maxHeight: maxBodyHeight)
        guard size.width > 0, size.height > 0 else { return }

        let arrow = Self.arrowHeight
        let frameSize = NSSize(
            width: size.width + Self.sideShadowRoom * 2,
            height: Self.bottomShadowRoom + size.height + arrow + Self.topRoom
        )

        var origin: NSPoint
        var tipX: CGFloat
        if keepTop, panel.isVisible {
            origin = NSPoint(x: panel.frame.minX, y: panel.frame.maxY - frameSize.height)
            tipX = arrowTipX ?? size.width / 2
        } else if let anchor, let window = anchor.window {
            let rect = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
            let visible = (window.screen ?? NSScreen.main)?.visibleFrame ?? rect
            var x = rect.midX - size.width / 2
            x = min(max(x, visible.minX + 8), visible.maxX - 8 - size.width)
            let tip = min(rect.minY, visible.maxY) - Self.menuBarGap
            origin = NSPoint(x: x - Self.sideShadowRoom, y: tip + Self.topRoom - frameSize.height)
            let limit = Self.radius + Self.arrowHalf
            tipX = min(max(rect.midX - x, limit), size.width - limit)
        } else {
            origin = panel.frame.origin
            tipX = arrowTipX ?? size.width / 2
        }

        arrowTipX = tipX
        panel.setFrame(NSRect(origin: origin, size: frameSize), display: true)
        applyStageGeometry(contentSize: size, frameSize: frameSize, tipX: tipX)
    }

    private func applyStageGeometry(contentSize size: NSSize, frameSize: NSSize, tipX: CGFloat) {
        let arrow = Self.arrowHeight
        stage.frame = NSRect(origin: .zero, size: frameSize)

        let glassRect = NSRect(
            x: Self.sideShadowRoom,
            y: Self.bottomShadowRoom,
            width: size.width,
            height: size.height + arrow
        )
        glassHolder.frame = glassRect
        glassHolder.subviews.first?.frame = glassHolder.bounds
        glassContent.frame = glassHolder.bounds
        legibilityBacking.frame = glassContent.bounds
        host.view.frame = NSRect(x: 0, y: 0, width: size.width, height: size.height)

        let shape = Self.outline(width: size.width, body: size.height, tipX: tipX)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        glassMask.frame = glassHolder.bounds
        glassMask.path = shape

        var move = CGAffineTransform(translationX: glassRect.minX, y: glassRect.minY)
        let placed = shape.copy(using: &move)!
        let outside = CGMutablePath()
        outside.addRect(stage.bounds)
        outside.addPath(placed)

        shadowLayer.frame = stage.bounds
        shadowLayer.shadowPath = placed
        shadowMask.frame = stage.bounds
        shadowMask.path = outside

        edgeShadowLayer.frame = stage.bounds
        edgeShadowLayer.shadowPath = placed
        edgeShadowMask.frame = stage.bounds
        edgeShadowMask.path = outside

        rim.frame = glassRect
        rim.shape.path = shape
        let dark = panel.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        legibilityBacking.layer?.backgroundColor = Self.backing(dark: dark).cgColor
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), let gv = glassEffectView as? NSGlassEffectView {
            // Keep Light Mode glass luminous and legible even when opened over dark apps/wallpapers.
            gv.tintColor = dark ? nil : NSColor.white.withAlphaComponent(0.55)
        }
        #endif
        rim.shape.strokeColor = (dark ? NSColor.white.withAlphaComponent(0.16) : NSColor.black.withAlphaComponent(0.14)).cgColor
        CATransaction.commit()
    }

    static func backing(dark: Bool) -> NSColor {
        dark ? NSColor(white: 0.12, alpha: 0.62) : NSColor(white: 0.97, alpha: 0.78)
    }

    private static func outline(width w: CGFloat, body h: CGFloat, tipX ax: CGFloat) -> CGPath {
        let r = radius
        let a = arrowHalf
        let p = CGMutablePath()
        p.move(to: CGPoint(x: r, y: 0))
        p.addLine(to: CGPoint(x: w - r, y: 0))
        p.addArc(tangent1End: CGPoint(x: w, y: 0), tangent2End: CGPoint(x: w, y: r), radius: r)
        p.addLine(to: CGPoint(x: w, y: h - r))
        p.addArc(tangent1End: CGPoint(x: w, y: h), tangent2End: CGPoint(x: w - r, y: h), radius: r)
        p.addLine(to: CGPoint(x: ax + a, y: h))
        p.addQuadCurve(to: CGPoint(x: ax + a * 0.55, y: h + 3.0), control: CGPoint(x: ax + a * 0.72, y: h))
        p.addLine(to: CGPoint(x: ax + 3.0, y: h + 10.6))
        p.addQuadCurve(to: CGPoint(x: ax - 3.0, y: h + 10.6), control: CGPoint(x: ax, y: h + arrowHeight + 1.0))
        p.addLine(to: CGPoint(x: ax - a * 0.55, y: h + 3.0))
        p.addQuadCurve(to: CGPoint(x: ax - a, y: h), control: CGPoint(x: ax - a * 0.72, y: h))
        p.addLine(to: CGPoint(x: r, y: h))
        p.addArc(tangent1End: CGPoint(x: 0, y: h), tangent2End: CGPoint(x: 0, y: h - r), radius: r)
        p.addLine(to: CGPoint(x: 0, y: r))
        p.addArc(tangent1End: CGPoint(x: 0, y: 0), tangent2End: CGPoint(x: r, y: 0), radius: r)
        p.closeSubpath()
        return p
    }

    // MARK: - Animation

    private func animate(appearing: Bool, completion: (() -> Void)? = nil) {
        guard let layer = stage.layer else {
            completion?()
            return
        }
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let duration: CFTimeInterval = appearing ? (reduced ? 0.14 : 0.20) : 0.12
        let curve = CAMediaTimingFunction(controlPoints: 0.2, 0, 0, 1)

        let running = layer.animation(forKey: "fade") != nil
        let fromOpacity = running ? (layer.presentation()?.opacity ?? 0) : (appearing ? 0 : 1)

        CATransaction.begin()
        CATransaction.setCompletionBlock { completion?() }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = fromOpacity
        fade.toValue = appearing ? 1 : 0
        fade.duration = duration
        fade.timingFunction = curve
        layer.opacity = appearing ? 1 : 0
        layer.add(fade, forKey: "fade")

        if appearing && !reduced {
            let drop = CABasicAnimation(keyPath: "transform.translation.y")
            drop.fromValue = 6
            drop.toValue = 0
            drop.duration = duration
            drop.timingFunction = curve
            layer.add(drop, forKey: "drop")
        }
        CATransaction.commit()
    }

    // MARK: - Outside click dismissal

    private func installMonitors() {
        removeMonitors()
        if let global = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown], handler: { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.clickIsOnAnchor() else { return }
                self.close()
            }
        }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return }
                let isStatusBarWindow = event.window.map {
                    String(describing: type(of: $0)).contains("StatusBar")
                } ?? false
                if event.window !== self.panel,
                   event.window !== self.anchor?.window,
                   !isStatusBarWindow,
                   !self.clickIsOnAnchor() {
                    self.close()
                }
            }
            return event
        }) {
            monitors.append(local)
        }
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
    }

    private func clickIsOnAnchor() -> Bool {
        guard let anchor, let window = anchor.window else { return false }
        let rect = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        return rect.insetBy(dx: -4, dy: -4).contains(NSEvent.mouseLocation)
    }

    private func removeMonitors() {
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors.removeAll()
        if let spaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver)
        }
        spaceObserver = nil
    }
}

final class PanelRimView: NSView {
    let shape = CAShapeLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        shape.fillColor = nil
        shape.lineWidth = 1
        layer?.addSublayer(shape)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        shape.frame = bounds
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class DamperKeyPanel: NSPanel {
    var onCancel: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}
