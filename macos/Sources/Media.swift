import AppKit
import AVFoundation
import SwiftUI

/// 限制文件选择与后续重开范围，避免远程挂载、流媒体或路径被替换后越界加载。
enum LocalFile {
    static func resolve(_ url: URL) -> URL? {
        guard url.isFileURL else { return nil }
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
        guard let info = try? resolved.resourceValues(forKeys: [.volumeIsLocalKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]),
              info.volumeIsLocal == true,
              info.ubiquitousItemDownloadingStatus != .notDownloaded else { return nil }
        return resolved
    }

    /// 从实际视频轨道读取画面尺寸、时长并试解一帧，拒绝没有画面的容器。
    static func inspect(_ url: URL) async throws -> ClipFile {
        guard let url = resolve(url), url.pathExtension.lowercased() == "mp4" else { throw CocoaError(.fileReadUnsupportedScheme) }
        let asset = AVURLAsset(url: url)
        let (duration, playable, protected) = try await asset.load(.duration, .isPlayable, .hasProtectedContent)
        guard duration.seconds > 0, duration.seconds.isFinite, playable, !protected,
              let track = try await asset.loadTracks(withMediaType: .video).first else { throw CocoaError(.fileReadCorruptFile) }
        let (size, transform) = try await track.load(.naturalSize, .preferredTransform)
        let bounds = size.applying(transform)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.maximumSize = CGSize(width: 120, height: 120)
        _ = try await generator.image(at: .zero)
        return ClipFile(path: url.path, duration: duration.seconds, width: Int(abs(bounds.width)), height: Int(abs(bounds.height)))
    }
}

