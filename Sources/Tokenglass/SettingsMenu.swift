import AppKit
import ServiceManagement
import TokenglassCore
import UniformTypeIdentifiers

/// Panelin altındaki dişlinin menüsü ve klasör seçimi.
@MainActor
enum SettingsMenu {
    static func make(updater: Updater?, display: MenuDisplay, notch: Bool, items: [NotchItem], alerts: Bool, hasHistory: Bool, limits: LimitWarnings) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let login = NSMenuItem(title: "Open at Login", action: #selector(StatusController.toggleLogin), keyEquivalent: "")
        login.state = switch SMAppService.mainApp.status {
        case .enabled: .on
        case .requiresApproval: .mixed
        default: .off
        }
        menu.addItem(login)
        let theme = NSMenuItem(title: "Theme", action: nil, keyEquivalent: "")
        theme.submenu = NSMenu()
        for t in AppTheme.allCases {
            let choice = NSMenuItem(title: t.title, action: #selector(StatusController.selectTheme(_:)), keyEquivalent: "")
            choice.representedObject = t.rawValue
            choice.state = t == ThemeState.shared.theme ? .on : .off
            theme.submenu?.addItem(choice)
        }
        menu.addItem(theme)
        let bar = NSMenuItem(title: "Menu Bar", action: nil, keyEquivalent: "")
        bar.submenu = NSMenu()
        bar.submenu?.autoenablesItems = false
        for (title, below) in [("In the Menu Bar", false), ("Below the Notch", true)] {
            let choice = NSMenuItem(title: title, action: #selector(StatusController.selectNotch(_:)), keyEquivalent: "")
            choice.representedObject = below
            choice.state = below == notch ? .on : .off
            bar.submenu?.addItem(choice)
        }
        for (i, slot) in NotchItem.slots.enumerated() {
            let pick = NSMenuItem(title: slot.0, action: nil, keyEquivalent: "")
            pick.isEnabled = notch
            pick.submenu = NSMenu()
            for item in NotchItem.allCases {
                let choice = NSMenuItem(title: item.title, action: #selector(StatusController.selectNotchItem(_:)), keyEquivalent: "")
                choice.representedObject = [i, item.rawValue] as [Any]
                choice.state = item == items[i] ? .on : .off
                pick.submenu?.addItem(choice)
                if item == .none { pick.submenu?.addItem(.separator()) }
            }
            bar.submenu?.addItem(pick)
        }
        let alert = NSMenuItem(title: "Alerts Below the Notch", action: #selector(StatusController.toggleNotchAlerts), keyEquivalent: "")
        alert.state = alerts ? .on : .off
        alert.isEnabled = notch
        bar.submenu?.addItem(alert)
        bar.submenu?.addItem(.separator())
        // Yalnız menü çubuğundaki yazı için; şerit kendi sayılarını gösterir.
        for option in MenuDisplay.allCases {
            let choice = NSMenuItem(title: option.title, action: #selector(StatusController.selectMenuDisplay(_:)), keyEquivalent: "")
            choice.representedObject = option.rawValue
            choice.state = option == display ? .on : .off
            choice.isEnabled = !notch
            bar.submenu?.addItem(choice)
        }
        bar.submenu?.addItem(.separator())
        bar.submenu?.addItem(EngineSound.shared.gaugeItem())
        menu.addItem(bar)
        let warnings = NSMenuItem(title: "Limit Warnings", action: #selector(StatusController.toggleLimitWarnings), keyEquivalent: "")
        warnings.state = limits.on ? .on : .off
        menu.addItem(warnings)
        if limits.on, limits.calibration != nil {
            menu.addItem(NSMenuItem(title: "Enter Limit % Again", action: #selector(StatusController.forgetLimit), keyEquivalent: ""))
        }
        menu.addItem(EngineSound.shared.menuItem())
        menu.addItem(.separator())
        let export = NSMenuItem(title: "Export History…", action: #selector(StatusController.exportHistory), keyEquivalent: "")
        export.isEnabled = hasHistory
        menu.addItem(export)
        menu.addItem(NSMenuItem(title: "Import History…", action: #selector(StatusController.importHistory), keyEquivalent: ""))
        menu.addItem(.separator())
        if let updater {
            let check = NSMenuItem(title: "Check for Updates…", action: #selector(StatusController.checkForUpdates), keyEquivalent: "")
            check.isEnabled = updater.canCheck
            menu.addItem(check)
        }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let about = NSMenuItem(title: "Version \(version)", action: nil, keyEquivalent: "")
        about.isEnabled = false
        menu.addItem(about)
        return menu
    }

    static func alert(_ title: String, _ detail: String) {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.runModal()
    }

    private static var historyType: UTType { UTType(filenameExtension: HistoryFile.ext) ?? .data }

    static func chooseExport() -> URL? {
        NSApp.activate()
        let save = NSSavePanel()
        save.allowedContentTypes = [historyType]
        save.nameFieldStringValue = HistoryFile.name(for: Date())
        save.message = HistoryFile.notice
        save.prompt = "Export"
        return save.runModal() == .OK ? save.url : nil
    }

    static func chooseImport() -> URL? {
        NSApp.activate()
        let open = NSOpenPanel()
        open.allowedContentTypes = [historyType]
        open.message = "Choose a history file exported from Tokenglass."
        return open.runModal() == .OK ? open.url : nil
    }

    static func confirmImport(_ range: ClosedRange<Date>) -> Bool {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "Import this history?"
        alert.informativeText = HistoryFile.question(for: range)
        alert.addButton(withTitle: "Import")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    static func importFailed(_ error: any Error) {
        let reason = switch error as? HistoryFile.Failure {
        case .notHistory: "It isn't a Tokenglass history file."
        case .newer: "It was made by a newer version of Tokenglass. Update and try again."
        case nil: error.localizedDescription
        }
        alert("Couldn't import this file", "\(reason) Your history hasn't changed.")
    }

    /// Vazgeçilirse ya da klasörde log yoksa nil.
    static func chooseRoot() -> URL? {
        NSApp.activate()
        let open = NSOpenPanel()
        open.canChooseDirectories = true
        open.canChooseFiles = false
        open.showsHiddenFiles = true
        open.message = "Choose the folder Claude Code keeps its logs in."
        guard open.runModal() == .OK, let url = open.url else { return nil }
        if let root = LogFolder.root(in: url) { return root }
        alert("No Claude Code logs in this folder", "Choose the folder set as CLAUDE_CONFIG_DIR. It contains a “projects” folder.")
        return nil
    }
}

extension StatusController {
    func showSettings() {
        let menu = SettingsMenu.make(updater: updater, display: model.menuDisplay, notch: model.notch, items: model.notchItems, alerts: model.notchAlerts, hasHistory: model.hasHistory, limits: model.limits)
        func aim(_ menu: NSMenu) {
            for item in menu.items {
                if item.action != nil { item.target = self }
                item.submenu.map(aim)
            }
        }
        aim(menu)
        guard let view = panel.contentView else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: 13, y: 8), in: view)
    }

    /// Panel her pencerenin üstünde durur; açık kalırsa güncelleme penceresini örter.
    @objc func checkForUpdates() {
        close()
        updater?.check()
    }

    @objc func selectTheme(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? String, let theme = AppTheme(rawValue: raw) else { return }
        ThemeState.shared.select(theme)
    }

    @objc func toggleLimitWarnings() { model.limits.on.toggle() }

    /// Kart yeniden çıkar; panel açık kalır ki yazılabilsin.
    @objc func forgetLimit() { model.limits.forget() }

    @objc func selectMenuDisplay(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? String, let display = MenuDisplay(rawValue: raw) else { return }
        model.menuDisplay = display
    }

    @objc func selectNotch(_ item: NSMenuItem) {
        guard let below = item.representedObject as? Bool else { return }
        model.notch = below
    }

    @objc func toggleNotchAlerts() { model.notchAlerts.toggle() }

    @objc func selectNotchItem(_ item: NSMenuItem) {
        guard let pair = item.representedObject as? [Any], let i = pair.first as? Int,
              let raw = pair.last as? String, let choice = NotchItem(rawValue: raw) else { return }
        model.notchItems[i] = choice
    }

    @objc func toggleLogin() {
        let service = SMAppService.mainApp
        do {
            switch service.status {
            case .enabled: try service.unregister()
            case .requiresApproval: SMAppService.openSystemSettingsLoginItems()
            default:
                try service.register()
                if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            }
        } catch {
            close()
            SettingsMenu.alert("Couldn't change Open at Login", error.localizedDescription)
        }
    }

    @objc func exportHistory() {
        close()
        guard let url = SettingsMenu.chooseExport() else { return }
        Task {
            do { try await model.exportHistory(to: url) } catch {
                SettingsMenu.alert("Couldn't export your history", error.localizedDescription)
            }
        }
    }

    @objc func importHistory() {
        close()
        guard let url = SettingsMenu.chooseImport() else { return }
        Task {
            do {
                var result = HistoryImport.nothing
                if let range = try await model.historyRange(of: url) {
                    guard SettingsMenu.confirmImport(range) else { return }
                    result = try await model.importHistory(from: url)
                }
                SettingsMenu.alert(result.title, result.detail())
            } catch {
                SettingsMenu.importFailed(error)
            }
        }
    }

    func chooseFolder() {
        close()
        guard let root = SettingsMenu.chooseRoot() else { return }
        Task {
            await model.use(extraRoot: root)
            if !panel.isVisible { open() }
        }
    }
}
