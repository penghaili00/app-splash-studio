using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.Linq;
using System.Windows.Threading;
using AppSplashStudio.Core;

namespace AppSplashStudio;

/// <summary>为每个已核实的应用实例独立跟随窗口。所有窗口与播放器操作只在界面线程执行。</summary>
internal sealed class WindowWatcher : IDisposable
{
    private readonly DateTime launched = DateTime.UtcNow;
    private readonly DispatcherTimer timer = new(DispatcherPriority.Render);
    private readonly Action<string> notify;
    private Rule[] bindings = [];
    private readonly Dictionary<int, Instance> instances = new();
    private readonly Dictionary<nint, bool> minimizing = new();
    private WindowEvents? events;
    private double due, lastTick, discoverAt, switchingUntil;
    private nint previousFront;
    private static double Now => Environment.TickCount64 / 1000.0;

    /// <summary>保留进程对象以识别进程退出与编号复用，单次开场和唯一主窗只在本实例内共享。</summary>
    private sealed class Instance(Process process, DateTime born, Rule rule, Session session) : IDisposable
    {
        internal Process Process { get; } = process;
        internal DateTime Born { get; } = born;
        internal Rule Rule { get; set; } = rule;
        internal Session Session { get; } = session;
        internal WindowPlayback? Playback { get; set; }

        internal void Detach()
        {
            Playback?.Dispose();
            Playback = null;
        }

        public void Dispose()
        {
            Detach();
            Process.Dispose();
        }
    }

    public WindowWatcher(Action<string> notify)
    {
        this.notify = notify;
        timer.Tick += Tick;
    }

    // 只撤销被移除或真正变更的绑定。保存另一应用时不销毁正在播放的背景。
    public void Apply(Settings settings)
    {
        bindings = settings.Rules.Where(r => r.Playable).ToArray();
        foreach (var (pid, app) in instances.ToArray())
        {
            var next = bindings.FirstOrDefault(r => r.Matches(app.Rule.Executable));
            if (next == null) { Remove(pid); continue; }
            if (app.Rule != next) { app.Detach(); app.Rule = next; }
            if (settings.Paused) app.Playback?.Suspend();
        }
        if (settings.Paused || bindings.Length == 0) { StopListening(); return; }
        events ??= new WindowEvents(Signal);
        discoverAt = 0;
        Schedule(Now);
    }

    // 手动重播仍要求完整路径匹配，切回前不提前占用开场或打断其他应用。
    public bool Replay(Rule rule)
    {
        if (events == null || !bindings.Contains(rule) || !rule.Intro.Playable) return false;
        var candidates = Process.GetProcessesByName(rule.Name);
        try
        {
            foreach (var candidate in candidates)
            {
                try
                {
                    if (candidate.MainWindowHandle == 0 || Identify(candidate.Id) is not { } app || app.Rule != rule)
                        continue;
                    app.Session.Replay(Now);
                    Schedule(Now);
                    return true;
                }
                catch (Exception e) when (Unavailable(e)) { }
            }
            return false;
        }
        finally { foreach (var candidate in candidates) candidate.Dispose(); }
    }

    // 只有匹配完整路径的进程才留下句柄。开始时间用于计算剩余开场期限，管理器重启不补播。
    private Instance? Identify(int pid)
    {
        if (pid == 0 || pid == Environment.ProcessId) return null;
        Process? pending = null;
        try
        {
            pending = Process.GetProcessById(pid);
            var born = pending.StartTime.ToUniversalTime();
            if (instances.TryGetValue(pid, out var known))
            {
                // 间隔采样或全局暂停期间原进程可能退出，系统可把同一编号分给别的程序。
                if (known.Born == born && !known.Process.HasExited) return known;
                Remove(pid);
            }
            if (pending.MainModule?.FileName is not string path ||
                bindings.FirstOrDefault(r => r.Matches(path)) is not { } rule) return null;
            var started = Now - Math.Max(0, (DateTime.UtcNow - born).TotalSeconds);
            var app = new Instance(pending, born, rule, new Session(born >= launched, started));
            instances[pid] = app;
            pending = null;
            return app;
        }
        catch (Exception e) when (Unavailable(e)) { Remove(pid); return null; }
        finally { pending?.Dispose(); }
    }

    private static bool Unavailable(Exception e) => e is Win32Exception or ArgumentException
        or InvalidOperationException or NotSupportedException;

