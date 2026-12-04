import AppKit
import Observation
import SwiftUI
import UserNotifications

/// Menü çubuğu düğmesi ve paneli. MenuBarExtra yerine elle: onun penceresi içerik
/// boyu değişince menü çubuğundan kopuyor ve konumuna karışılamıyor.
@MainActor
final class StatusController: NSObject, NSApplicationDelegate {
    let model = PanelModel()
    private(set) var updater: Updater?
    private var item: NSStatusItem!
    private(set) var panel: MenuPanel!
    let bigState = BigWindowState()
    private let surface = Surface()
    private var outside: Any?
    private(set) lazy var strip = NotchStrip(model: model) { [weak self] in self?.toggle() }
    private(set) lazy var window = BigWindow(model: model, state: bigState) { [weak self] in self?.backToPanel() }

    static let width: CGFloat = 360
    private static let gap: CGFloat = 4
    /// İçeriğin doğal boyu; ekrana sığmazsa pencere daha kısa olur ve içerik kayar.
    private var natural: CGFloat = 300

    func applicationDidFinishLaunching(_ note: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.target = self
        item.button?.action = #selector(toggle)
        item.button?.sendAction(on: .leftMouseDown)
        panel = MenuPanel(content: PanelRoot(model: model, surface: surface, openWindow: { [weak self] in self?.openWindow($0, month: $1) },
                                               openResume: { [weak self] in self?.openWindow(.why, sessions: .resume) },
                                               openSettings: { [weak self] in self?.showSettings() },
                                               chooseFolder: { [weak self] in self?.chooseFolder() },
                                               installUpdate: { [weak self] in self?.checkForUpdates() }) { [weak self] in
            self?.setHeight($0)
        })
        panel.onCancel = { [weak self] in self?.close() }
        trackTitle()
        model.loadNews()
        model.start()
        EngineSound.shared.resume()
        updater = Updater { [weak self] in self?.model.update = $0 }
        if Bundle.main.bundleIdentifier != nil { UNUserNotificationCenter.current().delegate = self }

        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            center.addObserver(self, selector: #selector(contextChanged(_:)), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    private func trackTitle() {
        withObservationTracking {
            let notch = model.notch
            let title = model.menuTitle
            let dial = EngineSound.shared.display.dial
            switch ThemeState.shared.theme {
            case .standard where dial != nil:
                // The gauge goes last, after a separator like the one between tokens and cost.
                item.button?.title = notch ? "" : title + " ·"
                item.button?.image = dial.map { EngineMeter.image($0, update: model.update != nil) }
                item.button?.imagePosition = notch ? .imageOnly : .imageTrailing
            case .standard where notch:
                item.button?.title = ""
                item.button?.image = Self.glass
                item.button?.imagePosition = .imageOnly
            case .standard:
                item.button?.title = title
                item.button?.image = model.update == nil ? nil : Self.dot
                item.button?.imagePosition = model.update == nil ? .noImage : .imageLeading
            case .neonCoast:
                item.button?.title = ""
                item.button?.image = NeonLabel.image(notch ? "" : title, update: model.update != nil, dial: dial)
                item.button?.imagePosition = .imageOnly
            }
            if notch, !strip.isVisible { strip.show(on: item.button?.window?.screen) }
            if !notch, strip.isVisible { strip.hide() }
            item.button?.setAccessibilityLabel(model.update == nil ? title : "\(title), update available")
        } onChange: { [weak self] in
            Task { @MainActor in self?.trackTitle() }
        }
    }

    private static let glass = NSImage(systemSymbolName: "wineglass", accessibilityDescription: "Tokenglass")

    @objc private func screensChanged() {
        if model.notch { strip.show(on: item.button?.window?.screen) }
    }

    private static let dot = NSImage(size: NSSize(width: 9, height: 7), flipped: false) { _ in
        NSColor.systemBlue.setFill()
        NSBezierPath(ovalIn: NSRect(x: 0, y: 0, width: 7, height: 7)).fill()
        return true
    }

    // MARK: Aç / kapat

    @objc func toggle() { panel.isVisible ? close() : open() }

    func open() {
        // Güncel veri ve boy, panel görünmeden.
        surface.show()
        panel.contentView?.layoutSubtreeIfNeeded()
        place()
        panel.makeKeyAndOrderFront(nil)
        item.button?.highlight(true)
        Task { await model.refresh() }
        outside = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated {
                // Menü düğmesine tıklama toggle'a ait; burada da kapatılırsa panel hemen yeniden açılır.
                guard let self, self.anchor?.contains(NSEvent.mouseLocation) != true else { return }
                self.close()
            }
        }
    }