/// 视频画布只接收开场的完整点击。循环由所属面板整体穿透。
final class VideoSurface: NSView {
    var onSkip: (() -> Void)?
    private(set) var pressed = false
    var video: AVPlayerLayer?
    /// 交接时保留仍在播放的开场图层，背景在它下方解码，二者共用当前窗口。
    private var outgoing: AVPlayerLayer?
    var fadingIntro: Bool { outgoing != nil }
    private(set) var still: CALayer?
    /// 仅真实窗口使用，记录相对主窗的遮挡区域，避免窗口不动时反复创建蒙版。
    private var exclusions: [CGRect] = []
    private let tip = NSTextField(labelWithString: "  点击跳过  ›  ")

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.cornerRadius = 12
        layer?.cornerCurve = .continuous
        tip.textColor = .white
        tip.font = .systemFont(ofSize: 13, weight: .medium)
        tip.wantsLayer = true
        tip.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.6).cgColor
        tip.layer?.cornerRadius = 12
        tip.layer?.masksToBounds = true
        tip.isHidden = true
        addSubview(tip)
    }

    required init?(coder: NSCoder) { nil }

    /// 只动画图层透明度。由系统逐帧合成，避免用播放器的检查频率驱动画面。
    private func fade(_ layer: CALayer, from: Float, to: Float, seconds: Double) {
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = from
        animation.toValue = to
        animation.duration = seconds
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.opacity = to
        layer.add(animation, forKey: "handoff")
    }

    /// 开场继续播放到淡出结束。用户中途重播或退出时，旧动画的完成回调不能移除新画面。
    func fadeIntro(seconds: Double, completion: @escaping @MainActor () -> Void) {
        guard let opening = video else { return }
        outgoing = opening
        video = nil
        tip.isHidden = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self, weak opening] in
            Task { @MainActor in
                guard let self, let opening, self.outgoing === opening else { return }
                self.clearIntro()
                completion()
            }
        }
        fade(opening, from: opening.opacity, to: 0, seconds: seconds)
        CATransaction.commit()
    }

    /// 销毁或定格时立即收回过渡期间临时持有的播放器。
    func clearIntro() {
        guard let old = outgoing else { return }
        outgoing = nil
        old.removeAnimation(forKey: "handoff")
        old.player?.pause()
        old.player = nil
        old.removeFromSuperlayer()
    }

    /// 每段使用新图层，上一段的首帧就绪标记不能触发下一段显示。
    func install(_ next: AVPlayerLayer?) {
        pressed = false
        still?.removeFromSuperlayer()
        still = nil
        video?.player = nil
        video?.removeFromSuperlayer()
        video = next
        tip.isHidden = true
        if let next {
            next.frame = bounds
            layer?.insertSublayer(next, at: 0)
        }
    }

    /// 静态背景只持有一帧图像，不保留视频播放器或解码计时器。
    func installStill(_ image: CGImage) {
        install(nil)
        let imageLayer = CALayer()
        imageLayer.frame = bounds
        imageLayer.contents = image
        imageLayer.opacity = 0
        still = imageLayer
        layer?.insertSublayer(imageLayer, at: 0)
    }

    /// 视频和定格复用同一几何策略，随窗口大小变化立即刷新而不做隐式动画。
    func fit(_ framing: Framing) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        switch framing {
        case .cover:
            video?.videoGravity = .resizeAspectFill
            still?.contentsGravity = .resizeAspectFill
        case .fit:
            video?.videoGravity = .resizeAspect
            still?.contentsGravity = .resizeAspect
        case .stretch:
            video?.videoGravity = .resize
            still?.contentsGravity = .resize
        }
        CATransaction.commit()
    }

    /// 透明度仅作用于画面，低透明度开场仍保留清晰的跳过提示。
    func reveal(intro: Bool, opacity: Double, blend: Bool = false) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let content = (video as CALayer?) ?? still {
            let value = Float(opacity / 100)
            if blend {
                // 即使背景首帧较慢，也从透明平滑进入用户设定的不透明度。
                fade(content, from: 0, to: value, seconds: PlaybackPolicy.shared.backgroundFade)
            } else {
                content.removeAnimation(forKey: "handoff")
                content.opacity = value
            }
        }
        CATransaction.commit()
        tip.isHidden = !intro
    }

    /// 程序坞动画不能用矩形浮层复刻。仅淡出当前视频或定格帧，不改用户设置或播放器进度。
    func fadeForDock() {
        clearIntro()
        guard let content = (video as CALayer?) ?? still else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade(content, from: content.presentation()?.opacity ?? content.opacity, to: 0, seconds: DockMotion.fadeSeconds)
        CATransaction.commit()
        CATransaction.flush()
    }

    /// 只裁掉前窗覆盖的部分。逐个相减可处理相交的弹窗，重叠处也不会漏出背景。
    func excludePanels(_ frames: [CGRect]) {
        guard let layer, frames != exclusions || (!frames.isEmpty && layer.mask?.frame != bounds) else { return }
        let revealing = frames.isEmpty && !exclusions.isEmpty
        exclusions = frames
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer {
            CATransaction.commit()
            // 切回时立即提交解除裁剪，避免等待下一轮视频刷新。连续拖动不强制刷新合成。
            if revealing { CATransaction.flush() }
        }
        guard !frames.isEmpty else { layer.mask = nil; return }
        let mask = CAShapeLayer()
        mask.frame = bounds
        var visible = CGPath(rect: bounds, transform: nil)
        for frame in frames {
            visible = visible.subtracting(CGPath(rect: frame, transform: nil))
        }
        mask.path = visible
        layer.mask = mask
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        video?.frame = bounds
        outgoing?.frame = bounds
        still?.frame = bounds
        if !exclusions.isEmpty { excludePanels(exclusions) }
        tip.frame = NSRect(x: max(8, bounds.width - 114), y: max(4, bounds.height - 45), width: 96, height: 24)
        CATransaction.commit()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func mouseDown(with event: NSEvent) { pressed = true }
    override func mouseUp(with event: NSEvent) {
        guard pressed else { return }
        pressed = false
        onSkip?()
    }
}

