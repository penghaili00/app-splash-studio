import SwiftUI
import AppKit

/// 复用本轮自建宿主和视频。仅使用测试目录，绝不修改用户真实绑定或登录项。
@MainActor
enum EditorFlow {
    static func verify(in folder: URL) async throws {
        let store = PreferencesStore(directory: folder.appendingPathComponent("Settings"))
        let model = Studio(store: store)
        let host = NSHostingController(rootView: StudioView(model: model, monitor: model.monitor))
        let window = NSWindow(contentViewController: host)
        window.setContentSize(NSSize(width: 1000, height: 710))
        window.isReleasedWhenClosed = false
        window.center()
        // 编辑器检查无需激活或抢占用户桌面，后台也能验证首帧和播放进度。
        window.orderBack(nil)
        defer {
            model.closeSettings()
            model.monitor.stop()
            window.close()
        }
        try await snapshot(host.view, url: folder.appendingPathComponent("welcome.png"))
        let app = folder.appendingPathComponent("WindowSample.app")
        let clip = folder.appendingPathComponent("sample.mp4")
        model.addApp(app)
        model.addApp(app)
        try await MacFlow.expect("编辑器重复添加定位原绑定") { model.prefs.rules.count == 1 && model.draft != nil }
        model.loadFile(clip, intro: true)
        try await MacFlow.expect("选择开场并完成解码检查") { model.draft?.intro.playable == true }
        model.loadFile(clip, intro: false)
        try await MacFlow.expect("选择独立循环素材") { model.draft?.loop.playable == true }
        model.draft?.loop.opacity = 23
        try await snapshot(host.view, url: folder.appendingPathComponent("editor.png"))
        model.playPreview()
        try await MacFlow.expect("预览开场不拉起目标") {
            model.preview.phase == .intro && model.preview.ready && model.monitor.playbacks.values.allSatisfy { $0.observed == nil }
        }
        try await MacFlow.expect("开场片尾自动进入循环", timeout: 7) { model.preview.phase == .loop && model.preview.ready }
        try await MacFlow.expect("循环接近首个片尾", timeout: 6) { model.preview.position > 4.4 }
        try await MacFlow.expect("过片尾后自动续播") { model.preview.position < 1.5 && model.preview.phase == .loop }
        // 在播放期间拖动滑杆应该实时更新画面，而不是打断预览。
        model.draft?.loop.opacity = 31
        try await MacFlow.expect("循环预览实时调整透明度", timeout: 1) {
            model.preview.ready && abs((model.preview.view.video?.opacity ?? 0) - 0.31) < 0.01
        }
        model.draft?.loop.opacity = 23
        model.preview.setPaused(true)
        try await MacFlow.expect("预览暂停不影响真实会话") { model.preview.paused && model.monitor.playbacks.values.allSatisfy { !$0.movie.hasPlayer } }
        model.save()
        let saved = try store.read()
        try await MacFlow.expect("保存后读回独立参数并释放预览") {
            !model.dirty && saved.rules.first?.loop.opacity == 23 && saved.rules.first?.intro.opacity == 100 && !model.preview.hasPlayer
        }
        // 菜单可在设置页有草稿时操作。只落盘指定的开关，不能顺带提交滑杆和素材修改。
        guard let original = saved.rules.first else { throw MacFlow.Failure(reason: "缺少已保存绑定") }
        model.draft?.loop.opacity = 39
        model.toggleBinding(original.id, effect: .intro)
        let menuSaved = try store.read()
        try await MacFlow.expect("菜单开关同步到草稿，未保存的透明度保留在编辑器") {
            model.draft?.intro.enabled == false && model.draft?.loop.opacity == 39 && model.dirty &&
            menuSaved.rules.first?.loop.opacity == 23 && menuSaved.rules.first?.intro.enabled == false
        }
        model.toggleGlobal(.background)
        model.revert()
        try await MacFlow.expect("取消编辑保留菜单开关，关闭两段仍能找到绑定") {
            model.draft?.loop.opacity == 23 && model.draft?.intro.enabled == false &&
            model.draft?.loop.enabled == true && !model.prefs.effective(original).background.playable &&
            model.monitor.states[original.id] == "全局已关闭"
        }
        model.toggleBinding(original.id, effect: .intro)
        model.toggleGlobal(.background)
        let recovered = try store.read()
        try await MacFlow.expect("恢复菜单开关不产生额外草稿或改变其他设置") {
            recovered == saved && model.draft == original && !model.dirty
        }
        let report = model.diagnostics()
        try await MacFlow.expect("诊断可核对运行概况且不含路径和素材名") {
            report.contains("应用数量 1") && !report.contains(app.path) && !report.contains(clip.lastPathComponent)
                && !report.contains("WindowSample") && !report.contains("local.splashstudio.fixture")
        }
        // 特意使用 5 秒测试片和 2 秒尾段，验证跨接缝后不会回到原片开头。
        model.draft?.mode = .tail
        model.draft?.tailSeconds = 2
        model.draft?.framing = .stretch
        try await snapshot(host.view, url: folder.appendingPathComponent("tail.png"))
        model.playPreview(.loop)
        try await MacFlow.expect("末段从第 3 秒起播，窗口拉伸适配") {
            model.preview.ready && model.preview.position >= 2.97 && model.preview.position < 4.5 &&
                model.preview.view.video?.videoGravity == .resize
        }
        try await MacFlow.expect("末段接近片尾") { model.preview.position > 4.5 }
        try await MacFlow.expect("末段重复后仍在最后两秒") { model.preview.position >= 2.97 && model.preview.position < 3.8 }
        model.draft?.mode = .still
        model.draft?.framing = .fit
        model.playPreview(.loop)
        try await MacFlow.expect("定格显示尾帧并完全释放解码器") {
            model.preview.ready && !model.preview.hasPlayer && model.preview.view.still?.contents != nil &&
                model.preview.view.still?.contentsGravity == .resizeAspect && (model.preview.stillSeconds ?? 0) > 4.94
        }
        model.draft?.loop.opacity = 18
        try await MacFlow.expect("尾帧实时调节不透明度") {
            abs((model.preview.view.still?.opacity ?? 0) - 0.18) < 0.01
        }
        model.playPreview(.loop)
        model.preview.stop()
        try await Task.sleep(nanoseconds: 280_000_000)
        try await MacFlow.expect("取消后迟到的尾帧不再显示") {
            !model.preview.ready && model.preview.view.still == nil && !model.preview.hasPlayer
        }
        model.draft?.loop.opacity = 8
        model.revert()
        try await MacFlow.expect("取消改动保留上次保存结果") { model.draft?.loop.opacity == 23 }
        let broken = folder.appendingPathComponent("bad.mp4")
        try Data("invalid".utf8).write(to: broken)
        model.loadFile(broken, intro: true)
        try await MacFlow.expect("无效视频不破坏已有开场") {
            !model.checking && !model.notice.isEmpty && model.draft?.intro.file == saved.rules.first?.intro.file
        }
        window.setContentSize(NSSize(width: 930, height: 660))
        try await snapshot(host.view, url: folder.appendingPathComponent("minimum.png"))
        model.toggleAll()
        let paused = try store.read().paused
        try await MacFlow.expect("全局暂停跨读取保留") { paused }
        try store.clear()
        try await MacFlow.expect("清除配置不改动宿主和视频") {
            !FileManager.default.fileExists(atPath: store.file.path) && FileManager.default.fileExists(atPath: clip.path)
                && FileManager.default.fileExists(atPath: app.path)
        }
    }

    /// 只将当前自建视图绘制到内存，便于检查布局，不读取任何屏幕像素。
    private static func snapshot(_ view: NSView, url: URL) async throws {
        try await Task.sleep(nanoseconds: 400_000_000)
        view.layoutSubtreeIfNeeded()
        let rect = view.bounds
        guard let rep = view.bitmapImageRepForCachingDisplay(in: rect) else { throw MacFlow.Failure(reason: "布局导出") }
        view.cacheDisplay(in: rect, to: rep)
        try rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
