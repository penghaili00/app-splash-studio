import AppKit
import AVFoundation

/// 在用户指定的临时目录创建纯色移动色块无声视频，不引入任何外部资源。
enum TestClip {
    static func make(_ url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let settings: [String: Any] = [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 640, AVVideoHeightKey: 360]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 640, kCVPixelBufferHeightKey as String: 360])
        writer.add(input)
        guard writer.startWriting() else { throw CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        for index in 0..<120 {
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing else { throw CocoaError(.fileWriteUnknown) }
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            var output: CVPixelBuffer?
            guard let pool = adaptor.pixelBufferPool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &output) == kCVReturnSuccess,
                  let buffer = output else { throw CocoaError(.fileWriteUnknown) }
            CVPixelBufferLockBaseAddress(buffer, [])
            let stride = CVPixelBufferGetBytesPerRow(buffer) / 4
            let pixels = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt32.self)
            for y in 0..<360 {
                let row = pixels.advanced(by: y * stride)
                row.update(repeating: 0xff2640a7, count: 640)
                row.advanced(by: index * 4).update(repeating: 0xff36d5aa, count: 90)
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(index), timescale: 24)) else { throw CocoaError(.fileWriteUnknown) }
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw CocoaError(.fileWriteUnknown) }
    }
}

/// 本机图形集成验证。只启动同轮生成的测试宿主，失败也回收已启动的窗口。
@main @MainActor
enum MacFlow {
    static let monitor = Monitor()
    static let folder = URL(fileURLWithPath: CommandLine.arguments[1])
    static var host: NSRunningApplication?
    struct Failure: Error { let reason: String }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            var result: Int32 = 0
            do { try await test() }
            catch {
                print("FAIL", error, "状态", Array(monitor.states.values), "目标在前台", host?.isActive == true,
                      "可见浮层数", monitor.playbacks.values.filter { $0.panel.isVisible }.count)
                result = 1
            }
            monitor.stop()
            host?.terminate()
            exit(result)
        }
        app.run()
    }

    /// 等待真实异步结果，不以固定延迟代替断言。
    static func expect(_ title: String, timeout: Double = 4, _ predicate: () -> Bool) async throws {
        let start = ProcessInfo.processInfo.systemUptime
        while !predicate() {
            if ProcessInfo.processInfo.systemUptime - start > timeout { throw Failure(reason: title) }
            try await Task.sleep(nanoseconds: 40_000_000)
        }
        print("PASS", title)
    }

    static func command(_ action: String) throws {
        try action.write(to: folder.appendingPathComponent("action"), atomically: true, encoding: .utf8)
    }

    /// 直接检查系统窗口排序，鼠标穿透时不能靠点击命中判断哪一个画面在上方。
    static func overlayIsAbove(_ panel: NSWindow, _ target: Int) -> Bool {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String:Any]] ?? []
        let ids = windows.compactMap { $0[kCGWindowNumber as String] as? Int }
        guard let a = ids.firstIndex(of: panel.windowNumber), let b = ids.firstIndex(of: target) else { return false }
        return a < b
    }

    /// 必须在非预览路径上验证真正的系统窗口、播放器状态及鼠标穿透开关。
    static func test() async throws {
        print("测试屏幕倍率", NSScreen.screens.map(\.backingScaleFactor))
        let url = folder.appendingPathComponent("sample.mp4")
        try await TestClip.make(url)
        if CommandLine.arguments.contains("--editor") {
            try await EditorFlow.verify(in: folder)
            return
        }
        let clip = try await LocalFile.inspect(url)
        let bundle = folder.appendingPathComponent("WindowSample.app")
        guard let identity = AppIdentity.inspect(bundle) else { throw Failure(reason: "读取测试应用身份") }
        var row = BindingRule(app: identity)
        row.enabled = true
        let switching = CommandLine.arguments.contains("--switching")
        if switching {
            row.onlyMainWindow = true
            row.limit = 3
        }
        let exitOnly = CommandLine.arguments.contains("--exit")
        let spaces = CommandLine.arguments.contains("--spaces")
        if exitOnly || spaces { row.onlyMainWindow = true }
        else { row.intro.file = clip }
        row.loop.file = clip
        var prefs = Preferences()
        prefs.rules = [row]
        monitor.start(prefs)
        let options = NSWorkspace.OpenConfiguration()
        // 桌面往返只观察原窗口，不需要让测试程序轮询动作文件。
        if !spaces { options.arguments = [folder.appendingPathComponent("action").path] }
        options.createsNewApplicationInstance = true
        host = try await NSWorkspace.shared.openApplication(at: bundle, configuration: options)
        let output = monitor.playback(for: row.id)
        let panel = output.panel
        let movie = output.movie
        if spaces {
            try await verifySpaceReturn(output, id: row.id)
            return
        }
        if exitOnly {
            try await verifyExit(output, id: row.id)
            return
        }
        try await expect("冷启动显示开场并保持目标焦点") {
            movie.phase == .intro && movie.ready && panel.isVisible && !panel.ignoresMouseEvents && host?.isActive == true
        }
        try await expect("开场画面时间前进") { movie.position > 0.16 }
        try await expect("开场命中测试面板") { NSWindow.windowNumber(at: NSPoint(x: panel.frame.midX, y: panel.frame.midY), belowWindowWithWindowNumber: 0) == panel.windowNumber }
        let first = panel.frame
        guard let original = output.observed else { throw Failure(reason: "缺少原始窗口") }
        guard let opening = movie.view.video else { throw Failure(reason: "开场没有画面") }
        // 仅在测试面板内部派发，不向其他应用合成或发送系统点击。
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let event = NSEvent.mouseEvent(with: type, location: .init(x: 50, y: 50), modifierFlags: [],
                                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                                               context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                panel.sendEvent(event)
            }
        }
        // 切换瞬间就检查，防止先隐藏浮层再显示背景也能通过最终状态断言。
        guard panel.isVisible && panel.ignoresMouseEvents && opening.superlayer === movie.view.layer else {
            throw Failure(reason: "点击跳过时丢帧或没有立即放行鼠标")
        }
        try await verifyFade(opening, output: output)
        try await expect("点击跳过后循环、穿透且不抢焦点", timeout: 2) {
            movie.phase == .loop && movie.ready && panel.isVisible && panel.ignoresMouseEvents && host?.isActive == true
        }
        try await expect("循环解码进行中") { movie.position > 0.15 }
        try await expect("循环命中底层目标") { NSWindow.windowNumber(at: NSPoint(x: panel.frame.midX, y: panel.frame.midY), belowWindowWithWindowNumber: 0) == original.number }
        if switching {
            try await verifyFocus(output, id: row.id)
            monitor.replay(row.id)
            try await expect("重播进入开场") { movie.ready && movie.phase == .intro && panel.isVisible }
            guard let replay = movie.view.video else { throw Failure(reason: "重播没有画面") }
            try await expect("自动交接开始") { movie.phase != .intro }
            try await verifyFade(replay, output: output)
            try await verifyReturn(output, row: row)
            try await verifyExit(output, id: row.id)
            return
        }
        try command("resize")
        try await expect("缩放跟随") { first.size != panel.frame.size && panel.frame == output.observed?.frame }
        let before = panel.screen
        if NSScreen.screens.count > 1 {
            try command("screen")
            try await expect("跨屏后仍与原窗口对齐") {
                panel.isVisible && panel.screen != before && panel.frame == output.observed?.frame && output.observed?.number == original.number
            }
        }
        try await expect("窗口缩放后播放器画布同步更新", timeout: 1) {
            movie.view.bounds.size == panel.frame.size && movie.view.video?.frame == movie.view.bounds
        }
        // 重放滑动桌面时系统对两扇窗同时施加的 119 点位移，逻辑位置不应跟着累加。
        let logical = panel.frame
        let shifted = WindowInfo(number: original.number, pid: original.pid, frame: logical.offsetBy(dx: 119, dy: 0))
        panel.align(to: shifted, lift: false, displayedFrame: shifted.frame)
        guard panel.frame == logical else { throw Failure(reason: "桌面滑动时重复位移") }
        print("PASS 系统已同步滑动时保持浮层逻辑位置")
        // 重现应用响应鼠标后把自身主窗提到浮层前方的顺序变化，不合成全局点击。
        let oldCount = movie.showCount
        panel.order(.below, relativeTo: original.number)
        // 等窗口服务器完成排序，再让主线程的通知和定时器恢复它，避免测试错过瞬间翻转。
        CATransaction.flush()
        let deadline = ProcessInfo.processInfo.systemUptime + 0.2
        while overlayIsAbove(panel, original.number) && ProcessInfo.processInfo.systemUptime < deadline {
            usleep(2_000)
        }
        try await expect("确认主窗确实盖住背景", timeout: 0.2) { !overlayIsAbove(panel, original.number) }
        try await expect("同窗被点击置前后恢复背景层级且不重新播放", timeout: 1) {
            overlayIsAbove(panel, original.number) && movie.showCount == oldCount && panel.ignoresMouseEvents
        }
        try command("dialog")
        try await expect("小面板遮挡时撤层") { !panel.isVisible && !movie.hasPlayer }
        try command("close")
        try await expect("撤销遮挡只接循环") { panel.isVisible && movie.phase == .loop }
        try command("second")
        try await expect("切到第二主窗不重播") {
            panel.isVisible && movie.phase == .loop && output.observed?.number != original.number
        }
        try command("close")
        try await expect("回到第一主窗") { panel.isVisible && output.observed?.number == original.number }
        monitor.togglePause(row.id)
        try await expect("手动暂停") { movie.paused }
        try command("minimize")
        try await expect("最小化隐藏并释放播放器") { !panel.isVisible && !movie.hasPlayer }
        try command("restore")
        try await expect("恢复后保持手动暂停") { panel.isVisible && movie.phase == .loop && movie.paused }
        monitor.togglePause(row.id)
        try await expect("继续循环") { panel.isVisible && !movie.paused && movie.position > 0.3 }
        monitor.replay(row.id)
        try await expect("手动重播一次") { panel.isVisible && movie.phase == .intro }
        movie.skip()
        try await expect("重播跳过后仍可接回背景") { panel.isVisible && movie.phase == .loop }
        prefs.paused = true
        monitor.apply(prefs)
        try await expect("全部暂停撤层") { !panel.isVisible && !movie.hasPlayer }
        prefs.paused = false
        monitor.apply(prefs)
        try await expect("恢复不补播") { panel.isVisible && movie.phase == .loop }
        // 主窗限定时，查看器、文件窗和短暂弹窗均不接管背景，返回不重复解码首帧。
        prefs.rules[0].onlyMainWindow = true
        prefs.rules[0].mode = .tail
        monitor.apply(prefs)
        try await expect("限定模式锁定原主窗") {
            panel.isVisible && output.observed?.number == original.number && movie.ready && movie.position >= 2.97
        }
        let plays = movie.showCount
        // 让真实的目标进程反复提窗。全过程检查层级而非事后恢复，并核对鼠标仍命中目标。
        let ack = folder.appendingPathComponent("action.ack")
        var samples = 0
        for index in 0..<6 {
            let action = "raise-\(index)"
            try command(action)
            let start = ProcessInfo.processInfo.systemUptime
            repeat {
                guard panel.isVisible && overlayIsAbove(panel, original.number) && movie.ready &&
                        movie.showCount == plays && panel.ignoresMouseEvents else {
                    throw Failure(reason: "页面切换时背景曾被压住或重新加载")
                }
                samples += 1
                try await Task.sleep(nanoseconds: 3_000_000)
                if ProcessInfo.processInfo.systemUptime - start > 1 { throw Failure(reason: "宿主未确认置前") }
            } while (try? String(contentsOf: ack, encoding: .utf8)) != action || ProcessInfo.processInfo.systemUptime - start < 0.1
        }
        guard panel.level == .floating, NSWindow.windowNumber(at: NSPoint(x: panel.frame.midX, y: panel.frame.midY),
                    belowWindowWithWindowNumber: 0) == original.number else { throw Failure(reason: "主窗层级未隔离或鼠标未穿透") }
        print("PASS 六次目标主动置前无压盖或重载，采样次数", samples)
        for action in ["viewer", "second", "dialog"] {
            try command(action)
            try await expect("附属窗口不显示背景 " + action, timeout: 1) {
                !panel.isVisible && panel.ignoresMouseEvents && movie.ready && movie.paused && movie.hasPlayer
            }
            try command("close")
            try await expect("回到原主窗复用画面 " + action, timeout: 1) {
                output.observed?.number == original.number && panel.isVisible && !movie.paused && movie.showCount == plays
            }
        }
        // 焦点切到另一块真实屏幕，原屏幕上的主窗不能暂停或重新加载背景。
        if let other = NSScreen.screens.first(where: { $0 != panel.screen }) {
            let bounds = other.visibleFrame
            let focus = NSWindow(contentRect: NSRect(x: bounds.midX-210, y: bounds.midY-150, width: 420, height: 300),
                                 styleMask: .titled, backing: .buffered, defer: false)
            focus.isReleasedWhenClosed = false
            focus.title = "另一屏焦点测试"
            focus.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            try await expect("焦点移到另一块屏幕") { NSApp.isActive && focus.isKeyWindow && focus.screen != panel.screen }
            let start = movie.position
            try await Task.sleep(nanoseconds: 350_000_000)
            try await expect("副屏不失去背景，播放时间继续前进", timeout: 0.6) {
                panel.isVisible && movie.ready && !movie.paused && movie.showCount == plays &&
                    abs(movie.position - start) > 0.1 && overlayIsAbove(panel, original.number)
            }
            focus.close()
            try command("restore")
            try await expect("回到目标仍是同一播放器") { host?.isActive == true && panel.isVisible && movie.showCount == plays }
        }
        // 检验复用只在短时间内生效，长时间打开预览不会一直占用解码器。
        monitor.togglePause(row.id)
        try command("viewer")
        try await expect("持续查看文件时隐藏并释放播放器", timeout: 3.5) {
            !panel.isVisible && !movie.hasPlayer && output.observed == nil
        }
        try command("close")
        try await expect("长时间查看后回到主窗保留手动暂停") {
            panel.isVisible && movie.paused && movie.phase == .loop && output.observed?.number == original.number
        }
        monitor.togglePause(row.id)
        try await verifyExit(output, id: row.id)
        monitor.stop()
        try await EditorFlow.verify(in: folder)
    }

    /// 仅在指定 spaces 时运行。由测试者切换桌面，程序只观察自己的面板，不发送全局快捷键。
    static func verifySpaceReturn(_ output: WindowPlayback, id: UUID) async throws {
        let panel = output.panel
        let movie = output.movie
        try await expect("原桌面背景已就绪") { panel.isVisible && movie.ready && movie.position > 0.1 }
        let plays = movie.showCount
        let target = output.observed?.number
        let layer = movie.view.video
        print("请切到相邻桌面，停留几秒后切回测试窗口。")
        fflush(stdout)
        try await expect("原桌面失活", timeout: 20) { !panel.isOnActiveSpace }
        try await expect("原桌面保留画面并暂停，手动暂停开关不变", timeout: 1) {
            panel.isVisible && panel.ignoresMouseEvents && movie.ready && movie.paused && !monitor.paused(id)
        }
        let position = movie.position
        try await expect("回到原桌面", timeout: 30) { panel.isOnActiveSpace }
        guard panel.isVisible && output.observed?.number == target && movie.ready &&
                movie.view.video === layer && movie.showCount == plays else {
            throw Failure(reason: "返回时浮层曾撤下或重新加载")
        }
        try await expect("原播放器从定格位置继续播放") {
            !movie.paused && movie.showCount == plays && abs(movie.position - position) > 0.08
        }
    }

    /// 连续采样屏幕合成用的图层。开场变淡时新画面应已接入，不能先闪回空白面板。
    static func verifyFade(_ opening: AVPlayerLayer, output: WindowPlayback) async throws {
        let movie = output.movie
        let deadline = ProcessInfo.processInfo.systemUptime + 1
        var intermediate = false
        var overlap = false
        while opening.superlayer != nil && ProcessInfo.processInfo.systemUptime < deadline {
            guard output.panel.isVisible && output.panel.ignoresMouseEvents else {
                throw Failure(reason: "过渡期间浮层消失或拦截操作")
            }
            if let opacity = opening.presentation()?.opacity, opacity > 0.01 && opacity < 0.99 {
                intermediate = true
                if movie.ready && movie.phase == .loop && movie.view.video !== opening { overlap = true }
            }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        guard intermediate, overlap, opening.superlayer == nil, opening.player == nil else {
            throw Failure(reason: "未观测到开场逐渐淡出、背景接入和旧图层回收")
        }
        print("PASS 开场连续淡出，背景已接入，旧播放器已释放")
    }

    /// 用同一测试窗先遮住目标的一部分，再移至另一屏。核对真实窗口顺序和播放进度。
    static func verifyFocus(_ output: WindowPlayback, id: UUID) async throws {
        let panel = output.panel
        let movie = output.movie
        let count = movie.showCount
        guard let target = output.observed?.number, let host else { throw Failure(reason: "主窗未就绪") }
        let frame = NSRect(x: panel.frame.midX - 100, y: panel.frame.midY - 100, width: 410, height: 260)
        let focus = NSWindow(contentRect: frame, styleMask: .titled, backing: .buffered, defer: false)
        focus.isReleasedWhenClosed = false
        focus.title = "同屏遮挡测试"
        focus.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        defer { focus.close() }
        try await expect("同屏失焦后原画面静止且位于前台窗口下方", timeout: 2) {
            NSApp.isActive && focus.isKeyWindow && movie.paused && !monitor.paused(id) &&
                panel.isVisible && panel.ignoresMouseEvents && overlayIsAbove(focus, panel.windowNumber) &&
                overlayIsAbove(panel, target)
        }
        let time = movie.position
        try await Task.sleep(nanoseconds: 2_150_000_000)
        guard movie.ready, panel.isVisible, movie.showCount == count, abs(movie.position - time) < 0.04 else {
            throw Failure(reason: "同屏失焦后画面超时消失或仍在前进")
        }
        print("PASS 超过附件缓存时限仍保持同一帧")
        if let other = NSScreen.screens.first(where: { $0 != panel.screen }) {
            focus.setFrameOrigin(NSPoint(x: other.visibleFrame.midX - 205, y: other.visibleFrame.midY - 130))
            try await expect("焦点移到另一屏后原屏恢复播放，不重载") {
                NSApp.isActive && focus.screen != panel.screen && panel.isVisible && !movie.paused &&
                    movie.showCount == count && abs(movie.position - time) > 0.1
            }
            focus.setFrameOrigin(frame.origin)
            try await expect("前台窗移回同屏再次定格") { movie.paused && panel.isVisible }
        }
        let frozen = movie.position
        _ = host.activate(options: [.activateIgnoringOtherApps])
        try await expect("切回原窗延续进度且不重播") {
            host.isActive && panel.isVisible && !movie.paused && movie.showCount == count && movie.position > frozen + 0.06
        }
        monitor.togglePause(id)
        focus.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        try await expect("手动暂停后切走仍保留当前帧") { NSApp.isActive && panel.isVisible && panel.level == .normal && movie.paused }
        _ = host.activate(options: [.activateIgnoringOtherApps])
        try await expect("切回不能覆盖手动暂停") {
            host.isActive && panel.isVisible && panel.level == .floating && movie.paused && monitor.paused(id)
        }
        monitor.togglePause(id)
    }

    /// 查看器和最小化不属于同屏切窗。单独验证它们会撤层，以及仅开场时最终回到原生界面。
    static func verifyReturn(_ output: WindowPlayback, row: BindingRule) async throws {
        let panel = output.panel
        let movie = output.movie
        let plays = movie.showCount
        try command("viewer")
        try await expect("图片查看器上不保留定格") { !panel.isVisible && movie.paused }
        try command("close")
        try await expect("关闭查看器接回原画面") { panel.isVisible && !movie.paused && movie.showCount == plays }
        try command("minimize")
        try await expect("最小化立即释放播放器") { !panel.isVisible && !movie.hasPlayer }
        try command("restore")
        try await expect("还原窗口后直接恢复背景") { panel.isVisible && movie.phase == .loop && movie.ready }

        var introOnly = row
        introOnly.loop.enabled = false
        monitor.apply(Preferences(rules: [introOnly]))
        monitor.replay(row.id)
        try await expect("仅开场进入播放") { movie.phase == .intro && movie.ready && panel.isVisible }
        movie.skip()
        guard panel.isVisible && panel.ignoresMouseEvents else { throw Failure(reason: "仅开场跳过未放行") }
        try await expect("仅开场淡出后无残留", timeout: 1) {
            movie.phase == .idle && !movie.hasPlayer && !panel.isVisible
        }
        monitor.replay(row.id)
        try await expect("中断测试进入开场") { movie.phase == .intro && movie.ready }
        movie.skip()
        monitor.apply(Preferences(rules: [row]))
        try await expect("切换配置后进入循环") { panel.isVisible && movie.phase == .loop && movie.ready }
        try await Task.sleep(nanoseconds: 350_000_000)
        guard panel.isVisible && movie.ready && movie.phase == .loop else { throw Failure(reason: "过期回调关闭了新画面") }
        print("PASS 旧淡出回调不会关闭新画面")
    }

    /// 在真正播放背景时退出。宿主可取消淡出，期间不应重建播放器或丢掉穿透状态。
    static func verifyExit(_ output: WindowPlayback, id: UUID) async throws {
        let panel = output.panel
        let movie = output.movie
        try await expect("退出前主窗正在循环") {
            panel.isVisible && movie.ready && movie.phase == .loop && !movie.paused && movie.position > 0.1
        }
        let plays = movie.showCount
        try command("fade")
        try await expect("主窗淡出时背景同步变淡", timeout: 1) {
            panel.isVisible && abs(panel.alphaValue - 0.25) < 0.01 && panel.ignoresMouseEvents
        }
        try command("cancel-fade")
        try await expect("取消退出后恢复原透明度且不重载", timeout: 1) {
            panel.isVisible && panel.alphaValue == 1 && movie.showCount == plays && !movie.paused
        }
        try command("quit")
        try await expect("进程退出后撤层并清除会话") {
            host?.isTerminated == true && !panel.isVisible && panel.ignoresMouseEvents &&
                output.observed == nil && !movie.hasPlayer && !monitor.running(id)
        }
    }
}