/// 预览与实际浮层各用一套独立播放器，共用静音、超时、跳过和资源释放逻辑。
@MainActor
final class Movie: ObservableObject {
    /// 仅开场模式在淡出时进入 outro，鼠标已放行，完成后才回到空闲。
    enum Phase { case idle, intro, outro, loop }
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var ready = false
    @Published private(set) var paused = false
    @Published private(set) var error: String?
    let view = VideoSurface(frame: .zero)
    /// 仅在有效首帧、切段和撤层时通知宿主，预览不注册真实窗口回调。
    var changed: (() -> Void)?
    private var player: AVQueuePlayer?
    private var looper: AVPlayerLooper?
    private var preparation: Task<Void, Never>?
    private var playbackRange = CMTimeRange.invalid
    private(set) var stillSeconds: Double?
    private var clock: Timer?
    private var rule: BindingRule?
    private var generation = 0
    private var started: TimeInterval = 0
    private var lastFrameTime: TimeInterval = 0
    private var lastPosition: Double = -1
    private var loopOffset: Double = 0
    private var introDuration: Double = 0
    /// 从开场切到背景时才淡入首帧，普通切窗恢复不重复过渡。
    private var blendBackground = false
    private var previewSource: BindingRule?
    private(set) var loopFailed = false
    /// 仅保留当前进程的汇总数字，不记录媒体名、位置或用户信息。
    private(set) var showCount = 0
    private(set) var failureCount = 0
    private(set) var lastReadyMS: Int?
    var position: Double {
        let time = player?.currentTime().seconds ?? 0
        return time.isFinite ? time : 0
    }
    var hasPlayer: Bool { player != nil || view.fadingIntro }
    /// 开场退场过程中，即使背景还在准备，也不能把整个浮层移出屏幕。
    var presenting: Bool { ready || view.fadingIntro }

    /// 从头预览，或从上一轮隐藏时保存的秒数恢复循环。预览可临时禁用其中一段。
    func begin(_ rule: BindingRule, intro: Bool, offset: Double = 0, paused: Bool = false) {
        if player != nil || phase != .idle { stop() }
        loopFailed = false
        self.rule = rule
        self.paused = paused
        error = nil
        loopOffset = offset
        view.onSkip = { [weak self] in self?.skip() }
        start(intro && rule.intro.playable ? .intro : .loop)
    }

    /// 开场期间只改背景开关时，交接到最新设置即可。关闭正在播放的开场则立即放行鼠标。
    func updateIntroEffects(_ updated: BindingRule) {
        guard phase == .intro, rule?.id == updated.id else { return }
        rule = updated
        if !updated.intro.playable { skip() }
    }

    /// 预览只播放选中的片段，记录原始开关，避免调节透明度时意外切回两段播放。
    func preview(_ source: BindingRule, only: Phase?) {
        var selection = source
        if only == .intro { selection.loop.enabled = false }
        if only == .loop { selection.intro.enabled = false }
        begin(selection, intro: selection.intro.playable)
        previewSource = source
    }

    /// 参数变化实时应用于当前图层。视频、选段或有效性改变时终止旧预览。
    func adjustPreview(_ updated: BindingRule) {
        guard let prior = previewSource, var current = rule else { return }
        guard prior.id == updated.id, prior.intro.file == updated.intro.file, prior.loop.file == updated.loop.file,
              prior.intro.playable == updated.intro.playable, prior.background.playable == updated.background.playable,
              prior.mode == updated.mode, prior.tailSeconds == updated.tailSeconds else {
            stop()
            return
        }
        current.intro.opacity = updated.intro.opacity
        current.loop.opacity = updated.loop.opacity
        current.limit = updated.limit
        current.framing = updated.framing
        rule = current
        previewSource = updated
        if phase == .intro { introDuration = min(Double(updated.limit), updated.intro.file?.duration ?? 0) }
        view.fit(updated.framing)
        if ready { view.reveal(intro: phase == .intro, opacity: phase == .intro ? updated.intro.opacity : updated.loop.opacity) }
    }

