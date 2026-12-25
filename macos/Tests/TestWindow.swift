import AppKit

/// 独立测试宿主。只从本轮临时目录读取固定场景，不接收任意命令。
@main
@MainActor
final class TestWindow: NSObject, NSApplicationDelegate {
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 430),
                                  styleMask: [.titled, .resizable, .miniaturizable], backing: .buffered, defer: false)
    private var previous = ""
    private var extra: NSWindow?

    /// 用不同进程验证真正的窗口归属、缩放与最小化。
    static func main() {
        let app = NSApplication.shared
        let delegate = TestWindow()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        window.title = "Splash Studio · 窗口测试"
        window.backgroundColor = .windowBackgroundColor
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        let timer = Timer(timeInterval: 0.05, target: self, selector: #selector(update), userInfo: nil, repeats: true)
        RunLoop.main.add(timer, forMode: .common)
        Timer.scheduledTimer(withTimeInterval: 100, repeats: false) { _ in
            MainActor.assumeIsolated { NSApp.terminate(nil) }
        }
    }

    /// 每项操作只改变测试程序自己的窗口。
    @objc private func update() {
        guard CommandLine.arguments.count > 1,
              let value = try? String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8),
              value != previous else { return }
        previous = value
        switch value {
        case let action where action.hasPrefix("raise-"):
            // 模拟点击切换会话时目标自己置前，仅在测试宿主里操作自身窗口。
            window.orderFrontRegardless()
            window.makeKeyAndOrderFront(nil)
            CATransaction.flush()
            try? action.write(toFile: CommandLine.arguments[1] + ".ack", atomically: true, encoding: .utf8)
        // 模拟应用退出时淡出以及用户取消退出，保留同一窗口以检查背景有无重载。
        case "fade": window.alphaValue = 0.25
        case "cancel-fade": window.alphaValue = 1
        case "resize":
            window.setContentSize(NSSize(width: 630, height: 380))
        case "screen":
            guard let other = NSScreen.screens.first(where: { $0 != window.screen }) else { return }
            window.setFrameOrigin(NSPoint(x: other.visibleFrame.midX - 315, y: other.visibleFrame.midY - 190))
        case "minimize": window.miniaturize(nil)
        case "restore":
            window.deminiaturize(nil)
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        case "picker":
            // 用系统真实的选文件面板复现同进程遮挡。只在本轮临时目录展示，测试结束自动取消。
            let picker = NSOpenPanel()
            picker.directoryURL = URL(fileURLWithPath: CommandLine.arguments[1]).deletingLastPathComponent()
            extra = picker
            picker.beginSheetModal(for: window) { _ in }
        case "second", "dialog", "viewer":
            // 同一进程的查看器可能比聊天主窗更大，不能靠面积选取。
            let size: NSSize
            switch value {
            case "dialog": size = NSSize(width: 340, height: 200)
            case "viewer": size = NSSize(width: 1060, height: 790)
            default: size = NSSize(width: 720, height: 450)
            }
            let secondary = NSWindow(contentRect: NSRect(origin: window.frame.origin, size: size),
                                     styleMask: .titled, backing: .buffered, defer: false)
            secondary.isReleasedWhenClosed = false
            secondary.setFrameOrigin(NSPoint(x: window.frame.midX - size.width / 2, y: window.frame.midY - size.height / 2))
            secondary.makeKeyAndOrderFront(nil)
            extra = secondary
        case "close":
            if let picker = extra as? NSOpenPanel { picker.cancel(nil) }
            else { extra?.close() }
            extra = nil
            window.makeKeyAndOrderFront(nil)
        case "quit": NSApp.terminate(nil)
        default: break
        }
    }
}
