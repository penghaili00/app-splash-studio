import AppKit
import Security

extension AppIdentity {
    /// 只读取用户选中的应用包与签名团队，绝不启动目标程序。
    static func inspect(_ url: URL) -> AppIdentity? {
        guard let url = LocalFile.resolve(url), url.pathExtension.lowercased() == "app",
              let bundle = Bundle(url: url), let id = bundle.bundleIdentifier, !id.isEmpty,
              let executable = bundle.executableURL, FileManager.default.isExecutableFile(atPath: executable.path),
              id != Bundle.main.bundleIdentifier else { return nil }
        var code: SecStaticCode?
        var signing: CFDictionary?
        if SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code {
            SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &signing)
        }
        let team = (signing as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
        return AppIdentity(path: url.path, bundleID: id, team: team)
    }
}

/// 进程号会被复用，需连同启动时刻核对；不可取得时保守地只允许接回背景。
struct ProcessKey: Hashable {
    let pid: pid_t
    let started: Date?
}

/// 把当前桌面的一次只读快照转换为候选主窗，不读取屏幕图像、正文或标题。
@MainActor
enum WindowSource {
    /// 在同一帧窗口列表里同时核对主窗和浮层，避免把两次采样间的拖动误判为层级翻转。
    struct Snapshot {
        let window: WindowInfo
        let needsLift: Bool
        /// 同屏失焦或被遮挡时，原窗只保留当前帧，且浮层必须低于前台窗口。
        let frozen: Bool
        /// 同一快照内系统实际显示的浮层位置，包含桌面滑动等系统变换。
        let overlayFrame: CGRect?
    }

    /// 只查原窗口编号并复核进程，区分桌面外仍存在的窗口和已关闭或被复用的窗口。
    enum Presence { case missing, offScreen, onScreen }

