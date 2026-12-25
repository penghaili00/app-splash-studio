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
        /// 只控制播放进度。同屏失焦或其他应用仍挡在上面时暂停。
        let frozen: Bool
        /// 前台窗口和文件面板占用的区域，使用主窗口左下角为原点的逻辑坐标。
        let exclusions: [CGRect]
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
        /// 滑动期间列表里混入了另一桌面的动画坐标，不能用这一帧更新遮挡关系。
        var sliding: Bool
    }

    /// 设置页会遮挡目标。桌面图标层只用于判断当前是否正在滑动，绝不加入选窗或遮挡列表。
    static func capture(overlays: Set<Int>, front: pid_t?) -> Desktop? {
        let screens = NSScreen.screens.map(\.frame)
        guard let primary = screens.first,
              let raw = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] else { return nil }
        let own = ProcessInfo.processInfo.processIdentifier
        let iconLevel = Int(CGWindowLevelForKey(.desktopIconWindow))
        var sliding = false
        var panels: [Int: (index: Int, frame: CGRect)] = [:]
        var order: [Int: Int] = [:]
        var windows: [WindowInfo] = []
        for (index, info) in raw.enumerated() {
            let alpha = info[kCGWindowAlpha as String] as? CGFloat ?? 1
            guard alpha > 0, let owner = info[kCGWindowOwnerPID as String] as? Int32,
                  let level = info[kCGWindowLayer as String] as? Int,
                  owner == own || level == 0 || level == iconLevel,
                  let id = info[kCGWindowNumber as String] as? Int,
                  let bounds = info[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = bounds["X"], let y = bounds["Y"], let w = bounds["Width"], let h = bounds["Height"],
                  w >= 16, h >= 16 else { continue }
            let frame = WindowPolicy.cocoa(CGRect(x: x, y: y, width: w, height: h), primaryHeight: primary.height)
            if level == iconLevel {
                if WindowPolicy.slidingDesktop(frame, screens: screens) { sliding = true }
            } else if owner == own && overlays.contains(id) {
                panels[id] = (index, frame)
            } else {
                let settings = owner == own ? NSApp.window(withWindowNumber: id) as? StudioWindow : nil
                guard level == 0 || (settings != nil && level == StudioWindow.frontLevel.rawValue) else { continue }
                // 本地已提起设置页时，窗口服务器的上一帧可能仍返回普通层，不能在这时再挖一次洞。
                let native = level != 0 || settings?.level == StudioWindow.frontLevel || settings?.isKeyWindow == true
                order[id] = index
                windows.append(WindowInfo(number: id, pid: owner, frame: frame, alpha: alpha, coversNatively: native))
            }
        }
        let first = windows.first { $0.pid == front && $0.frame.width >= 300 && $0.frame.height >= 180 }
        return Desktop(screens: screens, windows: windows, overlays: panels, order: order, activePID: front,
                       foreground: first, sliding: sliding)
    }

    /// 焦点通知和窗口排序可能相差数帧。用同一份窗口列表决定层级，仅对原背景放宽遮挡判断。
    static func front(in desktop: Desktop, pid: pid_t, rule: BindingRule, pinned: Int?,
                      overlay: Int? = nil, previous: WindowInfo? = nil) -> Snapshot? {
        let active = pid == desktop.activePID
        let visible = WindowPolicy.choose(desktop.windows, owner: pid, onlyMain: rule.onlyMainWindow, pinned: pinned)
        var candidate = visible
        var underPanel = false
        var behindSettings = false
        // 启动管理器时设置页会先获得焦点。只忽略本进程这扇设置窗，仍要求主窗唯一、部分可见且没有其他遮挡。
        if candidate == nil, previous == nil, rule.onlyMainWindow, rule.background.playable,
           desktop.activePID == getpid(), let settings = NSApp.keyWindow as? StudioWindow,
           let main = WindowPolicy.choose(desktop.windows.filter { $0.number != settings.windowNumber },
                                          owner: pid, onlyMain: true, pinned: pinned),
           !settings.frame.contains(main.frame) {
            candidate = main
            behindSettings = true
        }
        // 允许跟随多个普通窗口时先尊重原选窗结果，不能把重叠的下一扇主窗当成文件面板。
        if candidate == nil, let original = previous, original.pid == pid,
           !rule.onlyMainWindow || pinned == original.number {
            // 激活先到时，前一个应用可能仍压在主窗上。只保留同一扇窗，禁止遮挡期间改绑。
            let own = WindowPolicy.choose(desktop.windows.filter { $0.pid == pid }, owner: pid,
                                          onlyMain: rule.onlyMainWindow, pinned: pinned)
            if own?.number == original.number {
                candidate = own
            } else if let main = WindowPolicy.behindPanel(desktop.windows, owner: pid, previous: original) {
                candidate = main
                underPanel = true
            }
        }
        guard let result = candidate, let index = desktop.order[result.number],
              WindowPolicy.display(for: result.frame, screens: desktop.screens) != nil,
              !desktop.screens.contains(where: { result.frame.contains($0.insetBy(dx: 1, dy: 1)) }) else { return nil }
        let above = desktop.windows.prefix { $0.number != result.number }
        let coveredByOther = above.contains {
            $0.pid != pid && WindowPolicy.overlaps($0.frame, result.frame)
        }
        // 仅主窗口模式下浮层一直保持原层级，切回时只取消局部裁剪，主窗不能瞬间盖掉整层背景。
        // 系统文件面板与主窗成组排序，无法插入第三方窗口，也按相对坐标裁掉。
        let exclusions: [CGRect] = above.compactMap { window in
            let shouldClip = window.pid == pid ? underPanel && !WindowPolicy.topAccessory(window, of: result) : rule.onlyMainWindow
            guard shouldClip, !window.coversNatively, WindowPolicy.overlaps(window.frame, result.frame) else { return nil }
            // 已经退到这扇主窗后面的设置页可能仍出现在上一帧的前方。其他应用和文件面板始终照常避让。
            if active, window.pid == getpid(), let settings = NSApp.window(withWindowNumber: window.number) as? StudioWindow,
               settings.yieldedTo == result.number { return nil }
            return window.frame.offsetBy(dx: -result.frame.minX, dy: -result.frame.minY)
        }
        var frozen = coveredByOther
        if !active {
            let same = previous?.pid == pid && previous?.number == result.number
            // 副屏以主窗是否真的被遮挡为准。贴边辅助窗和并排的其他窗口不应阻止副屏挂载。
            let separate = !coveredByOther && visible != nil && (rule.onlyMainWindow || same) &&
                WindowPolicy.visibleOnOtherDisplay(result, foreground: desktop.foreground, screens: desktop.screens)
            guard separate || same || behindSettings else { return nil }
            frozen = !separate
        }
        if rule.onlyMainWindow && pinned == nil && rule.app.bundleID == "com.tencent.xinWeChat" &&
            !uniqueChatWindow(result) { return nil }
        let panel = overlay.flatMap { desktop.overlays[$0] }
        var needsLift = overlay != nil && (panel?.index ?? Int.max) > index
        if !rule.onlyMainWindow, coveredByOther, let panel {
            // 在普通层级中只紧贴原窗口。若外部窗口插到了浮层和原窗中间，重新排到它下面。
            needsLift = needsLift || desktop.windows.contains { window in
                guard window.pid != pid, let order = desktop.order[window.number] else { return false }
                return order > panel.index && order < index && window.frame.intersects(result.frame)
            }
        }
        return Snapshot(window: result, needsLift: needsLift, frozen: frozen,
                        exclusions: exclusions, overlayFrame: panel?.frame)
    }
}

