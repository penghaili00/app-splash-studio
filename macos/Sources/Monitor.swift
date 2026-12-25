import AppKit

/// 单个应用的运行期状态，保留已验证进程，避免每次拖动都读取签名。
private struct Runtime {
    var since = Date()
    var processes: Set<ProcessKey> = []
    var session = Session()
    /// 只存在内存中，按进程和启动时间隔离，应用退出即失效。
    var mainWindows: [ProcessKey: Int] = [:]
}

/// 一个应用拥有一套独立画布。只在首次需要展示时分配，不播放时释放解码器。
@MainActor
final class WindowPlayback {
    let movie = Movie()
    lazy var panel = FloatingPanel(surface: movie.view)
    var observed: WindowInfo?
    var previous: WindowInfo?
    /// 短暂查看附件时立即隐藏，但暂时保留原来的帧和进度。
    var parkedAt: Double?
    /// 主窗已在当前桌面而背景没有出现在窗口列表时，记录首次缺席的时间，过滤短暂的桌面切换动画。
    private var missingSince: TimeInterval?
    /// 每个绑定独立识别程序坞动画。撤窗只由当前轮询执行，快速反向还原时没有延迟回调会误关新画面。
    private(set) var dock = DockMotion()
    private var fadeUntil: TimeInterval = 0
    private var revealAfterDock = false

    var playbackStatus: String {
        if movie.phase == .outro { return "开场淡出中" }
        return movie.view.still != nil ? "尾帧定格" : movie.paused ? "手动暂停" : movie.phase == .intro ? "开场播放中" : "循环播放中"
    }

    /// 自动定格只改变播放状态，不写入用户的手动暂停开关。恢复时在原画面上接着播放。
    func display(_ snapshot: WindowSource.Snapshot, rule: BindingRule, manualPause: Bool, lift: Bool) -> String {
        let passThrough = movie.phase != .intro
        if panel.ignoresMouseEvents != passThrough { panel.ignoresMouseEvents = passThrough }
        // 同屏定格不再把背景降到普通层。窗口激活时系统会重新排列普通层，导致整幅背景短暂闪黑。
        let level: NSWindow.Level = rule.onlyMainWindow && movie.phase == .loop ? .floating : .normal
        let reorder = panel.level != level
        if reorder { panel.level = level }
        // AppKit 的 isVisible 只表示已排序。副屏切换空间后，已排序的面板仍可能留在错误的桌面。
        // 只有在当前快照确认主窗可见而面板连续缺席时重新挂载，复用同一播放器与当前帧。
        if panel.isVisible && snapshot.overlayFrame == nil && movie.phase == .loop {
            let now = ProcessInfo.processInfo.systemUptime
            if let missingSince, now - missingSince >= 0.18 {
                panel.orderOut(nil)
                panel.collectionBehavior.insert(.moveToActiveSpace)
                self.missingSince = nil
            } else if missingSince == nil { missingSince = now }
        } else { missingSince = nil }
        movie.view.excludePanels(snapshot.exclusions)
        if revealAfterDock && movie.phase == .loop && movie.ready {
            revealAfterDock = false
            movie.view.reveal(intro: false, opacity: rule.background.opacity, blend: true)
        }
        panel.align(to: snapshot.window, lift: lift || reorder || !panel.isVisible || snapshot.needsLift,
                    displayedFrame: snapshot.overlayFrame)
        // 离开桌面时仍应原地定格，不能一直跟随鼠标切换到别的桌面。
        if panel.collectionBehavior.contains(.moveToActiveSpace) { panel.collectionBehavior.remove(.moveToActiveSpace) }
        if movie.phase == .loop {
            let pause = manualPause || snapshot.frozen
            if movie.paused != pause { movie.setPaused(pause) }
            if snapshot.frozen && !manualPause && movie.view.still == nil { return "切走定格" }
        }
        return missingSince == nil ? playbackStatus : "正在恢复背景"
    }