    static func presence(of window: WindowInfo) -> Presence {
        let list = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(window.number)) as? [[String: Any]]
        guard let info = list?.first, info[kCGWindowOwnerPID as String] as? Int32 == window.pid,
              info[kCGWindowNumber as String] as? Int == window.number else { return .missing }
        return info[kCGWindowIsOnscreen as String] as? Bool == true ? .onScreen : .offScreen
    }

    /// 微信登录页和后台占位窗都较小。初次绑定只接受唯一可确认的聊天候选，
    /// 包括主窗已最小化而查看器独自显示的情况。确认后不再按尺寸判断或扫描隐藏窗口。
    private static func uniqueChatWindow(_ window: WindowInfo) -> Bool {
        guard window.frame.width > 500, window.frame.height >= 360,
              let all = CGWindowListCopyWindowInfo(.excludeDesktopElements, kCGNullWindowID) as? [[String: Any]] else { return false }
        return !all.contains { info in
            guard info[kCGWindowOwnerPID as String] as? Int32 == window.pid,
                  info[kCGWindowLayer as String] as? Int == 0,
                  let number = info[kCGWindowNumber as String] as? Int, number != window.number,
                  let r = info[kCGWindowBounds as String] as? [String: CGFloat] else { return false }
            return (r["Width"] ?? 0) > 500 && (r["Height"] ?? 0) >= 360
        }
    }

    /// 一次轮询只取一份屏幕列表。每条规则共享同一时刻的遮挡和坐标，避免多屏重复全量采样。
    struct Desktop {
        let screens: [CGRect]
        let windows: [WindowInfo]
        let overlays: [Int: (index: Int, frame: CGRect)]
        let order: [Int: Int]
        let activePID: pid_t?
        let foreground: WindowInfo?
    }

    /// 设置页会遮挡目标，仍按普通窗口计入。只有管理器自己的动画面板从遮挡判断中排除。
    static func capture(overlays: Set<Int>, front: pid_t?) -> Desktop? {
        let screens = NSScreen.screens.map(\.frame)
        guard let primary = screens.first,
              let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        let own = ProcessInfo.processInfo.processIdentifier
        var panels: [Int: (index: Int, frame: CGRect)] = [:]
        var order: [Int: Int] = [:]
        var windows: [WindowInfo] = []
        for (index, info) in raw.enumerated() {
            let alpha = info[kCGWindowAlpha as String] as? CGFloat ?? 1
            guard alpha > 0, let owner = info[kCGWindowOwnerPID as String] as? Int32,
                  owner == own || info[kCGWindowLayer as String] as? Int == 0,
                  let id = info[kCGWindowNumber as String] as? Int,
                  let bounds = info[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = bounds["X"], let y = bounds["Y"], let w = bounds["Width"], let h = bounds["Height"],
                  w >= 16, h >= 16 else { continue }
            let frame = WindowPolicy.cocoa(CGRect(x: x, y: y, width: w, height: h), primaryHeight: primary.height)
            if owner == own && overlays.contains(id) {
                panels[id] = (index, frame)
            } else if info[kCGWindowLayer as String] as? Int == 0 {
                order[id] = index
                windows.append(WindowInfo(number: id, pid: owner, frame: frame, alpha: alpha))
            }
        }
        let first = windows.first { $0.pid == front && $0.frame.width >= 300 && $0.frame.height >= 180 }
        return Desktop(screens: screens, windows: windows, overlays: panels, order: order, activePID: front, foreground: first)
    }

    /// 失焦后只允许已识别的原窗口定格。排除其他进程的遮挡后仍需检查同应用的查看器和弹窗。
    static func front(in desktop: Desktop, pid: pid_t, rule: BindingRule, pinned: Int?,
                      overlay: Int? = nil, previous: WindowInfo? = nil) -> Snapshot? {
        let active = pid == desktop.activePID
        let visible = WindowPolicy.choose(desktop.windows, owner: pid, onlyMain: rule.onlyMainWindow, pinned: pinned)
        var candidate = visible
        if !active, visible == nil, previous?.pid == pid {
            candidate = WindowPolicy.choose(desktop.windows.filter { $0.pid == pid }, owner: pid,
                                            onlyMain: rule.onlyMainWindow, pinned: pinned)
        }
        guard let result = candidate, let index = desktop.order[result.number],
              let screen = WindowPolicy.display(for: result.frame, screens: desktop.screens),
              !desktop.screens.contains(where: { result.frame.contains($0.insetBy(dx: 1, dy: 1)) }) else { return nil }
        var frozen = false
        if !active {
            let same = previous?.pid == pid && previous?.number == result.number
            // 未遮挡且独占另一屏前排的主窗继续播放。同屏只跟随刚才的原窗口，不能自动挑新窗。
            let separate = visible != nil && (rule.onlyMainWindow || same) &&
                WindowPolicy.visibleOnOtherDisplay(result, foreground: desktop.foreground, screens: desktop.screens) &&
                desktop.windows.first(where: {
                    $0.frame.width >= 300 && $0.frame.height >= 180 &&
                        WindowPolicy.display(for: $0.frame, screens: desktop.screens) == screen
                })?.number == result.number
            guard separate || same else { return nil }
            frozen = !separate
        }
        if rule.onlyMainWindow && pinned == nil && rule.app.bundleID == "com.tencent.xinWeChat" &&
            !uniqueChatWindow(result) { return nil }
        let panel = overlay.flatMap { desktop.overlays[$0] }
        var needsLift = overlay != nil && (panel?.index ?? Int.max) > index
        if frozen, let panel {
            // 在普通层级中只紧贴原窗口。若外部窗口插到了浮层和原窗中间，重新排到它下面。
            needsLift = needsLift || desktop.windows.contains { window in
                guard let order = desktop.order[window.number] else { return false }
                return order > panel.index && order < index && window.frame.intersects(result.frame)
            }
        }
        return Snapshot(window: result, needsLift: needsLift, frozen: frozen, overlayFrame: panel?.frame)
    }
}

/// 非激活面板，不修改第三方窗口的父子关系，不进入应用切换列表。
final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// 跟随主窗的位置和透明度，只有首次显示或顺序翻转才提到前面，避免逐帧闪烁。
    func align(to target: WindowInfo, lift: Bool, displayedFrame: CGRect? = nil) {
        // 主窗退出或取消退出时同步淡入淡出。用户设定的不透明度仍由视频图层独立控制。
        if alphaValue != target.alpha { alphaValue = target.alpha }
        // macOS 切换桌面时会同时平移两扇窗。屏幕上已经对齐，则保留应用内原有位置，
        // 否则会把这一帧系统动画的偏移再加一次。普通拖动和缩放仍以目标位置为准。
        if frame != target.frame && displayedFrame != target.frame {
            setFrame(target.frame, display: true)
            contentView?.layoutSubtreeIfNeeded()
        }
        guard lift else { return }
        // 不跨层级做相对排序。已确认主窗的穿透背景单独显示，普通窗口仍紧贴目标。
        if level == .floating { orderFrontRegardless() }
        else { order(.above, relativeTo: target.number) }
    }

    init(surface: VideoSurface) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .normal
        isFloatingPanel = false
        // 背景不属于可交互的设置窗口，不能从主菜单或程序坞单独唤起。
        isExcludedFromWindowsMenu = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        hasShadow = false
        isOpaque = false
        backgroundColor = .clear
        collectionBehavior = [.transient, .ignoresCycle]
        animationBehavior = .none
        ignoresMouseEvents = true
        contentView = surface
    }
}
