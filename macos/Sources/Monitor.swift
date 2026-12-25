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

    var playbackStatus: String {
        if movie.phase == .outro { return "开场淡出中" }
        return movie.view.still != nil ? "尾帧定格" : movie.paused ? "手动暂停" : movie.phase == .intro ? "开场播放中" : "循环播放中"
    }

    /// 自动定格只改变播放状态，不写入用户的手动暂停开关。恢复时在原画面上接着播放。
    func display(_ snapshot: WindowSource.Snapshot, rule: BindingRule, manualPause: Bool, lift: Bool) -> String {
        let passThrough = movie.phase != .intro
        if panel.ignoresMouseEvents != passThrough { panel.ignoresMouseEvents = passThrough }
        let level: NSWindow.Level = rule.onlyMainWindow && movie.phase == .loop && !snapshot.frozen ? .floating : .normal
        let reorder = panel.level != level
        if reorder { panel.level = level }
        panel.align(to: snapshot.window, lift: lift || reorder || !panel.isVisible || snapshot.needsLift,
                    displayedFrame: snapshot.overlayFrame)
        if movie.phase == .loop {
            let pause = manualPause || snapshot.frozen
            if movie.paused != pause { movie.setPaused(pause) }
            if snapshot.frozen && !manualPause && movie.view.still == nil { return "切走定格" }
        }
        return playbackStatus
    }

    /// 让系统把已显示的背景留在原桌面。不能在这里撤窗或重新排序，否则滑回时要等桌面切换完成才看得到背景。
    func stayOnSpace(_ row: BindingRule, pid: pid_t, desktop: WindowSource.Desktop) -> Bool {
        guard let window = observed, window.pid == pid, parkedAt == nil,
              movie.phase == .loop, movie.ready, panel.isVisible else { return false }
        let displayed = desktop.overlays[panel.windowNumber]?.frame
        if panel.isOnActiveSpace {
            // 滑动期间，窗口可能先滑出显示器的几何范围，之后系统才发桌面切换通知。
            // 只有原窗和浮层被系统一起水平平移才保留，单独拖动、最小化和查看器仍走原判断。
            guard let displayed, displayed.size == panel.frame.size,
                  displayed.minY == panel.frame.minY, abs(displayed.minX - panel.frame.minX) > 1,
                  desktop.windows.contains(where: {
                      $0.pid == pid && $0.number == window.number && $0.frame == displayed
                  }) else { return false }
        } else {
            // 目标若已单独移到当前桌面，交回常规跟随。不限主窗时也允许前台应用切换到另一扇窗口。
            if displayed == nil && desktop.windows.contains(where: {
                $0.pid == pid && ($0.number == window.number || (!row.onlyMainWindow && desktop.activePID == pid))
            }) { return false }
            guard WindowSource.presence(of: window) != .missing else { return false }
        }
        if !movie.paused && movie.view.still == nil { movie.setPaused(true) }
        return true
    }

    /// 同进程附件可复用两秒。最小化和进程退出都不保留播放器。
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
    private var refreshQueued = false
    private var sleeping = false
    private var locked = false
    private var now: Double { ProcessInfo.processInfo.systemUptime }
    private let workspace = NSWorkspace.shared

    /// 订阅后再建立存量进程基线。冷启动判断不依赖窗口是否已经出现。
    func start(_ initial: Preferences) {
        let nc = workspace.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                     NSWorkspace.didActivateApplicationNotification, NSWorkspace.didDeactivateApplicationNotification] {
            nc.addObserver(self, selector: #selector(queueRefresh), name: name, object: nil)
        }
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
    func apply(_ next: Preferences) {
        let old = prefs
        prefs = next
        for id in Array(playbacks.keys) {
            let row = next.rules.first { $0.id == id && $0.playable }
            if next.paused || row == nil || !old.rules.contains(where: { $0 == row }) { detach(id) }
            if row == nil { playbacks[id] = nil }
        }
        entries = entries.filter { id, _ in next.rules.contains { $0.id == id && $0.playable } }
        states = states.filter { id, _ in next.rules.contains { $0.id == id } }
        for row in next.rules {
            if !row.playable { status(row.id, "未启用"); continue }
            if !old.rules.contains(row) || entries[row.id] == nil {
                // 仅调整素材或透明度时继续认原主窗，避免在查看器打开时重新选窗。
                let prior = old.rules.first { $0.id == row.id }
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

    /// 手动暂停按绑定保留，不影响其他显示器上的播放。
    func paused(_ id: UUID) -> Bool { entries[id]?.session.paused == true }
    func running(_ id: UUID) -> Bool { entries[id]?.session.running == true }

    func togglePause(_ id: UUID) {
        guard running(id) else { return }
        entries[id]?.session.paused.toggle()
        if let track = playbacks[id], track.observed != nil, track.parkedAt == nil, track.panel.isOnActiveSpace {
            if track.movie.phase == .intro { track.movie.skip() }
            // 由当前窗口状态与手动开关共同决定是否恢复，避免后台误播放一帧。
            render(id)
        }
        refresh()
    }

    /// 只重播选中应用。目标在另一屏时保留请求，等它真正获得焦点再播放开场。
    func replay(_ id: UUID) {
        guard running(id), !prefs.paused else { return }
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
        guard let panel = note.object as? FloatingPanel, panel.isVisible,
              !panel.occlusionState.contains(.visible) else { return }
        rapidUntil = now + 0.35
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
        return WindowSource.capture(overlays: Set(overlays), front: front)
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
            let secondary = multipleScreens && row.onlyMainWindow ? candidates.first : nil
            guard let app = focused ?? existing ?? secondary else {
                detach(id)
                status(id, entry.session.paused ? "手动暂停" : "等待切回")
                continue
            }
            if desktop == nil { desktop = capture(front: front?.processIdentifier) }
            if let desktop, track?.stayOnSpace(row, pid: app.processIdentifier, desktop: desktop) == true {
                // 自动暂停不改动会话开关。回来由 display 按手动暂停、同屏定格和副屏可见性恢复。
                // 手势可能中途取消，原桌面仍活跃时继续检查，避免等待下一次系统通知。
                tracking = tracking || track?.panel.isOnActiveSpace == true
                status(id, entry.session.paused ? "手动暂停" : "留在原桌面")
                continue
            }
            let key = ProcessKey(pid: app.processIdentifier, started: app.launchDate)
            let pinned = entry.mainWindows[key]
            let overlay = track?.movie.presenting == true ? track?.panel.windowNumber : nil
            if let desktop, let active = WindowSource.front(in: desktop, pid: key.pid, rule: row, pinned: pinned,
                                                            overlay: overlay, previous: track?.observed) {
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
        let interval = !tracking ? 0.65 : rapid ? 1.0 / 60 : visible ? 1.0 / 30 : 0.08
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
        guard track.parkedAt == nil else { return }
        let front = workspace.frontmostApplication?.processIdentifier
        guard movie.phase != .intro || front == window.pid,
              let row = prefs.rules.first(where: { $0.id == id }),
              let desktop = capture(front: front),
              let fresh = WindowSource.front(in: desktop, pid: window.pid, rule: row,
                                             pinned: row.onlyMainWindow ? window.number : nil, previous: window),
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
