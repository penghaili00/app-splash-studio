import CoreGraphics
import Foundation

/// 两端随安装包携带同一份只读规则。时间统一用秒，不透明度统一用百分数。
/// 它只定义可选范围和默认值，已保存的用户绑定仍由本机设置管理。
struct PlaybackPolicy: Decodable {
    static let shared: PlaybackPolicy = {
        guard let url = Bundle.main.url(forResource: "Playback", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let policy = try? JSONDecoder().decode(PlaybackPolicy.self, from: data)
        else { fatalError("缺少有效的播放规则，请重新构建或安装完整应用包") }
        return policy
    }()

    let mainWindowHelp, enabledHelp, loginHelp: String
    let limits: [Int]
    let defaultLimit: Int
    let backgroundDefault, backgroundMax: Double
    let tailMin, tailMax, tailDefault: Double
    /// 允许在未指定独立背景时引用开场文件的模式名。
    let allowIntroFallback: [String]
    /// 冷启动及手动重播的等待期限，独立于开场视频的播放上限。
    let coldSeconds, replaySeconds, firstFrameSeconds: TimeInterval
    let autoFade, skipFade, backgroundFade: TimeInterval

    /// 旧配置缺少秒数时使用当前默认值，越界输入收窄到可编辑范围。
    func tail(_ seconds: Double?) -> Double {
        min(tailMax, max(tailMin, seconds ?? tailDefault))
    }
}

/// 应用身份只用于本机匹配，显示名称相同并不能证明是同一个程序。
struct AppIdentity: Codable, Equatable {
    let path: String
    let bundleID: String
    var team: String?
    /// 同一安装包可能用不同的产品名。可选显示名仅用于本机设置和菜单，匹配仍核对完整程序身份。
    var displayName: String?
    var title: String {
        if let name = displayName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty { return name }
        return URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
    }

    /// 路径已经解析别名和符号链接。签名团队新增、消失或变化时都须用户复核。
    func matches(path: String, bundleID: String, team: String?) -> Bool {
        self.path == path && self.bundleID == bundleID && self.team == team
    }
}

/// 只保存视频的本地位置及展示所需的元数据，时长单位为秒。
struct ClipFile: Codable, Equatable {
    let path: String
    let duration: Double
    let width: Int
    let height: Int
    var title: String { URL(fileURLWithPath: path).lastPathComponent }
}

/// 开场和循环独立启停。不透明度用百分数，零表示完全不加载该段。
struct Segment: Codable, Equatable {
    var file: ClipFile?
    var enabled = true
    var opacity: Double
    var playable: Bool { file != nil && enabled && opacity > 0 }
}

/// 视频循环、单张尾帧和末段循环共享同一套文件与不透明度，不生成用户素材副本。
enum BackgroundMode: String, Codable, CaseIterable {
    case video, still, tail
    var label: String {
        switch self {
        case .video: return "完整视频"
        case .still: return "尾帧定格"
        case .tail: return "末段循环"
        }
    }
}

/// 画面相对真实窗口的布局。只有拉伸会改变原始宽高比例。
enum Framing: String, Codable, CaseIterable {
    case fit, cover, stretch
    var label: String {
        switch self {
        case .fit: return "完整显示"
        case .cover: return "铺满裁剪"
        case .stretch: return "拉伸铺满"
        }
    }
}

/// 一条绑定拥有独立的两段视频和播放偏好。关闭开场时可只展示循环。
struct BindingRule: Codable, Equatable, Identifiable {
    var id = UUID()
    var app: AppIdentity
    var enabled = false
    var intro = Segment(opacity: 100)
    var loop = Segment(opacity: PlaybackPolicy.shared.backgroundDefault)
    var limit = PlaybackPolicy.shared.defaultLimit
    var fill = true
    // 可选字段兼容原有配置，旧版只保存 fill，缺失模式时维持整段循环。
    var backgroundMode: BackgroundMode?
    var tailDuration: Double?
    var stretchToWindow: Bool?
    /// 勾选后锁定每次应用运行期间的主窗口，预览、文件及对话框不接管背景。
    var mainWindowOnly: Bool?
    var onlyMainWindow: Bool {
        get { mainWindowOnly ?? (app.bundleID == "com.tencent.xinWeChat") }
        set { mainWindowOnly = newValue }
    }

    var mode: BackgroundMode {
        get { backgroundMode ?? .video }
        set { backgroundMode = newValue }
    }
    var framing: Framing {
        get { stretchToWindow == true ? .stretch : fill ? .cover : .fit }
        set {
            stretchToWindow = newValue == .stretch
            fill = newValue != .fit
        }
    }
    /// 用户设定的秒数。实际范围再按视频轨道时长裁定，防止文件被替换后越界。
    var tailSeconds: Double {
        get { PlaybackPolicy.shared.tail(tailDuration) }
        set { tailDuration = PlaybackPolicy.shared.tail(newValue) }
    }
    func tailStart(duration: Double) -> Double { max(0, duration - tailSeconds) }

