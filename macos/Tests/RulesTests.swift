import CoreGraphics
import Foundation

/// 使用人工时钟重放启动与窗口事件，避免把观察器的真实时序写死在测试中。
@main
struct RulesTests {
    /// 每条断言单独计数，失败即停，输出具体行为。
    static func main() throws {
        var passed = 0
        func check(_ value: Bool, _ message: String) {
            guard value else { fatalError(message) }
            passed += 1
        }
        let policy = PlaybackPolicy.shared
        check(policy.mainWindowHelp.contains("当前应用") && policy.mainWindowHelp.contains("保存"), "主窗口提示解释单应用范围和生效时机")
        check(policy.enabledHelp.contains("当前应用") && policy.enabledHelp.contains("保留"), "动画总开关提示解释保留绑定")
        check(policy.loginHelp.contains("管理器") && policy.loginHelp.contains("立即"), "登录提示解释即时全局设置")
        check(policy.limits.contains(policy.defaultLimit) && policy.tail(nil) == 2, "新绑定的默认值在控件范围内")
        let front = WindowInfo(number: 18, pid: 8, frame: CGRect(x: -420, y: 60, width: 720, height: 540))
        let other = WindowInfo(number: 21, pid: 9, frame: front.frame)
        let dialog = WindowInfo(number: 19, pid: 8, frame: CGRect(x: -270, y: 120, width: 420, height: 300))
        let normal = WindowInfo(number: 29, pid: 8, frame: CGRect(x: 360, y: 120, width: 720, height: 540))
        check(WindowPolicy.choose([front], owner: 8) == front, "可见主窗")
        check(WindowPolicy.choose([other, front], owner: 8) == nil, "遮挡时隐藏")
        check(WindowPolicy.choose([dialog, front], owner: 8) == nil, "不能盖住面板")
        check(WindowPolicy.choose([normal, front], owner: 8) == normal, "同进程两窗跟随最前")
        check(WindowPolicy.choose([front], owner: 9) == nil, "不同进程严格隔离")
        check(WindowPolicy.cocoa(front.frame, primaryHeight: 900).origin == CGPoint(x: -420, y: 300), "副屏负坐标转换")

        // 查看器可能比主窗更大，也可能与主窗重叠。首次有歧义时宁可暂不显示。
        let viewer = WindowInfo(number: 55, pid: 8, frame: front.frame.insetBy(dx: -180, dy: -130))
        check(WindowPolicy.choose([viewer, front], owner: 8, onlyMain: true) == nil, "首次同时看到多窗不猜测")
        check(WindowPolicy.choose([viewer, front], owner: 8, onlyMain: true, pinned: 18) == nil, "大图查看器不得接管")
        check(WindowPolicy.choose([normal], owner: 8, onlyMain: true, pinned: 18) == nil, "主窗隐藏不切给文件窗口")
        check(WindowPolicy.choose([front, viewer], owner: 8, onlyMain: true, pinned: 18) == front, "聊天在前时忽略后面的查看器大小")
        let tip = WindowInfo(number: 56, pid: 8, frame: CGRect(x: 0, y: 80, width: 140, height: 32))
        check(WindowPolicy.choose([tip, front], owner: 8, onlyMain: true, pinned: 18) == front, "临时提示不打断聊天")
        check(WindowPolicy.choose([other, front], owner: 8, onlyMain: true, pinned: 18) == nil, "其他应用遮挡时不置顶")
        // 相邻多屏的坐标可能为负，按实际相交面积决定窗口主要显示在哪块屏幕。
        let screens = [CGRect(x: 0, y: 0, width: 1500, height: 900), CGRect(x: -1900, y: 0, width: 1900, height: 1080)]
        check(WindowPolicy.display(for: front.frame, screens: screens) == 1, "跨屏窗口归入占比更大的副屏")
        check(WindowPolicy.display(for: normal.frame, screens: screens) == 0, "主屏窗口正确归属")
        check(WindowPolicy.display(for: normal.frame.offsetBy(dx: 3000, dy: 0), screens: screens) == nil, "屏幕拔出不再跟随")
        check(WindowPolicy.visibleOnOtherDisplay(front, foreground: normal, screens: screens), "操作主屏时副屏可继续循环")
        check(!WindowPolicy.visibleOnOtherDisplay(front, foreground: other, screens: screens), "同屏切到其他应用撤层")
        check(!WindowPolicy.visibleOnOtherDisplay(front, foreground: nil, screens: [screens[0]]), "单屏后台仍不显示")
        var life = Session()
        life.observe(running: true, isNew: false, now: 0)
        check(!life.claimIntro(now: 1), "已开或托盘进程不补播")
        life.observe(running: false, isNew: false, now: 2)
        life.observe(running: true, isNew: true, now: 3)
        check(life.claimIntro(now: 4), "冷启动播一次")
        life.observe(running: true, isNew: true, now: 5)
        check(!life.claimIntro(now: 6), "重复启动通知或重建窗口不重播")
        life.queueReplay(now: 7)
        check(life.claimIntro(now: 8) && !life.claimIntro(now: 9), "手动重播一次")
        life.queueReplay(now: 10)
        check(!life.claimIntro(now: 41), "重播请求过期")
        life.observe(running: false, isNew: false, now: 42)
        life.observe(running: true, isNew: true, now: 43)
        check(!life.claimIntro(now: 59), "超时不补开场")
        life.paused = true
        life.observe(running: true, isNew: false, now: 60)
        check(life.paused, "自动恢复不得取消手动暂停")
        life.observe(running: false, isNew: false, now: 61)
        check(!life.paused, "退出清理手动暂停")

        var row = BindingRule(app: AppIdentity(path: "/Example.app", bundleID: "test.example", team: nil))
        row.intro.file = ClipFile(path: "/intro.mp4", duration: 3, width: 640, height: 360)
        row.loop.file = row.intro.file
        row.enabled = true
        check(row.intro.playable && row.loop.playable, "两段独立启用")
        row.intro.opacity = 0
        check(!row.intro.playable && row.loop.playable, "零透明度不创建拦截窗")
        row.loop.enabled = false
        check(!row.playable, "无有效播放段")
        row.loop.enabled = true
        row.loop.opacity = 300
        row.sanitize()
        check(row.loop.opacity == 60, "限制背景透明度")
        check(!row.app.matches(path: "/Other/Example.app", bundleID: "test.example", team: nil), "同名不同路径")
        check(!row.app.matches(path: row.app.path, bundleID: "other", team: nil), "同路径不同应用")
        var signed = row.app
        signed.team = "TEST"
        check(!signed.matches(path: signed.path, bundleID: signed.bundleID, team: "OTHER"), "签名身份变化")

        // 旧文件没有背景模式和窗口拉伸字段，解码后保持原来的整段及裁剪行为。
        let old = try JSONEncoder().encode(row)
        let decoded = try JSONDecoder().decode(BindingRule.self, from: old)
        check(decoded.mode == .video && decoded.framing == .cover, "旧配置保留整段和铺满")
        check(!decoded.onlyMainWindow, "普通应用默认仍支持切换主窗口")
        var messaging = decoded
        messaging.app = AppIdentity(path: "/Messaging.app", bundleID: "com.tencent.xinWeChat", team: nil)
        check(messaging.onlyMainWindow, "旧微信绑定自动保护查看器")
        messaging.onlyMainWindow = false
        check(try !JSONDecoder().decode(BindingRule.self, from: JSONEncoder().encode(messaging)).onlyMainWindow, "可保存单独的窗口偏好")
        // 多个产品共用一个应用包名时，用户的显示名称只影响界面，不参与安全匹配。
        var labeled = decoded
        labeled.app.displayName = "示例编辑器"
        let sharedHost = try JSONDecoder().decode(BindingRule.self, from: JSONEncoder().encode(labeled))
        check(sharedHost.app.title == "示例编辑器" && decoded.app.title == "Example", "旧绑定沿用程序名，独立显示名可回读")
        check(sharedHost.app.matches(path: row.app.path, bundleID: row.app.bundleID, team: row.app.team), "修改显示名不会替换匹配身份")
        var alt = decoded
        alt.loop.file = nil
        check(!alt.background.playable, "完整视频模式不擅自引用开场")
        alt.mode = .tail
        alt.tailSeconds = 2
        check(alt.background.file == alt.intro.file && alt.background.playable, "末段可复用开场源")
        check(alt.tailStart(duration: 7.6) == 5.6, "末段以原片片尾计算")
        check(alt.tailStart(duration: 0.3) == 0, "短片的末段不能越界")
        alt.mode = .still
        check(alt.background.playable && !alt.animatedBackground, "定格无需动态解码")
        alt.framing = .stretch
        let roundTrip = try JSONDecoder().decode(BindingRule.self, from: JSONEncoder().encode(alt))
        check(roundTrip.framing == .stretch && roundTrip.mode == .still, "定格和自适应模式保存")
        alt.framing = .fit
        check(!alt.fill && alt.framing == .fit, "保留完整显示")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = PreferencesStore(directory: root)
        var prefs = Preferences()
        prefs.rules = [row]
        try store.write(prefs)
        check(try store.read().rules == [row], "本地配置往返")
        prefs.paused = true
        try store.write(prefs)
        try Data("{".utf8).write(to: store.file)
        check(try !store.read().paused, "损坏时恢复备份")
        try Data(#"{"version":999}"#.utf8).write(to: store.file)
        do {
            _ = try store.read()
            check(false, "新版配置不可回退覆盖")
        } catch PreferencesError.newerVersion { check(true, "阻止降级写入") }
        print("PASS · \(passed) 项行为断言")
    }
}
