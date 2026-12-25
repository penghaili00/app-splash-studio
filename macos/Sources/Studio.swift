import AppKit
import SwiftUI
import ServiceManagement
import UniformTypeIdentifiers

/// 管理器的编辑状态与已保存设置分离。预览和文件检查都不会启动目标应用。
@MainActor
final class Studio: ObservableObject {
    @Published private(set) var prefs = Preferences()
    @Published var draft: BindingRule?
    @Published var notice = ""
    @Published var checking = false
    @Published private(set) var loginStatus = SMAppService.mainApp.status
    @Published private(set) var readOnly = false
    let monitor = Monitor()
    let preview = Movie()
    let store: PreferencesStore
    private var inspection: Task<Void, Never>?
    private var requestID = UUID()
    var dirty: Bool {
        guard let draft else { return false }
        return prefs.rules.first { $0.id == draft.id } != draft
    }

    init(store: PreferencesStore) {
        self.store = store
        do {
            prefs = try store.read()
            draft = prefs.rules.first
            if store.recovered { notice = "已从上一次有效设置恢复，请核对后再保存。" }
        } catch {
            readOnly = true
            notice = "设置来自更新的版本或无法读取。原文件已保留，请检查设置文件夹。"
        }
        monitor.start(prefs)
    }

    /// 写入成功后才切换运行规则，保存失败时保留可继续编辑的草稿。
    @discardableResult
    private func commit(_ next: Preferences) -> Bool {
        guard !readOnly else { return false }
        do {
            try store.write(next)
            prefs = next
            monitor.apply(next)
            notice = ""
            return true
        } catch {
            notice = "设置未保存，请检查存储空间和文件权限。"
            return false
        }
    }

    /// 只有用户明确放弃才切换存在未保存改动的编辑对象。
    private func allowSwitch() -> Bool {
        guard dirty else { return true }
        let alert = NSAlert()
        alert.messageText = "要放弃当前未保存的更改吗？"
        alert.addButton(withTitle: "继续编辑")
        alert.addButton(withTitle: "放弃更改")
        return alert.runModal() == .alertSecondButtonReturn
    }

    /// 修改选择时停止预览，旧的异步文件检查即使完成也不再能够覆盖草稿。
    private func select(_ row: BindingRule?) {
        cancelInspection()
        preview.stop()
        draft = row
        if !readOnly { notice = "" }
    }

    func edit(_ row: BindingRule) {
        if draft?.id != row.id && allowSwitch() { select(row) }
    }

    func revert() { select(prefs.rules.first { $0.id == draft?.id }) }