    /// `sessions`: Sessions sayfası bu görünümle açılır; sayfanın kendi düğmesi en pahalılarla.
    func openWindow(_ page: PanelTab, month: Date? = nil, sessions: SessionsView = .expensive) {
        bigState.page = page
        bigState.sessionsView = sessions
        bigState.wheel.reset()
        bigState.month.show(month)
        close()
        NSApp.activate()
        window.open()
    }

    func backToPanel() {
        window.close()
        if !panel.isVisible { open() }
    }

    func close() {
        if let outside { NSEvent.removeMonitor(outside) }
        outside = nil
        panel.orderOut(nil)
        surface.hide()
        item.button?.highlight(false)
    }

    @objc private func contextChanged(_ note: Notification) {
        let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        if panel.isVisible, app != .current { close() }
    }

    // MARK: Konum

    /// Menü düğmesinin ekrandaki yeri.
    var anchor: NSRect? { item.button?.window?.frame }

    private func setHeight(_ height: CGFloat) {
        guard height > 0, abs(natural - height) > 0.5 else { return }
        natural = height
        place()
    }

    /// Üst kenar her zaman menü çubuğuna bağlı; boy yalnızca aşağı doğru değişir.
    private func place() {
        guard let anchor else { return }
        let screen = (item.button?.window?.screen ?? NSScreen.main)?.visibleFrame ?? .zero
        let height = min(natural, max(200, anchor.minY - Self.gap - screen.minY - 8))
        // Menü yazısı uzayınca düğme kayar; panel açıkken yana sıçramasın.
        let x = panel.isVisible ? panel.frame.minX : min(max(anchor.minX, screen.minX + 8), screen.maxX - Self.width - 8)
        panel.setFrame(NSRect(x: x, y: anchor.minY - Self.gap - height, width: Self.width, height: height), display: true)
    }
}

/// Limit bildirimine tıklanınca panel açılır.
extension StatusController: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        await MainActor.run { if !panel.isVisible { open() } }
    }

    /// Büyük pencere öndeyken de görünsün.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions { [.banner, .sound] }
}

/// Panel içeriği. Doğal boyunu bildirir; pencere o boya getirilene kadar üste yaslı kalır.
private struct PanelRoot: View {
    let model: PanelModel
    let surface: Surface
    let openWindow: (PanelTab, Date?) -> Void
    let openResume: () -> Void
    let openSettings: () -> Void
    let chooseFolder: () -> Void
    let installUpdate: () -> Void
    let resize: (CGFloat) -> Void

    /// Görünen veri birkaç saniye eski olabilir: oran taze tutarla kurulur.
    private func calibrate(_ percent: Int) {
        Task {
            await model.refresh()
            model.limits.calibrate(percent, with: model.data?.limit)
        }
    }

    var body: some View {
        let now = surface.current(model)
        // İçerik sığdığı sürece kaydırılmaz; kısa ekranda dişli ve Quit erişilebilir kalır.
        ScrollView {
            Panel(data: now.data, error: now.error, update: model.update, news: model.news, limit: model.limits.card(for: now.data),
                  openWindow: openWindow, openResume: openResume, openSettings: openSettings,
                  chooseFolder: chooseFolder, installUpdate: installUpdate, closeNews: model.closeNews,
                  calibrate: calibrate, dismissLimit: { model.limits.dismiss(model.data?.limit) })
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { resize($0) }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.never)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

final class MenuPanel: NSPanel {
    var onCancel: () -> Void = {}

    init(content: some View) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: StatusController.width, height: 300),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .popUpMenu
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]

        let blur = NSVisualEffectView()
        blur.material = .hudWindow
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.appearance = NSAppearance(named: .darkAqua)
        blur.wantsLayer = true
        blur.layer?.cornerRadius = 16
        blur.layer?.cornerCurve = .continuous
        blur.layer?.masksToBounds = true
        let host = NSHostingView(rootView: content)
        host.sizingOptions = [] // boyu biz veriyoruz
        host.autoresizingMask = [.width, .height]
        host.frame = blur.bounds
        blur.addSubview(host)
        contentView = blur
    }

    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onCancel() }
}
