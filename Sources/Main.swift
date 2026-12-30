import AppKit
import SwiftUI

@main
@MainActor
enum Shengbu {
    static func main() {
        let app = NSApplication.shared
        let delegate = MixerDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
private final class VolumePanel: NSPanel {
    var dismiss: (() -> Void)?
    private var topLeft: NSPoint?
    private var animationTimer: Timer?
    private var pendingHeight: CGFloat?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { dismiss?() }

    func place(at point: NSPoint, height: CGFloat) {
        endResize()
        topLeft = point
        apply(height)
    }

    func endResize() {
        animationTimer?.invalidate()
        animationTimer = nil
        pendingHeight = nil
        topLeft = nil
    }

    // Let SwiftUI finish laying out the new contents before resizing its host.
    // Calling setFrame synchronously inside onChange used the previous height.
    func resizeDown(to height: CGFloat) {
        guard isVisible, topLeft != nil else { return }
        let enqueued = pendingHeight != nil
        pendingHeight = height
        if enqueued { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let target = self.pendingHeight, self.isVisible else { return }
            self.pendingHeight = nil
            self.animateHeight(to: target)
        }
    }

    private func animateHeight(to target: CGFloat) {
        animationTimer?.invalidate()
        animationTimer = nil
        let start = frame.height
        guard abs(start - target) > 1, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            apply(target)
            return
        }
        let began = ProcessInfo.processInfo.systemUptime
        let duration = target > start ? 0.16 : 0.12
        let timer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] clock in
            MainActor.assumeIsolated {
                guard let self, self.isVisible, self.topLeft != nil else { clock.invalidate(); return }
                let t = min(1, (ProcessInfo.processInfo.systemUptime - began) / duration)
                let progress = 1 - (1 - t) * (1 - t) * (1 - t)
                self.apply((start + (target - start) * progress).rounded())
                if t >= 1 { clock.invalidate(); self.animationTimer = nil }
            }
        }
        animationTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func apply(_ height: CGFloat) {
        guard let topLeft else { return }
        let rect = NSRect(x: topLeft.x, y: topLeft.y - height,
                          width: MixerPanel.width, height: height)
        if frame != rect {
            setFrame(rect, display: false, animate: false)
            contentView?.layoutSubtreeIfNeeded()
            invalidateShadow()
        }
    }

    init(root: MixerPanel) {
        let rect = NSRect(x: 0, y: 0, width: MixerPanel.width, height: root.height)
        super.init(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        animationBehavior = .none
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        host.frame = rect
        host.autoresizingMask = [.width, .height]
        if #available(macOS 26, *) {
            let glass = NSGlassEffectView(frame: rect)
            glass.style = .regular
            glass.cornerRadius = 21
            glass.contentView = host
            contentView = glass
        } else {
            let material = NSVisualEffectView(frame: rect)
            material.blendingMode = .behindWindow
            material.material = .popover
            material.state = .active
            material.wantsLayer = true
            material.layer?.cornerRadius = 19
            material.layer?.cornerCurve = .continuous
            material.layer?.masksToBounds = true
            material.addSubview(host)
            contentView = material
        }
    }
}

@MainActor
private final class MixerDelegate: NSObject, NSApplicationDelegate {
    private let model = MixerModel()
    private let chrome = ChromeWindows()
    private let movies = QuickTimeWindows()
    private let state = PanelState()
    private var panel: VolumePanel!
    private var root: MixerPanel!
    private var status: NSStatusItem!
    private var statusLabel = ""
    private var quitting = false
    private var mouseMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        guard let button = status.button else { NSApp.terminate(nil); return }
        let image = NSImage(systemSymbolName: "slider.vertical.3", accessibilityDescription: "声部")?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .semibold))
        image?.isTemplate = true
        button.image = image
        if image == nil { button.title = "声" }
        button.target = self
        button.action = #selector(clicked(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.setAccessibilityLabel("声部，应用和窗口音量")
        model.onTick = { [weak self] in
            guard let self else { return }
            self.chrome.expire()
            if self.panel?.isVisible == true && self.state.page == .windows && self.state.quickTime && self.movies.error == nil {
                self.movies.refresh()
            }
        }
        model.onChange = { [weak self] in self?.updateLabel() }
        model.start()
        root = MixerPanel(model: model, chrome: chrome, movies: movies, state: state)
        panel = VolumePanel(root: root)
        panel.dismiss = { [weak self] in self?.hidePanel() }
        state.resize = { [weak self] height in self?.panel.resizeDown(to: height) }
        updateLabel()
        if !UserDefaults.standard.bool(forKey: "hasShownPanel") || CommandLine.arguments.contains("--show") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in self?.showPanel() }
        }
    }

    private func position(height: CGFloat) {
        guard let button = status.button, let anchor = button.window,
              let screen = anchor.screen ?? NSScreen.main else { return }
        let area = screen.frame
        let frame = anchor.convertToScreen(button.convert(button.bounds, to: nil))
        let x = min(area.maxX - MixerPanel.width - 7, max(frame.midX - MixerPanel.width / 2, area.minX + 7))
        let menuBottom = area.maxY - NSStatusBar.system.thickness
        let buttonBottom = area.intersects(frame) ? min(menuBottom, frame.minY) : menuBottom
        let origin = NSPoint(x: x.rounded(), y: (buttonBottom - 5).rounded())
        panel.place(at: origin, height: height)
    }

    private func updateLabel() {
        let count = model.levels.count
        let text = count == 0 ? "声部 · 应用和窗口音量" : "声部 · 已调整 \(count) 个应用"
        if text != statusLabel {
            statusLabel = text
            status?.button?.toolTip = text
        }
    }

    @objc private func clicked(_ sender: NSStatusBarButton) {
        let context = NSApp.currentEvent?.type == .rightMouseUp || NSApp.currentEvent?.modifierFlags.contains(.control) == true
        if context {
            hidePanel()
            let menu = NSMenu()
            let show = menu.addItem(withTitle: "显示声部", action: #selector(showPanel), keyEquivalent: "")
            show.target = self
            let restore = menu.addItem(withTitle: "全部还原", action: #selector(reset), keyEquivalent: "")
            restore.target = self
            menu.addItem(.separator())
            menu.addItem(withTitle: "退出声部", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
            status.menu = menu
            sender.performClick(nil)
            status.menu = nil
        } else if panel.isVisible { hidePanel() }
        else { showPanel() }
    }

    @objc private func reset() {
        chrome.restoreAll()
        movies.restoreAll()
        model.restoreAll()
    }

    @objc private func showPanel() {
        guard let button = status?.button, panel != nil, !quitting else { return }
        model.visible = true
        model.refresh()
        if state.page == .windows && state.quickTime { movies.refresh() }
        position(height: root.height)
        button.highlight(true)
        panel.makeKeyAndOrderFront(nil)
        if mouseMonitor == nil {
            mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
                self?.hidePanel()
            }
        }
        if panel.isVisible { UserDefaults.standard.set(true, forKey: "hasShownPanel") }
    }

    private func hidePanel() {
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor); self.mouseMonitor = nil }
        panel.endResize()
        panel.orderOut(nil)
        status.button?.highlight(false)
        model.visible = false
        model.finishEdits()
        state.closeSearch()
        state.settings = false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showPanel()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        quitting = true
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        model.finishEdits()
        model.stop()
        chrome.stop()
        movies.stop()
        NSStatusBar.system.removeStatusItem(status)
    }
}