    /// 选择已安装应用，重新定位时保留原有媒体和参数。
    func chooseApp(replacing: Bool = false) {
        guard !readOnly, replacing || allowSwitch() else { return }
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.applicationBundle]
        picker.directoryURL = URL(fileURLWithPath: "/Applications")
        picker.prompt = replacing ? "重新绑定" : "添加应用"
        picker.message = "选择原来的应用程序，保留它的图标和启动方式。"
        guard picker.runModal() == .OK, let url = picker.url else { return }
        addApp(url, replacing: replacing)
    }

    /// 路径去重，同名但安装位置不同的程序允许分别配置。
    func addApp(_ url: URL, replacing: Bool = false) {
        guard let target = AppIdentity.inspect(url) else {
            notice = "请选择本机上可用的其他 .app 应用。"
            return
        }
        if let row = prefs.rules.first(where: { $0.app.path == target.path }) {
            if replacing {
                if row.id != draft?.id { notice = "该应用已添加，请从左侧选择。" }
                else { draft?.app = target }
            } else { select(row) }
            return
        }
        if replacing {
            draft?.app = target
        } else {
            let item = BindingRule(app: target)
            var next = prefs
            next.rules.append(item)
            if commit(next) { select(item) }
        }
    }

    /// 新素材先验证本地解码能力，验证失败时保留原片。
    func chooseFile(intro: Bool) {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.mpeg4Movie]
        picker.prompt = "选择视频"
        picker.message = "本机 MP4 视频，推荐 H.264、1080p 以内。播放时静音。"
        guard picker.runModal() == .OK, let url = picker.url else { return }
        loadFile(url, intro: intro)
    }

    func loadFile(_ url: URL, intro: Bool) {
        cancelInspection()
        preview.stop()
        checking = true
        let token = requestID
        inspection = Task { [weak self] in
            let file = try? await LocalFile.inspect(url)
            guard let self, !Task.isCancelled, token == self.requestID else { return }
            self.checking = false
            guard let file, var current = self.draft else {
                self.notice = "这段视频无法解码，请选择本地可播放的 MP4。"
                return
            }
            let first = current.intro.file == nil && current.loop.file == nil
            if intro {
                current.intro.file = file
                current.intro.enabled = true
            } else {
                current.loop.file = file
                current.loop.enabled = true
            }
            if first { current.enabled = true }
            self.notice = ""
            self.draft = current
        }
    }

    private func cancelInspection() {
        requestID = UUID()
        inspection?.cancel()
        inspection = nil
        checking = false
    }

    func save() {
        guard var row = draft, let index = prefs.rules.firstIndex(where: { $0.id == row.id }) else { return }
        row.sanitize()
        var next = prefs
        next.rules[index] = row
        if commit(next) { select(row) }
    }

    /// 移除只影响应用绑定，不访问或删除用户的应用和媒体。
    func remove() {
        guard let row = draft else { return }
        let alert = NSAlert()
        alert.messageText = "移除「\(row.app.title)」的绑定？"
        alert.informativeText = "原应用和视频文件都会保留。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "移除绑定")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        var next = prefs
        next.rules.removeAll { $0.id == row.id }
        if commit(next) { select(next.rules.first) }
    }

    /// 预览可以独立于绑定总开关运行，控制权与真实桌面会话隔离。
    func playPreview(_ only: Movie.Phase? = nil) {
        guard let row = draft else { return }
        preview.preview(row, only: only)
    }

    func toggleAll() {
        var next = prefs
        next.paused.toggle()
        if commit(next) && next.paused { preview.stop() }
    }

    /// 菜单即时生效。全局限制独立于「全部暂停」，也不会保存正在编辑的草稿。
    func toggleGlobal(_ effect: Effect) {
        var next = prefs
        next.toggleGlobal(effect)
        _ = commit(next)
    }

    /// 菜单操作已保存的绑定。只把本次变动的开关合入同一应用的草稿，保留其他未保存调整。
    func toggleBinding(_ id: UUID, effect: Effect? = nil) {
        guard let index = prefs.rules.firstIndex(where: { $0.id == id }),
              !checking || draft?.id != id else { return }
        var next = prefs
        let prior = prefs.rules[index]
        if let effect {
            guard next.toggleEffect(effect, for: id) else { return }
        } else {
            guard prior.intro.playable || prior.background.playable else { return }
            next.rules[index].enabled.toggle()
        }
        guard commit(next), var current = draft, current.id == id else { return }
        let saved = next.rules[index]
        if prior.enabled != saved.enabled { current.enabled = saved.enabled }
        if effect == .intro { current.intro.enabled = saved.intro.enabled }
        if effect == .background { current.loop.enabled = saved.loop.enabled }
        draft = current
    }

    /// 登录项以系统返回值为准。只有用户操作才调用注册接口。
    func changeLogin(_ enabled: Bool) {
        Task {
            do {
                if enabled { try SMAppService.mainApp.register() }
                else { try await SMAppService.mainApp.unregister() }
                notice = ""
            } catch {
                notice = "未能更改登录项。请先将管理器放入“应用程序”，再检查系统登录项。"
            }
            refreshLogin()
        }
    }

    func refreshLogin() { loginStatus = SMAppService.mainApp.status }

    /// 只拼接明确允许的数值和枚举，不导出绑定详情、进程、用户配置或错误原文。
    func diagnostics() -> String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let scales = NSScreen.screens.map { String(format: "%.1f×", $0.backingScaleFactor) }.joined(separator: "、")
        // 各显示器独立播放，诊断只汇总次数和耗时，不导出应用名称或素材。
        let movies = monitor.playbacks.values.map(\.movie)
        let shown = movies.reduce(0) { $0 + $1.showCount }
        let failed = movies.reduce(0) { $0 + $1.failureCount }
        let latency = movies.compactMap(\.lastReadyMS).max().map { "\($0) 毫秒" } ?? "暂无"
        return [
            "App Splash Studio · 当前会话",
            "macOS \(version.majorVersion).\(version.minorVersion).\(version.patchVersion)",
            "显示器倍率 \(scales)",
            "应用数量 \(prefs.rules.count)　启用 \(prefs.rules.filter(\.playable).count)",
            "全部暂停 \(prefs.paused ? "是" : "否")",
            "浮层播放段数 \(shown)　失败次数 \(failed)",
            "各应用最近一次画面就绪最长耗时 \(latency)"
        ].joined(separator: "\n")
    }

    /// 用户先查看完整内容，再自主选择是否保存本地纯文本，管理器不上传诊断。
    func reviewDiagnostics() {
        let report = diagnostics()
        let alert = NSAlert()
        alert.messageText = "查看诊断信息"
        alert.informativeText = report
        alert.addButton(withTitle: "关闭")
        alert.addButton(withTitle: "保存到本机…")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        let dialog = NSSavePanel()
        dialog.allowedContentTypes = [.plainText]
        dialog.nameFieldStringValue = "App Splash Studio 运行诊断.txt"
        guard dialog.runModal() == .OK, let file = dialog.url else { return }
        do { try report.write(to: file, atomically: true, encoding: .utf8) }
        catch { notice = "未能写入诊断信息，请另选保存位置。" }
    }

    /// 卸载前的可选清理入口。保留所有目标、视频及其他程序的设置。
    func clearAndExit() {
        let alert = NSAlert()
        alert.messageText = "清除管理器的全部设置并退出？"
        alert.informativeText = "仅移除本程序的登录项、绑定和备份。保留应用和视频，之后可自行将管理器移到废纸篓。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "清除并退出")
        guard !readOnly, alert.runModal() == .alertSecondButtonReturn else { return }
        Task {
            do {
                refreshLogin()
                if loginStatus == .enabled || loginStatus == .requiresApproval {
                    try await SMAppService.mainApp.unregister()
                }
                try store.clear()
                NSApp.terminate(nil)
            } catch {
                refreshLogin()
                notice = "清理未完成，请核对登录项和设置文件夹。"
            }
        }
    }

    /// 关闭管理窗口时终止预览，后台仍按已保存的规则工作。
    func closeSettings() {
        cancelInspection()
        preview.stop()
    }
}
