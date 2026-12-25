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
        let minimize = CommandLine.arguments.contains("--minimize")
        if exitOnly || spaces || minimize { row.onlyMainWindow = true }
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
        if minimize {
            // 测试程序可能先于自己的窗口完成启动。仅让本轮宿主在建窗后再确认一次主窗和焦点。
            try command("restore")
            _ = host?.activate(options: [.activateIgnoringOtherApps])
            try await expect("最小化前背景已经播放") { panel.isVisible && movie.ready && movie.position > 0.15 }
            try await verifyMinimize(output, row: row)
            try await verifyExit(output, id: row.id)
            return
        }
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
            try await verifyNeighborSpace(output)
            try await verifySettingsCover(output, row: row)
            try await verifyPicker(output)
            if NSScreen.screens.count > 1 {
                // 在另一屏复现同屏遮挡后切回，顺便确认移动主窗不重建现有背景。
                let screen = panel.screen
                let layer = movie.view.video
                try command("screen")
                try await expect("移动到另一显示器保留原背景") {
                    panel.screen != screen && panel.frame == output.observed?.frame && movie.view.video === layer
                }
            }
            try await verifyFocus(output, row: row)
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
        try await expect("持续最小化后隐藏并释放播放器") { !panel.isVisible && !movie.hasPlayer }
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

    /// 用真实选文件面板验证主窗保留背景，停留时间超过附件缓存，不能只检查关闭后的最终画面。
    static func verifyPicker(_ output: WindowPlayback) async throws {
        let panel = output.panel
        let movie = output.movie
        let layer = movie.view.video
        let plays = movie.showCount
        guard let main = output.observed else { throw Failure(reason: "选文件前主窗未就绪") }
        try command("picker")
        // 只看本轮测试宿主的普通窗口，面板编号来自窗口服务器，不依赖标题或语言。
        func picker() -> WindowInfo? {
            WindowSource.capture(overlays: [panel.windowNumber], front: main.pid)?.windows.first {
                $0.pid == main.pid && $0.number != main.number && $0.frame.width >= 300 && $0.frame.height >= 180
            }
        }
        // iCloud 侧栏初始化可能耗时几十秒。只给系统创建阶段留出余量，不放宽背景排序的验收时限。
        try await expect("系统文件面板出现", timeout: 50) { picker() != nil }
        guard let dialog = picker() else { throw Failure(reason: "选文件窗口消失") }
        // 系统将面板和主窗成组排序。检查实际显示路径和鼠标命中，不能仅用窗口编号推断遮挡。
        func clearDialog() -> Bool {
            guard let sheet = picker(), let mask = movie.view.layer?.mask as? CAShapeLayer,
                  let path = mask.path, mask.frame == movie.view.bounds else { return false }
            let center = CGPoint(x: sheet.frame.midX, y: sheet.frame.midY)
            let local = CGPoint(x: center.x - main.frame.minX, y: center.y - main.frame.minY)
            let top = CGPoint(x: main.frame.width / 2, y: main.frame.height - 10)
            return !path.contains(local) && path.contains(top) &&
                NSWindow.windowNumber(at: center, belowWindowWithWindowNumber: 0) == sheet.number
        }
        try await expect("文件面板可操作，主窗露出的部分保留背景", timeout: 0.7) {
            panel.isVisible && panel.ignoresMouseEvents && clearDialog() &&
                overlayIsAbove(panel, main.number) && output.observed?.number == main.number
        }
        let time = movie.position
        try await Task.sleep(nanoseconds: 2_200_000_000)
        guard picker()?.number == dialog.number, panel.isVisible, panel.frame == main.frame, movie.ready,
              movie.showCount == plays, movie.view.video === layer, !movie.paused, abs(movie.position - time) > 0.1,
              clearDialog(), overlayIsAbove(panel, main.number) else {
            throw Failure(reason: "选择文件期间背景被撤销、停播或盖住面板")
        }
        try command("close")
        try await expect("取消选文件后原图层继续播放") {
            picker() == nil && movie.view.layer?.mask == nil && panel.isVisible && movie.view.video === layer && movie.showCount == plays &&
                !movie.paused && panel.level == .floating && output.observed?.number == main.number
        }
    }

    /// 用右侧屏幕的原生全屏动画重现向左滑动。只操作测试窗，左侧原背景不能出现移动的黑块。
    static func verifyNeighborSpace(_ output: WindowPlayback) async throws {
        let panel = output.panel, movie = output.movie
        guard NSScreen.screensHaveSeparateSpaces,
              let left = NSScreen.screens.min(by: { $0.frame.minX < $1.frame.minX }),
              let right = NSScreen.screens.first(where: { $0.frame.minX >= left.frame.maxX }) else { return }
        if panel.screen != left {
            try command("screen")
            try await expect("测试主窗位于左屏") { panel.screen == left && panel.frame == output.observed?.frame }
        }
        let layer = movie.view.video, count = movie.showCount
        let rect = right.visibleFrame.insetBy(dx: 90, dy: 70)
        // 全屏窗从屏幕右侧进入，留在原桌面的普通窗才会随桌面向左滑动。
        let sliding = NSWindow(contentRect: rect, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        sliding.isReleasedWhenClosed = false
        sliding.title = "随右屏桌面移动的测试窗"
        sliding.makeKeyAndOrderFront(nil)
        defer { sliding.close() }
        let cover = NSWindow(contentRect: rect.insetBy(dx: 80, dy: 60), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        cover.collectionBehavior = [.fullScreenPrimary]
        cover.title = "右屏独立桌面测试"
        cover.isReleasedWhenClosed = false
        defer { cover.close() }
        cover.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        try await expect("右屏测试窗就绪，左屏背景继续播放") {
            cover.isKeyWindow && cover.screen == right && !movie.paused && movie.view.layer?.mask == nil
        }
        let original = panel.frame
        var failures = 0, shifted = 0
        for entering in [true, false] {
            cover.toggleFullScreen(nil)
            let start = ProcessInfo.processInfo.systemUptime
            repeat {
                if let desktop = WindowSource.capture(overlays: [panel.windowNumber], front: getpid()),
                   desktop.windows.contains(where: { $0.number == sliding.windowNumber && $0.frame.intersects(original) }) {
                    shifted += 1
                }
                if panel.frame != original || !panel.isVisible || movie.view.video !== layer ||
                    movie.showCount != count || movie.paused || movie.view.layer?.mask != nil { failures += 1 }
                try await Task.sleep(nanoseconds: 6_000_000)
            } while ProcessInfo.processInfo.systemUptime - start < 1.15
            guard cover.styleMask.contains(.fullScreen) == entering else { throw Failure(reason: "测试窗未完成原生桌面切换") }
        }
        print("右屏动画进入左屏坐标的采样", shifted, "左屏异常采样", failures)
        guard shifted > 0 || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { throw Failure(reason: "未采集到桌面跨屏平移动画") }
        guard failures == 0 else { throw Failure(reason: "右屏切换桌面影响了左屏背景") }
        cover.close()
        _ = host?.activate(options: [.activateIgnoringOtherApps])
        try await expect("切换相邻桌面后仍用原播放器") { host?.isActive == true && movie.showCount == count && !movie.paused }
    }

    /// 设置窗属于本管理器，可以在原背景前自然遮挡。切回之前就不能有矩形缺口，不能只测恢复耗时。
    static func verifySettingsCover(_ output: WindowPlayback, row: BindingRule) async throws {
        let panel = output.panel, movie = output.movie
        guard let host, let main = output.observed else { throw Failure(reason: "设置窗测试缺少宿主") }
        let layer = movie.view.video, plays = movie.showCount
        let frame = NSRect(x: panel.frame.midX - 160, y: panel.frame.midY - 110, width: 380, height: 240)
        let settings = StudioWindow(contentRect: frame, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        settings.title = "管理器遮挡测试"
        settings.isReleasedWhenClosed = false
        defer { settings.close() }
        for round in 1...4 {
            settings.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            try await expect("设置窗在前，背景仍是完整的一帧", timeout: 1.5) {
                settings.isKeyWindow && movie.paused && overlayIsAbove(settings, panel.windowNumber) &&
                    overlayIsAbove(panel, main.number) && movie.view.layer?.mask == nil
            }
            // 重启管理器时没有历史主窗编号。使用同一份系统列表模拟初次定位，必须在切回之前识别主窗。
            if round == 1 {
                guard let desktop = WindowSource.capture(overlays: [panel.windowNumber], front: getpid()),
                      let cold = WindowSource.front(in: desktop, pid: main.pid, rule: row, pinned: nil),
                      cold.window.number == main.number, cold.frozen, cold.exclusions.isEmpty else {
                    throw Failure(reason: "启动时设置窗挡住主窗，背景要等第一次点击才出现")
                }
                print("PASS 首次定位时设置窗下的主窗也能保留完整定格")
            }
            try await Task.sleep(nanoseconds: 250_000_000)
            if round.isMultiple(of: 2) {
                // 从应用原路径打开已经运行的测试程序，覆盖系统重开和单纯激活两条路径。
                let url = folder.appendingPathComponent("WindowSample.app")
                Task { @MainActor in
                    _ = try await NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
                }
            } else { _ = host.activate(options: [.activateIgnoringOtherApps]) }
            let start = ProcessInfo.processInfo.systemUptime
            repeat {
                guard panel.isVisible, movie.showCount == plays, movie.view.video === layer,
                      movie.view.layer?.mask == nil, movie.view.layer?.presentation()?.mask == nil,
                      overlayIsAbove(panel, main.number) else { throw Failure(reason: "切回时出现设置窗大小的裁剪或整层闪断") }
                try await Task.sleep(nanoseconds: 2_000_000)
                if ProcessInfo.processInfo.systemUptime - start > 1.5 { throw Failure(reason: "切回后设置窗未让出前台") }
            } while !host.isActive || movie.paused || settings.level != .normal ||
                    !overlayIsAbove(panel, main.number) || overlayIsAbove(settings, main.number) ||
                    ProcessInfo.processInfo.systemUptime - start < 0.22
            print("PASS 第", round, "轮设置窗退回普通层，背景全程没有矩形缺口")
        }
    }

    /// 用同一测试窗先遮住目标的一部分，再移至另一屏。核对真实窗口顺序和播放进度。
    static func verifyFocus(_ output: WindowPlayback, row: BindingRule) async throws {
        let id = row.id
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
        // 前台窗盖住的区域必须完全透明，露在外面的背景依旧可见。整个过程不允许主窗压住背景。
        func respectsCover() -> Bool {
            guard let mask = movie.view.layer?.mask as? CAShapeLayer, let path = mask.path else { return false }
            let middle = CGPoint(x: focus.frame.midX - panel.frame.minX, y: focus.frame.midY - panel.frame.minY)
            return panel.level == .floating && panel.ignoresMouseEvents && overlayIsAbove(panel, target) &&
                !path.contains(middle) && path.contains(CGPoint(x: 40, y: 40))
        }
        try await expect("同屏失焦保留原层级，只裁去前台窗遮挡的部分", timeout: 2) {
            NSApp.isActive && focus.isKeyWindow && movie.paused && !monitor.paused(id) &&
                panel.isVisible && respectsCover()
        }
        let time = movie.position
        try await Task.sleep(nanoseconds: 2_150_000_000)
        guard movie.ready, panel.isVisible, movie.showCount == count, abs(movie.position - time) < 0.04 else {
            throw Failure(reason: "同屏失焦后画面超时消失或仍在前进")
        }
        print("PASS 超过附件缓存时限仍保持同一帧")
        // 激活通知和窗口置前不是原子操作。将真实遮挡列表与先到的焦点通知组合，不能让背景短暂撤下。
        guard let original = output.observed,
              let pending = WindowSource.capture(overlays: [panel.windowNumber], front: original.pid),
              let retained = WindowSource.front(in: pending, pid: original.pid, rule: row, pinned: target,
                                                overlay: panel.windowNumber, previous: original),
              retained.window.number == target, retained.frozen else {
            throw Failure(reason: "切回时激活先于窗口置前，原背景被撤下或盖到前台")
        }
        print("PASS 激活先到时原背景仍在遮挡窗下")
        if let other = NSScreen.screens.first(where: { $0 != panel.screen }) {
            focus.setFrameOrigin(NSPoint(x: other.visibleFrame.midX - 205, y: other.visibleFrame.midY - 130))
            try await expect("焦点移到另一屏后原屏恢复播放，不重载") {
                NSApp.isActive && focus.screen != panel.screen && panel.isVisible && !movie.paused &&
                    movie.showCount == count && abs(movie.position - time) > 0.1
            }
            focus.setFrameOrigin(frame.origin)
            try await expect("前台窗移回同屏再次定格") { movie.paused && panel.isVisible && respectsCover() }
        }
        let layer = movie.view.video
        // 连续模拟被其他普通窗口盖住后再次激活。每轮先等短时刷新结束，再采样整段置前过程。
        for round in 1...5 {
            if round > 1 {
                focus.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
                try await expect("再次遮住原主窗") {
                    NSApp.isActive && movie.paused && respectsCover()
                }
            }
            try await Task.sleep(nanoseconds: 400_000_000)
            let frozen = movie.position
            _ = host.activate(options: [.activateIgnoringOtherApps])
            let deadline = ProcessInfo.processInfo.systemUptime + 2
            var coveredAt: TimeInterval?
            var gap: TimeInterval = 0
            while ProcessInfo.processInfo.systemUptime < deadline {
                guard panel.isVisible, panel.level == .floating, movie.view.video === layer, movie.showCount == count else {
                    throw Failure(reason: "切回过程中背景撤下或重载")
                }
                guard overlayIsAbove(panel, target) else { throw Failure(reason: "切回时主窗压住整层背景") }
                if !overlayIsAbove(focus, target) && movie.view.layer?.mask != nil {
                    if coveredAt == nil { coveredAt = ProcessInfo.processInfo.systemUptime }
                } else {
                    if let start = coveredAt {
                        gap = max(gap, ProcessInfo.processInfo.systemUptime - start)
                        coveredAt = nil
                    }
                    if host.isActive && !movie.paused && panel.level == .floating { break }
                }
                try await Task.sleep(nanoseconds: 2_000_000)
            }
            print("第", round, "轮切回时局部遮挡解除毫秒", Int(gap * 1000))
            guard coveredAt == nil, gap < 1.0 / 30 else { throw Failure(reason: "切回时局部遮挡保留超过 33 毫秒") }
            try await expect("切回原窗延续进度且不重播") {
                host.isActive && panel.isVisible && !movie.paused && movie.showCount == count && abs(movie.position - frozen) > 0.06
            }
        }
        monitor.togglePause(id)
        focus.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        try await expect("手动暂停后切走仍保留当前帧") { NSApp.isActive && panel.isVisible && respectsCover() && movie.paused }
        _ = host.activate(options: [.activateIgnoringOtherApps])
        try await expect("切回不能覆盖手动暂停") {
            host.isActive && panel.isVisible && movie.view.layer?.mask == nil && movie.paused && monitor.paused(id)
        }
        monitor.togglePause(id)
    }

    /// 实测系统程序坞的收起和还原。既检查动画中途的可见图层，也检查最终进度，避免只测终态漏过拖影。
    static func verifyMinimize(_ output: WindowPlayback, row: BindingRule) async throws {
        let panel = output.panel, movie = output.movie
        guard let main = output.observed, let layer = movie.view.video else { throw Failure(reason: "缺少最小化测试主窗") }
        let plays = movie.showCount
        let clock = ProcessInfo.processInfo
        // 仅查询本轮宿主的窗口元数据。最小化完成时列表仍可能保留原始尺寸，必须同时检查可见标记。
        func onScreen() -> CGRect? {
            let rows = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(main.number)) as? [[String: Any]]
            guard let info = rows?.first, info[kCGWindowIsOnscreen as String] as? Bool == true,
                  let rect = info[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = rect["X"], let y = rect["Y"], let w = rect["Width"], let h = rect["Height"] else { return nil }
            return WindowPolicy.cocoa(CGRect(x: x, y: y, width: w, height: h), primaryHeight: NSScreen.screens[0].frame.height)
        }
        try command("minimize")
        let start = clock.systemUptime
        var moving: Double?, gone: Double?
        var trails = 0, samples = 0
        while let actual = onScreen() {
            if actual != main.frame {
                if moving == nil { moving = clock.systemUptime }
                if gone == nil && !panel.isVisible { gone = clock.systemUptime }
                if panel.isVisible && (actual.width < main.frame.width * 0.6 || panel.frame.width < main.frame.width * 0.85) {
                    trails += 1
                }
                samples += 1
            }
            guard clock.systemUptime - start < 2 else { throw Failure(reason: "系统未收起测试窗") }
            try await Task.sleep(nanoseconds: 4_000_000)
        }
        print("收起采样", samples, "拖影采样", trails, "开始变化至撤层毫秒", Int(((gone ?? clock.systemUptime) - (moving ?? start)) * 1000))
        guard trails == 0 else { throw Failure(reason: "背景矩形跟着程序坞动画一起收缩") }
        try await expect("短时最小化暂停并保留画面", timeout: 0.4) {
            !panel.isVisible && panel.ignoresMouseEvents && movie.ready && movie.paused && movie.view.video === layer
        }
        let frozen = movie.position
        try await Task.sleep(nanoseconds: 260_000_000)
        guard abs(movie.position - frozen) < 0.04 && !monitor.paused(row.id) else { throw Failure(reason: "缓存期间仍在播放或改写了手动暂停") }
        try command("restore")
        let returning = clock.systemUptime
        var stable: Double?, shown: Double?, faded = false
        let opacity = Float(row.loop.opacity / 100)
        while clock.systemUptime - returning < 1.5 {
            let actual = onScreen()
            if actual == main.frame && stable == nil { stable = clock.systemUptime }
            if panel.isVisible {
                guard panel.frame == main.frame, actual == main.frame, movie.view.video === layer, movie.showCount == plays else {
                    throw Failure(reason: "还原中途显示了变形背景或重建了原播放器")
                }
                if shown == nil { shown = clock.systemUptime }
                if let alpha = layer.presentation()?.opacity {
                    if alpha > 0.001 && alpha < opacity - 0.001 { faded = true }
                    if faded && abs(alpha - opacity) < 0.001 && !movie.paused { break }
                }
            }
            try await Task.sleep(nanoseconds: 4_000_000)
        }
        guard let stable, let shown, shown - stable < 0.1, faded, !movie.paused,
              abs(layer.opacity - opacity) < 0.001 else { throw Failure(reason: "未及时淡入至原透明度") }
        print("PASS 还原复用同一播放器并淡入，窗口稳定至挂载毫秒", Int((shown - stable) * 1000))
        // 长时间收起后必须释放解码器。手动暂停保留到再次显示，用户选择继续后才播放。
        monitor.togglePause(row.id)
        try command("minimize")
        try await expect("持续最小化释放播放器", timeout: 3.6) { !panel.isVisible && !movie.hasPlayer && !movie.ready }
        try command("restore")
        try await expect("长时间最小化后恢复仍保持手动暂停") {
            panel.isVisible && panel.frame == main.frame && movie.ready && movie.paused && monitor.paused(row.id) && movie.showCount == plays + 1
        }
        monitor.togglePause(row.id)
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
        try await expect("持续最小化后释放播放器") { !panel.isVisible && !movie.hasPlayer }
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