    /// 先准备画面，没有可用视频时始终保持隐藏。
    private func start(_ next: Phase) {
        blendBackground = next == .loop && view.fadingIntro
        releasePlayer()
        guard let rule else { return }
        let segment = next == .intro ? rule.intro : rule.background
        guard segment.playable, let file = segment.file else { stop(); return }
        phase = next
        changed?()
        let url = URL(fileURLWithPath: file.path)
        guard let local = LocalFile.resolve(url), local.path == file.path,
              local.pathExtension.lowercased() == "mp4", FileManager.default.isReadableFile(atPath: local.path),
              file.duration.isFinite, file.duration > 0 else { fail(); return }
        started = ProcessInfo.processInfo.systemUptime
        lastPosition = -1
        let token = generation
        // 首帧准备期间也受超时约束，切换绑定、快速停止或换窗后忽略过期结果。
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, self.generation == token else { timer.invalidate(); return }
                self.poll()
            }
        }
        clock = timer
        RunLoop.main.add(timer, forMode: .common)
        preparation = Task { [weak self] in
            do {
                let asset = AVURLAsset(url: local)
                let duration = try await asset.load(.duration)
                guard duration.isNumeric, duration.seconds > 0,
                      let track = try await asset.loadTracks(withMediaType: .video).first else { throw CocoaError(.fileReadCorruptFile) }
                let source = try await track.load(.timeRange)
                // 只计入可见视频，不把末尾多出的音轨算成画面。以实际文件为准，避免引用过期时长。
                let start = CMTimeMaximum(.zero, source.start)
                let end = CMTimeMinimum(duration, source.end)
                guard end.isNumeric, end > start, !Task.isCancelled else { throw CocoaError(.fileReadCorruptFile) }
                if next == .loop && rule.mode == .still {
                    let generator = AVAssetImageGenerator(asset: asset)
                    generator.appliesPreferredTrackTransform = true
                    generator.requestedTimeToleranceBefore = .zero
                    generator.requestedTimeToleranceAfter = .zero
                    // 片尾时间点本身位于轨道外，往前取一个视频时间刻度，命中最后一帧。
                    let tick = CMTime(value: 1, timescale: max(600, end.timescale))
                    let (image, time) = try await generator.image(at: CMTimeMaximum(start, end - tick))
                    guard let self, self.generation == token, !Task.isCancelled else { return }
                    self.showStill(image, time: time)
                    return
                }
                guard let self, self.generation == token, !Task.isCancelled else { return }
                self.play(asset, videoStart: start, videoEnd: end)
            } catch {
                guard let self, self.generation == token, !Task.isCancelled else { return }
                self.fail()
            }
        }
    }

    /// 定格解码完只更新一次图层，取消轮询，保留鼠标穿透。
    private func showStill(_ image: CGImage, time: CMTime) {
        guard let rule else { return }
        clock?.invalidate()
        clock = nil
        preparation = nil
        stillSeconds = time.seconds
        view.installStill(image)
        view.fit(rule.framing)
        view.reveal(intro: false, opacity: rule.loop.opacity, blend: blendBackground)
        showCount += 1
        lastReadyMS = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
        ready = true
        changed?()
    }

    /// 末段模式把时间范围交给系统循环器，每轮只播放选中的尾部，不重新放开场。
    private func play(_ asset: AVAsset, videoStart: CMTime, videoEnd: CMTime) {
        guard let rule else { return }
        preparation = nil
        let queue = AVQueuePlayer()
        queue.isMuted = true
        queue.volume = 0
        queue.preventsDisplaySleepDuringVideoPlayback = false
        player = queue
        let item = AVPlayerItem(asset: asset)
        if phase == .loop {
            let seconds = rule.mode == .tail ? rule.tailStart(duration: (videoEnd - videoStart).seconds) : 0
            let start = videoStart + CMTime(seconds: seconds, preferredTimescale: 60_000)
            playbackRange = CMTimeRange(start: start, end: videoEnd)
            looper = AVPlayerLooper(player: queue, templateItem: item, timeRange: playbackRange)
        } else {
            introDuration = min(Double(rule.limit), videoEnd.seconds)
            queue.actionAtItemEnd = .pause
            queue.insert(item, after: nil)
        }
        let surface = AVPlayerLayer(player: queue)
        surface.opacity = 0
        view.install(surface)
        view.fit(rule.framing)
        queue.play()
    }

    /// 仅当前代播放器能揭幕。没有首帧、播放停滞或解码出错时及时放行。
    private func poll() {
        let now = ProcessInfo.processInfo.systemUptime
        guard let player, let rule else {
            if now - started >= PlaybackPolicy.shared.firstFrameSeconds { fail() }
            return
        }
        if player.status == .failed || player.currentItem?.status == .failed || looper?.status == .failed {
            fail()
            return
        }
        if !ready {
            guard view.video?.isReadyForDisplay == true else {
                if now - started >= PlaybackPolicy.shared.firstFrameSeconds { fail() }
                return
            }
            if phase == .loop, loopOffset > 0, loopOffset >= playbackRange.start.seconds, loopOffset < playbackRange.end.seconds {
                player.currentItem?.seek(to: CMTime(seconds: loopOffset, preferredTimescale: 600), completionHandler: nil)
                loopOffset = 0
            }
            if paused {
                // 静止时不再轮询播放器，首帧准备期间仍保留原有超时保护。
                player.pause()
                clock?.fireDate = .distantFuture
            }
            view.reveal(intro: phase == .intro, opacity: phase == .intro ? rule.intro.opacity : rule.loop.opacity,
                        blend: blendBackground)
            showCount += 1
            lastReadyMS = Int((now - started) * 1000)
            ready = true
            lastFrameTime = now
            changed?()
        }
        guard !paused else { return }
        let t = position
        // 在原定结束时间内完成淡出，短片最多用末尾四分之一，避免开场一出现就消失。
        let fade = min(PlaybackPolicy.shared.autoFade, introDuration / 4)
        if phase == .intro && t >= introDuration - fade && !view.pressed {
            endIntro(seconds: fade)
            return
        }
        if abs(lastPosition - t) > 0.001 { lastFrameTime = now; lastPosition = t }
        if now - lastFrameTime > 2 { fail() }
    }

    /// 用户可暂停预览或真实循环；恢复时重新计算卡顿期限。
    func setPaused(_ value: Bool) {
        guard view.still == nil else { return }
        paused = value
        lastFrameTime = ProcessInfo.processInfo.systemUptime
        if ready {
            value ? player?.pause() : player?.play()
            clock?.fireDate = value ? .distantFuture : Date()
        }
    }

    /// 用户主动跳过时用更短的淡出。切到其他应用时直接放行，不在后台延续开场。
    func skip(animated: Bool = true) {
        guard phase == .intro else { return }
        if animated { endIntro(seconds: PlaybackPolicy.shared.skipFade) }
        else { start(.loop) }
    }

    /// 把旧队列交给淡出图层后立即准备背景。没有背景的绑定只需要平滑露出原应用。
    private func endIntro(seconds: Double) {
        guard ready, view.video != nil, let rule else { start(.loop); return }
        view.fadeIntro(seconds: seconds) { [weak self] in
            guard let self else { return }
            if self.phase == .outro { self.stop() }
            else if !self.ready { self.changed?() }
        }
        player = nil
        if rule.background.playable {
            start(.loop)
        } else {
            releasePlayer()
            phase = .outro
            changed?()
        }
    }

    /// 开场坏了仍可播放独立循环。错误不包含文件路径。
    private func fail() {
        failureCount += 1
        if phase == .intro {
            error = "开场不可用，请重新选择视频"
            start(.loop)
        } else {
            loopFailed = true
            error = "循环不可用，请重新选择视频"
            stop()
        }
    }

    /// 先作废定时回调再断开图层和队列，隐藏时也立即停止解码。
    private func releasePlayer() {
        generation += 1
        preparation?.cancel()
        preparation = nil
        stillSeconds = nil
        playbackRange = .invalid
        clock?.invalidate()
        clock = nil
        player?.pause()
        looper?.disableLooping()
        looper = nil
        player?.removeAllItems()
        player = nil
        view.install(nil)
        ready = false
    }

    /// 即便退出发生在首帧加载期间，也会撤销宿主的可见状态。
    func stop() {
        view.clearIntro()
        releasePlayer()
        phase = .idle
        paused = false
        rule = nil
        previewSource = nil
        changed?()
    }
}