    /// 定格和末段模式优先用单独选择的背景视频，空缺时直接取开场原片。
    var background: Segment {
        var resolved = loop
        if resolved.file == nil && PlaybackPolicy.shared.allowIntroFallback.contains(mode.rawValue) { resolved.file = intro.file }
        return resolved
    }
    var animatedBackground: Bool { mode != .still && background.playable }
    var playable: Bool { enabled && (intro.playable || background.playable) }

    /// 统一收窄外部配置和界面输入，防止不可见浮层持续占用输入。
    mutating func sanitize() {
        intro.opacity = min(100, max(0, intro.opacity))
        loop.opacity = min(PlaybackPolicy.shared.backgroundMax, max(0, loop.opacity))
        if !PlaybackPolicy.shared.limits.contains(limit) { limit = PlaybackPolicy.shared.defaultLimit }
        if tailDuration != nil { tailDuration = tailSeconds }
        if !intro.playable && !background.playable { enabled = false }
    }
}

/// 一个应用从无进程到全部退出算一次会话。所有时刻来自单调时钟，单位为秒。
struct Session {
    private(set) var running = false
    private var expires: TimeInterval?
    var paused = false
    var loopTime: TimeInterval = 0
    var loopFailed = false

    /// 首次观察时明确区分存量进程与冷启动，重复通知不刷新期限。
    mutating func observe(running: Bool, isNew: Bool, now: TimeInterval) {
        guard running != self.running else { return }
        self = Session()
        self.running = running
        if running && isNew { expires = now + PlaybackPolicy.shared.coldSeconds }
    }

    /// 重播只对当前正在运行的应用有效，避免影响下一次启动。
    mutating func queueReplay(now: TimeInterval) {
        if running { expires = now + PlaybackPolicy.shared.replaySeconds }
    }

    /// 在请求解码前消费一次性机会，切窗、失败或超时均不会再次拦截。
    mutating func claimIntro(now: TimeInterval) -> Bool {
        defer { expires = nil }
        return running && !paused && (expires ?? -.infinity) >= now
    }
}

/// 系统返回的可见普通窗口，坐标以主屏左上角为原点，单位为逻辑点。
struct WindowInfo: Equatable {
    let number: Int
    let pid: Int32
    let frame: CGRect
    /// 窗口自身的不透明度，取值 0 到 1。系统未提供时按正常显示处理。
    var alpha: CGFloat = 1
}

/// 只使用进程归属、窗口前后关系和几何特征，不看标题或内容。
enum WindowPolicy {
    /// 输入按从前到后的顺序排列。遇到可能的遮挡、挂靠面板或模态窗时撤层。
    static func choose(_ windows: [WindowInfo], owner: Int32,
                       onlyMain: Bool = false, pinned: Int? = nil) -> WindowInfo? {
        // 已确认主窗后，短暂出现的输入提示仍由系统排在主窗上方，不为它重启播放器。
        let anchored = onlyMain && pinned != nil
        func isCandidate(_ window: WindowInfo) -> Bool {
            window.pid == owner && window.frame.width >= 300 && window.frame.height >= 180
        }
        guard let index = windows.firstIndex(where: { anchored ? isCandidate($0) : $0.pid == owner }),
              windows[index].frame.width >= 300, windows[index].frame.height >= 180 else { return nil }
        let primary = windows[index]
        if windows.prefix(index).contains(where: {
            if anchored && $0.pid == owner { return false }
            let overlap = $0.frame.intersection(primary.frame)
            return !overlap.isNull && overlap.width > 1 && overlap.height > 1
        }) { return nil }
        // 已锁定的主窗可任意缩放。即使原窗暂时不可见，也不能把大图当成新主窗。
        if onlyMain {
            if let pinned { return primary.number == pinned ? primary : nil }
            return windows.dropFirst(index + 1).contains(where: isCandidate) ? nil : primary
        }
        for below in windows.dropFirst(index + 1) where below.pid == owner {
            let a = primary.frame, b = below.frame
            if b.intersects(a) && b.width > a.width * 1.12 && b.height > a.height * 1.12 {
                return nil
            }
        }
        return primary
    }

    /// 以窗口与各显示器相交的实际面积归属屏幕，避免跨屏拖动时按左上角误判。
    static func display(for frame: CGRect, screens: [CGRect]) -> Int? {
        var best: Int?
        var largest: CGFloat = 0
        for (index, screen) in screens.enumerated() {
            let part = screen.intersection(frame)
            if !part.isNull && part.width * part.height > largest {
                best = index
                largest = part.width * part.height
            }
        }
        return best
    }

    /// 仅在多屏且当前焦点属于另一屏时，允许可见主窗保留不接收点击的背景。
    static func visibleOnOtherDisplay(_ target: WindowInfo, foreground: WindowInfo?, screens: [CGRect]) -> Bool {
        guard screens.count > 1, let screen = display(for: target.frame, screens: screens) else { return false }
        guard let foreground else { return true }
        return display(for: foreground.frame, screens: screens) != screen
    }

    /// 主屏高度用于翻转纵轴。保留副屏的负横坐标和跨屏部分，不重复乘像素倍率。
    static func cocoa(_ rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }
}