    /// 隐藏桌面图标时再用主窗和背景的共同位移辨认手势。真实拖动只会先改变目标窗的位置。
    func sliding(in desktop: WindowSource.Desktop) -> Bool {
        guard let window = observed, panel.isVisible,
              let displayed = desktop.overlays[panel.windowNumber]?.frame,
              displayed.size == panel.frame.size, displayed.minY == panel.frame.minY,
              abs(displayed.minX - panel.frame.minX) > 1 else { return false }
        return desktop.windows.contains {
            $0.pid == window.pid && $0.number == window.number && $0.frame == displayed
        }
    }

    /// 让系统把已显示的背景留在原桌面。不能在这里撤窗或重新排序，否则滑回时要等桌面切换完成才看得到背景。
    func stayOnSpace(_ row: BindingRule, pid: pid_t, desktop: WindowSource.Desktop) -> Bool {
        guard let window = observed, window.pid == pid, parkedAt == nil,
              movie.phase == .loop, movie.ready, panel.isVisible else { return false }
        guard !panel.isOnActiveSpace else { return false }
        // 目标若已单独移到当前桌面，交回常规跟随。不限主窗时也允许前台应用切换到另一扇窗口。
        if desktop.overlays[panel.windowNumber] == nil && desktop.windows.contains(where: {
            $0.pid == pid && ($0.number == window.number || (!row.onlyMainWindow && desktop.activePID == pid))
        }) { return false }
        guard WindowSource.presence(of: window) != .missing else { return false }
        if !movie.paused && movie.view.still == nil { movie.setPaused(true) }
        return true
    }

    /// 在选窗的最小尺寸过滤之前识别收起和还原，始终检查原进程与原窗口，不能跟随应用的其他弹窗。
    func dockStep(in desktop: WindowSource.Desktop, pid: pid_t, now: TimeInterval) -> DockMotion.Step {
        guard let window = observed, window.pid == pid, parkedAt == nil,
              dock.active || (movie.phase == .loop && movie.ready && panel.isVisible && panel.isOnActiveSpace) else { return .follow }
        let frame = desktop.windows.first { $0.pid == pid && $0.number == window.number }?.frame
        if frame == nil && !dock.active {
            // 没有动画时只为确认已收起的窗口缓存。已观察到收缩后，系统可能暂时查不到原窗口编号，
            // 此时继续按收起计时，不能把它误判为关闭。进程退出、隐藏和换绑仍由外层立即清理。
            guard WindowSource.presence(of: window) == .offScreen else { return .follow }
        }
        let step = dock.sample(from: window.frame, to: frame, dragging: NSEvent.pressedMouseButtons != 0, now: now)
        if step == .follow || step == .resume { return step }
        if !revealAfterDock {
            revealAfterDock = true
            missingSince = nil
            panel.ignoresMouseEvents = true
            movie.setPaused(true)
            if step == .fade {
                movie.view.fadeForDock()
                fadeUntil = now + DockMotion.fadeSeconds
            }
        }
        if panel.isVisible && (frame == nil || now >= fadeUntil) { panel.orderOut(nil) }
        return step
    }

    /// 完全解绑或换窗后不得把上个窗口的缓存、动画和缺席计时继承给新窗口。
    func resetDock() {
        dock = DockMotion()
        revealAfterDock = false
        fadeUntil = 0
        missingSince = nil
    }

    /// 同进程附件可复用两秒，独立于程序坞的收起和还原。
    func park(_ row: BindingRule, pid: pid_t, now: Double) -> Bool {
        guard row.onlyMainWindow, let window = observed, window.pid == pid,
              movie.ready, movie.phase == .loop else { return false }
        if let parkedAt { return now - parkedAt < 2 }
        guard WindowSource.presence(of: window) == .onScreen else { return false }
        parkedAt = now
        panel.ignoresMouseEvents = true
        panel.orderOut(nil)
        movie.setPaused(true)
        return true
    }
}