/// 设置窗持有焦点时由系统直接盖住背景。切走时恢复普通层，下面早已存在完整画面，无需再等一次裁剪。
final class StudioWindow: NSWindow {
    /// 比穿透背景高一级，保留系统模态框和菜单的优先级。
    static let frontLevel = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
    /// 仅记录本次让位的确切主窗口，下次回到设置页立即失效。
    private(set) var yieldedTo: Int?

    /// 成为键盘焦点时才让设置页自然遮住背景，避免悬浮在日常操作的应用前。
    override func becomeKey() {
        super.becomeKey()
        yieldedTo = nil
        if NSApp.windows.contains(where: { $0 is FloatingPanel && $0.isVisible && $0.level == .floating }) {
            level = Self.frontLevel
        }
    }

    /// 切回其他应用时只重新排列自己的设置窗，不改变目标应用和系统面板的层级。
    override func resignKey() {
        super.resignKey()
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isKeyWindow, self.level == Self.frontLevel else { return }
            // 新应用已经激活但普通层的排序可能仍滞后一帧。恢复层级和让出前台在同一轮完成。
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
            self.level = .normal
            guard self.isVisible, self.isOnActiveSpace, !self.isMiniaturized, let front, front != getpid(),
                  let next = NSApp.windows.compactMap({ $0 as? FloatingPanel }).first(where: {
                      $0.isVisible && $0.isOnActiveSpace && $0.level == .floating && $0.target?.pid == front &&
                          WindowPolicy.overlaps($0.frame, self.frame)
                  })?.target else { return }
            self.yieldedTo = next.number
            self.order(.below, relativeTo: next.number)
        }
    }
}

/// 非激活面板，不修改第三方窗口的父子关系，不进入应用切换列表。
final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    /// 最近一次对齐的主窗。设置页只向当前可见且已绑定的背景让位，不重新排列无关应用。
    private(set) var target: WindowInfo?

    /// 跟随主窗的位置和透明度，只有首次显示或顺序翻转才提到前面，避免逐帧闪烁。
    func align(to target: WindowInfo, lift: Bool, displayedFrame: CGRect? = nil) {
        self.target = target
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
        if level == .floating {
            // 设置窗可能早于背景首帧获得焦点。
            if let settings = NSApp.keyWindow as? StudioWindow { settings.level = StudioWindow.frontLevel }
            orderFrontRegardless()
        }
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
