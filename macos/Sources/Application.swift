import AppKit
import SwiftUI
import Darwin

/// 使用普通应用模式，同时提供程序坞、应用主菜单和常驻状态栏入口。
@main @MainActor
enum Application {
    static func main() {
        let app = NSApplication.shared
        let delegate = StudioDelegate()
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

/// 只锁定本管理器的目录。重复启动时激活原设置窗口，不创建第二组监听。
@MainActor
final class StudioDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    private var studio: Studio?
    private var window: NSWindow?
    private var item: NSStatusItem?
    private var lock: Int32 = -1
    private let reopen = Notification.Name("org.appsplashstudio.manager.reopen")

    func applicationDidFinishLaunching(_ notification: Notification) {
        let home = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("App Splash Studio", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            lock = open(home.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard lock >= 0 else { throw CocoaError(.fileReadNoPermission) }
            if flock(lock, LOCK_EX | LOCK_NB) != 0 {
                guard errno == EWOULDBLOCK else { throw CocoaError(.fileWriteNoPermission) }
                DistributedNotificationCenter.default().postNotificationName(reopen, object: nil, userInfo: nil, deliverImmediately: true)
                NSApp.terminate(nil)
                return
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "无法打开管理器的本地设置目录。"
            alert.informativeText = "请检查当前账户的应用支持目录权限。"
            alert.runModal()
            NSApp.terminate(nil)
            return
        }

        let model = Studio(store: PreferencesStore(directory: home))
        studio = model
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(show), name: reopen, object: nil)
        installMenus()

        let event = NSAppleEventManager.shared().currentAppleEvent
        let atLogin = event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == keyAELaunchedAsLogInItem
        if !atLogin || model.prefs.rules.isEmpty { show() }
    }

    /// 顶部菜单供应用激活时使用。右侧播放图标在切回其他应用后仍可控制动画。
    private func installMenus() {
        let name = "App Splash Studio"
        let bar = NSMenu()
        func section(_ title: String) -> NSMenu {
            let menu = NSMenu(title: title)
            bar.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = menu
            return menu
        }
        let app = section(name)
        app.addItem(withTitle: "关于 " + name, action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "打开设置…", action: #selector(show), keyEquivalent: ",").target = self
        app.addItem(withTitle: "查看诊断信息…", action: #selector(diagnostics), keyEquivalent: "").target = self
        app.addItem(.separator())
        app.addItem(withTitle: "隐藏 " + name, action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "隐藏其他应用", action: #selector(NSApplication.hideOtherApplications(_:)),
                    keyEquivalent: "h").keyEquivalentModifierMask = [.command, .option]
        app.addItem(withTitle: "显示全部", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "退出 " + name, action: #selector(quit), keyEquivalent: "q").target = self

        let effects = section("动画")
        effects.autoenablesItems = false
        effects.delegate = self
        menuNeedsUpdate(effects)
        let windows = section("窗口")
        windows.addItem(withTitle: "打开管理器", action: #selector(show), keyEquivalent: "0").target = self
        windows.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windows.addItem(withTitle: "缩放", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windows.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        NSApp.mainMenu = bar
        NSApp.windowsMenu = windows

        // 状态项使用系统模板图标适配浅色和深色菜单栏，首次打开前也要有可用的菜单内容。
        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let symbol = NSImage(systemSymbolName: "play.rectangle.fill", accessibilityDescription: name)
        symbol?.isTemplate = true
        status.button?.image = symbol
        if symbol == nil { status.button?.title = "▶︎" }
        status.button?.toolTip = name
        status.button?.setAccessibilityLabel(name)
        let menu = NSMenu(title: name)
        menu.autoenablesItems = false
        menu.delegate = self
        item = status
        status.menu = menu
        status.isVisible = true
        menuNeedsUpdate(menu)
    }

    /// 程序坞右键复用相同的动态控制菜单，系统自带的退出项不重复添加。
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menuNeedsUpdate(menu)
        return menu
    }

    /// 关闭设置窗口后继续管理已绑定的应用，点程序坞图标可重新打开。
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// 关闭设置只隐藏编辑器。重复点击管理器图标或从菜单唤回同一个窗口。
    @objc private func show() {
        guard let studio else { return }
        if window == nil {
            let host = NSHostingController(rootView: StudioView(model: studio, monitor: studio.monitor))
            let settings = StudioWindow(contentViewController: host)
            settings.title = "App Splash Studio"
            settings.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            settings.setContentSize(NSSize(width: 1000, height: 710))
            settings.contentMinSize = NSSize(width: 930, height: 660)
            settings.isReleasedWhenClosed = false
            settings.isRestorable = false
            // 浮层可能已在当前桌面，系统激活应用时不会切回设置窗所在的桌面。
            // 只让设置窗随激活移到当前桌面，背景仍跟随各自的目标窗口。
            settings.collectionBehavior.insert(.moveToActiveSpace)
            settings.delegate = self
            settings.center()
            window = settings
        }
        studio.refreshLogin()
        NSApp.activate(ignoringOtherApps: true)
        window?.deminiaturize(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        show()
        return true
    }

    func windowWillClose(_ notification: Notification) { studio?.closeSettings() }
    func windowDidMiniaturize(_ notification: Notification) { studio?.preview.stop() }
    func windowDidResignKey(_ notification: Notification) { studio?.preview.stop() }

    /// 菜单载荷直接记录画面种类和绑定编号。只有明确不带编号的顶层命令才会修改全局设置。
    private struct EffectCommand {
        let effect: Effect
        let id: UUID?
    }

    /// 打开菜单时再读取实际播放状态，避免越过当前绑定操作另一应用。
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let studio else { return }
        menu.removeAllItems()
        func command(_ name: String, _ action: Selector, in parent: NSMenu, id: UUID? = nil, enabled: Bool = true,
                     effect: Effect? = nil, help: String? = nil) {
            let entry = NSMenuItem(title: name, action: action, keyEquivalent: "")
            entry.target = self
            if let effect { entry.representedObject = EffectCommand(effect: effect, id: id) }
            else { entry.representedObject = id }
            entry.isEnabled = enabled
            entry.toolTip = help
            parent.addItem(entry)
        }
        command("打开 App Splash Studio…", #selector(show), in: menu)
        command("添加应用…", #selector(addApp), in: menu, enabled: !studio.readOnly && !studio.checking)
        menu.addItem(.separator())
        command(studio.prefs.paused ? "全部继续" : "全部暂停", #selector(toggleAll), in: menu, enabled: !studio.readOnly)
        for effect in Effect.allCases {
            let action = studio.prefs.allows(effect) ? "关闭" : "恢复"
            command(action + "所有" + effect.title, #selector(toggleEffect(_:)), in: menu,
                    enabled: !studio.readOnly, effect: effect, help: "立即生效，保留每个应用自己的开关。恢复后仍遵循单独设置和全部暂停。")
        }
        // 始终保留已有绑定的入口，即使最后一段也关了，仍可从相同位置重新开启。
        if !studio.prefs.rules.isEmpty { menu.addItem(.separator()) }
        for row in studio.prefs.rules {
            let monitor = studio.monitor
            let id = row.id
            let title = row.app.title
            let entry = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let child = NSMenu(title: title)
            child.autoenablesItems = false
            let state = NSMenuItem(title: monitor.states[id] ?? "等待启动", action: nil, keyEquivalent: "")
            state.isEnabled = false
            child.addItem(state)
            command("打开此应用的设置…", #selector(edit(_:)), in: child, id: id)
            child.addItem(.separator())
            let editable = !studio.readOnly && (!studio.checking || studio.draft?.id != id)
            command(row.enabled ? "停用此应用的全部效果" : "启用此应用的效果", #selector(toggleBinding(_:)), in: child,
                    id: id, enabled: editable && (row.intro.playable || row.background.playable))
            for effect in Effect.allCases {
                let part = row.segment(effect)
                var label = (part.enabled ? "关闭" : "开启") + effect.title
                if part.file == nil { label = effect.title + "（未选素材）" }
                else if part.opacity == 0 { label = effect.title + "（不透明度为零）" }
                else if !studio.prefs.allows(effect) { label += "（全局已关）" }
                command(label, #selector(toggleEffect(_:)), in: child, id: id, enabled: editable && row.canToggle(effect),
                        effect: effect, help: "只更改此应用并立即保存。关闭背景会收起画面，暂停循环则保留当前帧。")
            }
            child.addItem(.separator())
            let effective = studio.prefs.effective(row)
            let available = monitor.running(id) && !studio.prefs.paused
            command("切回应用时重播一次", #selector(replay(_:)), in: child, id: id, enabled: available && effective.intro.playable)
            command(monitor.paused(id) ? "继续循环背景" : "暂停循环背景", #selector(pause(_:)), in: child,
                    id: id, enabled: available && effective.animatedBackground)
            entry.submenu = child
            menu.addItem(entry)
        }
        if menu === item?.menu {
            menu.addItem(.separator())
            command("查看诊断信息…", #selector(diagnostics), in: menu)
            command("退出管理器", #selector(quit), in: menu)
        }
    }

    /// 各入口复用编辑器原有的草稿保护和本地文件检查。
    @objc private func addApp() {
        show()
        studio?.chooseApp()
    }

    /// 按绑定编号定位设置，名称相同或菜单展开后绑定删除都不会误选。
    @objc private func edit(_ sender: NSMenuItem) {
        guard let studio, let id = sender.representedObject as? UUID,
              let rule = studio.prefs.rules.first(where: { $0.id == id }) else { return }
        show()
        studio.edit(rule)
    }

    /// 唤回设置后再打开诊断窗口，避免弹窗留在其他应用后面。
    @objc private func diagnostics() {
        show()
        studio?.reviewDiagnostics()
    }

    @objc private func toggleAll() { studio?.toggleAll() }
    @objc private func toggleBinding(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? UUID { studio?.toggleBinding(id) }
    }

    /// 仅路由本管理器创建的分段指令，失效菜单不能回退成全局开关。
    @objc private func toggleEffect(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? EffectCommand else { return }
        if let id = target.id { studio?.toggleBinding(id, effect: target.effect) }
        else { studio?.toggleGlobal(target.effect) }
    }
    @objc private func replay(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? UUID { studio?.monitor.replay(id) }
    }
    @objc private func pause(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? UUID { studio?.monitor.togglePause(id) }
    }
    @objc private func quit() { NSApp.terminate(nil) }

    func applicationWillTerminate(_ notification: Notification) {
        DistributedNotificationCenter.default().removeObserver(self)
        studio?.closeSettings()
        studio?.monitor.stop()
        if let item { NSStatusBar.system.removeStatusItem(item) }
        if lock >= 0 { close(lock) }
    }
}