    // 回调只排队，避免在原生事件栈里改窗口顺序。密集拖动事件合并到同一帧。
    private void Signal(uint kind, nint handle)
    {
        // 子控件销毁后无法再查询父窗口，忽略不影响已跟随目标的销毁通知。
        if (kind == WindowEvents.Destroy && handle != previousFront &&
            !instances.Values.Any(app => app.Playback?.Handle == handle || app.Session.Pinned == handle)) return;
        if (kind == WindowEvents.MinimizeStart || kind == WindowEvents.MinimizeEnd)
            minimizing[handle] = kind == WindowEvents.MinimizeStart;
        double now = Now;
        if (kind == WindowEvents.Foreground)
        {
            // 系统可能先发前台事件、后完成窗口排序，短暂复查，避免等到空闲轮询才把背景提回原位。
            previousFront = 0;
            switchingUntil = now + 0.08;
        }
        Schedule(now);
    }

    // 只允许提前唤醒，不能让后续事件反复重置已排队的计时器，导致拖动结束前始终不刷新。
    private void Schedule(double when)
    {
        if (events == null) return;
        when = Math.Max(when, lastTick + 0.016);
        if (timer.IsEnabled && when >= due) return;
        due = when;
        timer.Stop();
        timer.Interval = TimeSpan.FromSeconds(Math.Max(0.001, when - Now));
        timer.Start();
    }

    private void Tick(object? sender, EventArgs e)
    {
        timer.Stop();
        if (events == null) return;
        double now = lastTick = Now;
        var desktop = NativeWindows.Capture();
        // 先取走这一轮的收起信号，后续重入的通知留给下一帧。
        var signals = minimizing.ToArray();
        minimizing.Clear();
        if (desktop.Front.Candidate && (desktop.Front.Handle != previousFront || now >= discoverAt))
            Identify(desktop.Front.Pid);
        previousFront = desktop.Front.Candidate ? desktop.Front.Handle : 0;
        if (now >= discoverAt)
        {
            discoverAt = now + 2;
            // 仅在低频扫描时复核后台进程出生时间，拖动期间不重复打开进程。
            foreach (int pid in instances.Keys.ToArray())
                if (pid != desktop.Front.Pid || !desktop.Front.Candidate) Identify(pid);
            // 登录启动、恢复全部播放时，副屏上的应用可能始终没有获得焦点。
            if (bindings.Any(rule => rule.MainWindowOnly && rule.ResolvedBackground.Playable))
                foreach (var candidate in desktop.Windows)
                    if (candidate.Candidate && candidate.Handle != previousFront &&
                        !instances.ContainsKey(candidate.Pid) && desktop.CanPlay(candidate) && desktop.Unique(candidate))
                        Identify(candidate.Pid);
        }

        foreach (var (pid, app) in instances.ToArray())
        {
            try
            {
                if (app.Process.HasExited) { Remove(pid); continue; }
                var session = app.Session;
                if (!session.NeedsPin && NativeWindows.Gone(session.Pinned, pid)) session.Destroyed(session.Pinned);
                if (app.Playback is { } prior && NativeWindows.Gone(prior.Handle, pid)) app.Detach();
                nint handle = desktop.Select(pid, session, app.Rule.MainWindowOnly, app.Playback?.Handle ?? 0);
                if (handle == 0) continue;
                if (app.Playback?.Handle != handle)
                {
                    app.Detach();
                    app.Playback = new WindowPlayback(handle, app.Rule, session,
                        done => new Overlay(handle, pid, app.Rule, done), notify);
                }
                foreach (var signal in signals)
                    if (signal.Key == handle) app.Playback.Minimize(signal.Value, now);
                app.Playback.Update(desktop, now);
                if (double.IsFinite(app.Playback.NextCheck)) Schedule(app.Playback.NextCheck);
            }
            // 权限或进程在快照期间改变，只撤掉当前实例，其他显示器继续工作。
            catch (Exception error) when (Unavailable(error)) { Remove(pid); }
        }
        // 事件为主，低频轮询补漏。若系统拒绝部分监听则回到原有的 80 毫秒间隔。
        Schedule(now + (now < switchingUntil ? 0.016 : events?.Complete == true ? 0.4 : 0.08));
    }

    private void Remove(int pid)
    {
        if (instances.Remove(pid, out var app)) app.Dispose();
    }

    private void StopListening()
    {
        events?.Dispose();
        events = null;
        timer.Stop();
        minimizing.Clear();
        previousFront = 0;
        switchingUntil = 0;
    }

    public void Dispose()
    {
        StopListening();
        timer.Tick -= Tick;
        foreach (var app in instances.Values) app.Dispose();
        instances.Clear();
    }
}