/// 统一观察进程和桌面，主屏与副屏各自跟随可见主窗。开场只对当前激活的窗口生效。
@MainActor
final class Monitor: NSObject, ObservableObject {
    @Published private(set) var states: [UUID: String] = [:]
    private(set) var playbacks: [UUID: WindowPlayback] = [:]
    private var prefs = Preferences()
    private var entries: [UUID: Runtime] = [:]
    private var timer: Timer?
    private var rapidUntil = 0.0
    /// 仅在切换窗口的短时间内按高刷新率复核层级，平时保持原有轮询频率。
    private var switchingUntil = 0.0
    private var refreshQueued = false
    private var sleeping = false
    private var locked = false
    private var now: Double { ProcessInfo.processInfo.systemUptime }
    private let workspace = NSWorkspace.shared

    /// 订阅后再建立存量进程基线。冷启动判断不依赖窗口是否已经出现。
    func start(_ initial: Preferences) {
        let nc = workspace.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            nc.addObserver(self, selector: #selector(queueRefresh), name: name, object: nil)
        }
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didDeactivateApplicationNotification] {
            nc.addObserver(self, selector: #selector(focusChanging), name: name, object: nil)
        }
        // 从管理器设置页点回目标时，本应用即将失焦的通知通常早于工作区更新前台进程。
        NotificationCenter.default.addObserver(self, selector: #selector(focusChanging),
                                               name: NSApplication.willResignActiveNotification, object: nil)
        // 系统切换桌面后立即核对各屏，原桌面上的背景只暂停，应用隐藏仍撤层。
        for name in [NSWorkspace.didHideApplicationNotification, NSWorkspace.didUnhideApplicationNotification,
                     NSWorkspace.activeSpaceDidChangeNotification] {
            nc.addObserver(self, selector: #selector(refresh), name: name, object: nil)
        }
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification] {
            nc.addObserver(self, selector: #selector(sleep), name: name, object: nil)
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            nc.addObserver(self, selector: #selector(wake), name: name, object: nil)
        }
        nc.addObserver(self, selector: #selector(lockScreen), name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        nc.addObserver(self, selector: #selector(unlockScreen), name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        let dc = DistributedNotificationCenter.default()
        dc.addObserver(self, selector: #selector(lockScreen), name: .init("com.apple.screenIsLocked"), object: nil)
        dc.addObserver(self, selector: #selector(unlockScreen), name: .init("com.apple.screenIsUnlocked"), object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(occlusionChanged(_:)),
                                               name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        apply(initial)
    }

    /// 每个播放事件只通知自己的绑定，另一屏的窗口变化不能让本屏重新播放。
    func playback(for id: UUID) -> WindowPlayback {
        if let current = playbacks[id] { return current }
        let track = WindowPlayback()
        track.movie.changed = { [weak self] in self?.render(id) }
        playbacks[id] = track
        return track
    }

    /// 只重置已变更的绑定，编辑单个应用不会打断其他屏幕。
    func apply(_ settings: Preferences) {
        let old = prefs
        var next = settings
        next.rules = settings.rules.map(settings.effective)
        prefs = next
        for id in Array(playbacks.keys) {
            let row = next.rules.first { $0.id == id && $0.playable }
            if next.paused || row == nil { detach(id) }
            if row == nil { playbacks[id] = nil }
        }
        entries = entries.filter { id, _ in next.rules.contains { $0.id == id && $0.playable } }
        states = states.filter { id, _ in next.rules.contains { $0.id == id } }
        for row in next.rules {
            if !row.playable {
                let blocked = settings.rules.contains { $0.id == row.id && $0.playable }
                status(row.id, blocked ? "全局已关闭" : "未启用")
                continue
            }
            if !old.rules.contains(row) || entries[row.id] == nil {
                let prior = old.rules.first { $0.id == row.id }
                if let prior, !old.paused, !next.paused, updateEffects(from: prior, to: row) { continue }
                // 仅调整素材或透明度时继续认原主窗，避免在查看器打开时重新选窗。
                detach(row.id)
                let preserve = prior?.app == row.app && prior?.onlyMainWindow == true && row.onlyMainWindow
                let mainWindows = preserve ? entries[row.id]?.mainWindows ?? [:] : [:]
                entries[row.id] = Runtime(mainWindows: mainWindows)
            } else if old.paused != next.paused {
                entries[row.id]?.since = Date()
                _ = entries[row.id]?.session.claimIntro(now: now)
            }
        }
        refresh()
    }

    /// 只改分段开关时保留会话和主窗。切换开场不能让背景闪一下，切换背景也不能重播开场。
    private func updateEffects(from previous: BindingRule, to row: BindingRule) -> Bool {
        let id = row.id
        guard previous.playable, entries[id] != nil else { return false }
        var comparable = previous
        comparable.intro.enabled = row.intro.enabled
        comparable.loop.enabled = row.loop.enabled
        guard comparable == row else { return false }
        if previous.intro.playable != row.intro.playable {
            // 清除排队的重播。重新允许开场从下次启动起生效。
            _ = entries[id]?.session.claimIntro(now: now)
        }
        if let movie = playbacks[id]?.movie, movie.phase == .intro {
            movie.updateIntroEffects(row)
        } else if previous.background.playable != row.background.playable {
            detach(id)
            entries[id]?.session.loopFailed = false
        }
        return true
    }

    /// 手动暂停按绑定保留，不影响其他显示器上的播放。
    func paused(_ id: UUID) -> Bool { entries[id]?.session.paused == true }
    func running(_ id: UUID) -> Bool { entries[id]?.session.running == true }

    func togglePause(_ id: UUID) {
        guard running(id), !prefs.paused, prefs.rules.contains(where: { $0.id == id && $0.animatedBackground }) else { return }
        entries[id]?.session.paused.toggle()
        if let track = playbacks[id], track.observed != nil, track.parkedAt == nil, !track.dock.active, track.panel.isOnActiveSpace {
            if track.movie.phase == .intro { track.movie.skip() }
            // 由当前窗口状态与手动开关共同决定是否恢复，避免后台误播放一帧。
            render(id)
        }
        refresh()
    }

    /// 只重播选中应用。目标在另一屏时保留请求，等它真正获得焦点再播放开场。
    func replay(_ id: UUID) {
        guard running(id), !prefs.paused, prefs.rules.contains(where: { $0.id == id && $0.intro.playable }) else { return }
        detach(id)
        entries[id]?.session.paused = false
        entries[id]?.session.queueReplay(now: now)
        refresh()
    }

    @objc private func lockScreen() { locked = true; refresh() }
    @objc private func unlockScreen() { locked = false; refresh() }
    @objc private func sleep() { sleeping = true; refresh() }
    @objc private func wake() { sleeping = false; refresh() }

    /// 仅响应本管理器的可见动画面板，排序引发的通知不在当前调用栈中重入。
    @objc private func occlusionChanged(_ note: Notification) {
        // 原窗置前可能压住定格画面，也可能让被完全遮住的背景重新露出，两种变化都立即核对。
        guard let panel = note.object as? FloatingPanel, panel.isVisible else { return }
        focusChanging()
    }

    /// 窗口服务器和应用焦点可能先后变化，不能在收到第一次通知后就等下一轮常规采样。
    @objc private func focusChanging() {
        switchingUntil = now + 0.12
        queueRefresh()
    }

    /// 退出时失焦、下一应用激活和进程结束可能集中到达。同一轮只核对一次最新状态。
    @objc private func queueRefresh() {
        guard !refreshQueued else { return }
        refreshQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self, self.refreshQueued else { return }
            self.refresh()
        }
    }

    /// 扫描时排除已分配的动画面板，保留管理器设置页等真实遮挡物。
    private func capture(front: pid_t?) -> WindowSource.Desktop? {
        let overlays = playbacks.values.compactMap { $0.observed == nil ? nil : $0.panel.windowNumber }
        guard var desktop = WindowSource.capture(overlays: Set(overlays), front: front) else { return nil }
        if !desktop.sliding && playbacks.values.contains(where: { $0.sliding(in: desktop) }) {
            desktop.sliding = true
        }
        return desktop
    }

    /// 仅在有规则时轮询。多个应用共享一次窗口快照，移动期间短时提高刷新频率。
    @objc private func refresh() {
        // 若定时器或隐藏事件先完成检查，已排队的通知无需重复扫描。
        refreshQueued = false
        timer?.invalidate()
        timer = nil
        guard !sleeping, !locked, !prefs.paused, !entries.isEmpty else {
            for id in playbacks.keys { detach(id) }
            if prefs.paused { for id in entries.keys { status(id, "全部暂停") } }
            return
        }
        let front = workspace.frontmostApplication
        let multipleScreens = NSScreen.screens.count > 1
        // 单屏重启时也需检查管理器后方的主窗。只准备已启用的背景，不消耗开场机会。
        let settingsInFront = front?.processIdentifier == getpid() && NSApp.keyWindow is StudioWindow
        var desktop: WindowSource.Desktop?
        var tracking = false
        for row in prefs.rules where row.playable {
            let id = row.id
            guard var entry = entries[id] else { continue }
            // 只查绑定的应用，避免每条规则都等待其他进程的退出状态。新进程仍须核对路径与签名。
            let matches = NSRunningApplication.runningApplications(withBundleIdentifier: row.app.bundleID)
                .filter { !$0.isTerminated }
            var running = Set<ProcessKey>()
            for candidate in matches {
                let key = ProcessKey(pid: candidate.processIdentifier, started: candidate.launchDate)
                if entry.processes.contains(key) { running.insert(key); continue }
                guard let url = candidate.bundleURL, let actual = AppIdentity.inspect(url),
                      row.app.matches(path: actual.path, bundleID: actual.bundleID, team: actual.team) else { continue }
                running.insert(key)
            }
            if !entry.processes.isEmpty && entry.processes.isDisjoint(with: running) {
                // 旧进程已全部退出，新会话从头播放，无需向正在销毁的播放器读取进度。
                detach(id, savePosition: false)
                entry.session.observe(running: false, isNew: false, now: now)
            }
            let new = !running.isEmpty && running.allSatisfy { ($0.started ?? .distantPast) > entry.since }
            entry.session.observe(running: !running.isEmpty, isNew: new, now: now)
            if !entry.mainWindows.isEmpty {
                entry.mainWindows = entry.mainWindows.filter { running.contains($0.key) }
            }
            entry.processes = running
            entries[id] = entry
            if running.isEmpty {
                status(id, matches.isEmpty ? "等待启动" : "请核对应用位置或签名")
                continue
            }
            // 优先跟随前台进程。失焦后保留原进程的可见窗口，不把定格移给其他实例。
            let candidates = matches.filter { app in
                !app.isHidden && running.contains(ProcessKey(pid: app.processIdentifier, started: app.launchDate))
            }
            let focused = candidates.first { $0.processIdentifier == front?.processIdentifier }
            let track = playbacks[id]
            let existing = candidates.first { $0.processIdentifier == track?.observed?.pid }
            let allowBackground = multipleScreens || (settingsInFront && row.background.playable)
            let background = allowBackground && row.onlyMainWindow ? candidates.first : nil
            guard let app = focused ?? existing ?? background else {
                detach(id)
                status(id, entry.session.paused ? "手动暂停" : "等待切回")
                continue
            }
            if desktop == nil { desktop = capture(front: front?.processIdentifier) }
            // 滑动时系统负责移动窗口。保持各屏原有裁剪和播放状态，手势完成或取消后再按稳定坐标更新。
            if desktop?.sliding == true {
                tracking = true
                continue
            }
            if let desktop, track?.stayOnSpace(row, pid: app.processIdentifier, desktop: desktop) == true {
                // 自动暂停不改动会话开关。回来由 display 按手动暂停、同屏定格和副屏可见性恢复。
                status(id, entry.session.paused ? "手动暂停" : "留在原桌面")
                continue
            }
            let key = ProcessKey(pid: app.processIdentifier, started: app.launchDate)
            let pinned = entry.mainWindows[key]
            if let desktop, let track, track.observed?.pid == key.pid {
                let step = track.dockStep(in: desktop, pid: key.pid, now: now)
                if step != .follow {
                    // 未锁定主窗时，最小化后可以立刻切给本进程的其他正常窗口。
                    if !row.onlyMainWindow, focused != nil,
                       let next = WindowPolicy.choose(desktop.windows, owner: key.pid), next.number != track.observed?.number {
                        detach(id)
                    } else {
                        if step == .release && track.movie.phase == .loop {
                            // 两秒后释放实际解码资源，仅留原窗口标识和播放进度，进程退出仍走完整清理。
                            if track.movie.ready { entries[id]?.session.loopTime = track.movie.position }
                            track.movie.stop()
                        }
                        if (step == .wait || step == .resume), track.movie.phase == .idle,
                           !entry.session.loopFailed && row.background.playable {
                            // 长时间最小化后，窗口还在从程序坞展开时就准备首帧，停在保存的位置，暂不显示。
                            track.movie.begin(row, intro: false, offset: entry.session.loopTime, paused: true)
                        }
                        if step != .resume {
                            tracking = tracking || step != .release || focused != nil
                            if step == .fade || step == .wait { switchingUntil = now + 0.05 }
                            status(id, step == .wait && !track.panel.isVisible ? "等待窗口稳定" : "已最小化")
                            continue
                        }
                    }
                }
            }
            let overlay = track?.movie.presenting == true ? track?.panel.windowNumber : nil
            // 只有循环背景可以留在遮挡窗下，开场绝不能在对话框出现后继续接收点击。
            let previous = track?.movie.phase == .loop ? track?.observed : nil
            if let desktop, let active = WindowSource.front(in: desktop, pid: key.pid, rule: row, pinned: pinned,
                                                            overlay: overlay, previous: previous) {
                tracking = true
                follow(row, process: key, snapshot: active, focused: focused != nil)
            } else {
                tracking = tracking || focused != nil
                if focused == nil || track?.park(row, pid: key.pid, now: now) != true { detach(id) }
                track?.previous = nil
                status(id, focused == nil ? "等待切回" : pinned == nil ? "等待可识别的主窗口" : "等待返回主窗口")
            }
        }
        let rapid = tracking && (now < rapidUntil || NSEvent.pressedMouseButtons != 0)
        let visible = playbacks.values.contains { $0.observed != nil && $0.panel.isVisible }
        let interval: TimeInterval
        if tracking && now < switchingUntil {
            // 计时器在本次扫描完成后启动，留出快照和合成耗时，缩短主窗已经置前、背景仍在下方的空档。
            interval = 0.005
        } else {
            interval = !tracking ? 0.65 : rapid ? 1.0 / 60 : visible ? 1.0 / 30 : 0.08
        }
        let next = Timer(timeInterval: interval, target: self, selector: #selector(refresh), userInfo: nil, repeats: false)
        timer = next
        RunLoop.main.add(next, forMode: .common)
    }

    /// 新窗口需要两次稳定采样。同一窗口移动、切换会话以及焦点跨屏都不重建背景。
    private func follow(_ row: BindingRule, process: ProcessKey, snapshot: WindowSource.Snapshot, focused: Bool) {
        let id = row.id
        let track = playback(for: id)
        let movie = track.movie
        let panel = track.panel
        let window = snapshot.window
        let changed = track.previous != window
        defer { track.previous = window }
        if changed || snapshot.needsLift { rapidUntil = now + 0.35 }
        let same = track.observed?.number == window.number && track.observed?.pid == window.pid
        if !same {
            detach(id)
            guard !changed else { status(id, "正在定位"); return }
            if row.onlyMainWindow { entries[id]?.mainWindows[process] = window.number }
            panel.setFrame(window.frame, display: false)
        }
        track.observed = window
        let intro = focused && entries[id]?.session.claimIntro(now: now) == true && row.intro.playable
        if same && !intro {
            if !focused && movie.phase == .intro { movie.skip(animated: false); return }
            if !focused && movie.phase == .outro { movie.stop(); return }
            if movie.presenting {
                track.parkedAt = nil
                status(id, track.display(snapshot, rule: row, manualPause: paused(id), lift: false))
            }
            return
        }
        var playable = row
        if entries[id]?.session.loopFailed == true { playable.loop.enabled = false }
        guard intro || playable.background.playable else { status(id, "已就绪"); return }
        movie.begin(playable, intro: intro, offset: entries[id]?.session.loopTime ?? 0, paused: paused(id))
    }

    /// 异步解码结束时重新检查窗口归属，限制开场只能在有焦点的窗口接收跳过点击。
    private func render(_ id: UUID) {
        guard let track = playbacks[id], let window = track.observed else { return }
        let panel = track.panel
        let movie = track.movie
        // 过渡开始就放行，窗口归属检查和背景解码均不阻塞用户操作。
        if movie.phase != .intro || !movie.ready { panel.ignoresMouseEvents = true }
        guard movie.presenting else {
            panel.orderOut(nil)
            if movie.phase == .idle, let error = movie.error {
                if movie.loopFailed { entries[id]?.session.loopFailed = true }
                status(id, error)
            } else { status(id, movie.phase == .idle ? "已就绪" : "准备播放") }
            return
        }
        guard track.parkedAt == nil, !track.dock.active else { return }
        let front = workspace.frontmostApplication?.processIdentifier
        guard movie.phase != .intro || front == window.pid,
              let row = prefs.rules.first(where: { $0.id == id }),
              let desktop = capture(front: front) else { detach(id); return }
        // 首帧就绪回调也不能把另一桌面的临时坐标写入画面，下一次正常轮询会接回。
        guard !desktop.sliding else { return }
        guard let fresh = WindowSource.front(in: desktop, pid: window.pid, rule: row,
                                             pinned: row.onlyMainWindow ? window.number : nil,
                                             overlay: panel.windowNumber,
                                             previous: movie.phase == .loop ? window : nil),
              fresh.window.number == window.number else {
            detach(id)
            return
        }
        track.observed = fresh.window
        status(id, track.display(fresh, rule: row, manualPause: paused(id), lift: true))
    }

    /// 先撤下对应窗口再读取进度和清理解码器。只有同一会话内切窗才需要保留循环进度。
    private func detach(_ id: UUID, savePosition: Bool = true) {
        guard let track = playbacks[id] else { return }
        track.previous = nil
        track.resetDock()
        guard track.observed != nil else { return }
        track.observed = nil
        track.parkedAt = nil
        track.panel.ignoresMouseEvents = true
        track.panel.orderOut(nil)
        if savePosition && track.movie.phase == .loop && track.movie.ready {
            entries[id]?.session.loopTime = track.movie.position
        }
        track.panel.level = .normal
        track.movie.stop()
    }

    private func status(_ id: UUID, _ value: String) {
        if states[id] != value { states[id] = value }
    }

    /// 退出时解除所有监听，保留目标程序与原始媒体不变。
    func stop() {
        timer?.invalidate()
        timer = nil
        workspace.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
        refreshQueued = false
        for id in playbacks.keys { detach(id) }
        playbacks.removeAll()
    }
}
