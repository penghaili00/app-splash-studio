using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.Linq;
using System.Windows.Threading;
using AppSplashStudio.Core;

namespace AppSplashStudio;

/// <summary>跟随前台普通窗口。只读进程身份和窗口边界，不注入目标进程。</summary>
internal sealed class WindowWatcher : IDisposable
{
    private readonly DateTime launched = DateTime.UtcNow;
    private readonly DispatcherTimer timer = new() { Interval = TimeSpan.FromMilliseconds(80) };
    private readonly Dictionary<(int Id, DateTime Born), Session> sessions = new();
    private readonly Action<string> notify;
    private Rule[] bindings = [];
    private Process? foreground;
    private Rule? matched;
    private Session? session;
    private nint lastTarget;
    private Overlay? overlay;
    private static double Now => Environment.TickCount64 / 1000.0;

    public WindowWatcher(Action<string> notify)
    {
        this.notify = notify;
        timer.Tick += Tick;
    }

    // 只接收落盘后的配置。全局暂停或没有可播绑定时停止轮询。
    public void Apply(Settings settings)
    {
        timer.Stop();
        Reset();
        bindings = settings.Paused ? [] : settings.Rules.Where(r => r.Playable).ToArray();
        if (bindings.Length > 0) timer.Start();
    }

    // 绑定进程的启动时间防止进程号复用。存量应用切回时不会突然播放开场。
    private Session Identify(Process process)
    {
        var born = process.StartTime.ToUniversalTime();
        var key = (process.Id, born);
        if (sessions.TryGetValue(key, out var current)) return current;
        var started = Now - Math.Max(0, (DateTime.UtcNow - born).TotalSeconds);
        current = new Session(born >= launched, started);
        sessions[key] = current;
        // 仅在首次遇到新实例时移除已退出会话，不把退出进程的句柄留在定时器里。
        foreach (var old in sessions.Keys.ToArray())
        {
            if (old == key) continue;
            try
            {
                using var item = Process.GetProcessById(old.Id);
                if (item.StartTime.ToUniversalTime() != old.Born) sessions.Remove(old);
            }
            catch (Exception e) when (Unavailable(e)) { sessions.Remove(old); }
        }
        return current;
    }

    // 只为正在运行且有主窗口的匹配进程排队，不代替用户启动应用。
    public bool Replay(Rule rule)
    {
        if (!bindings.Contains(rule) || !rule.Intro.Playable) return false;
        var candidates = Process.GetProcessesByName(rule.Name);
        try
        {
            foreach (var candidate in candidates)
            {
                try
                {
                    if (candidate.MainWindowHandle == 0 || candidate.MainModule?.FileName is not string path ||
                        !rule.Matches(path)) continue;
                    Identify(candidate).Replay(Now);
                    if (matched == rule) Withdraw();
                    return true;
                }
                catch (Exception e) when (Unavailable(e)) { }
            }
            return false;
        }
        finally { foreach (var candidate in candidates) candidate.Dispose(); }
    }

    // 权限不足或目标刚退出时不尝试提升权限，也不能继续沿用上一窗口。
    private static bool Unavailable(Exception e) => e is Win32Exception or ArgumentException
        or InvalidOperationException or NotSupportedException;

    private void Tick(object? sender, EventArgs e)
    {
        try
        {
            var target = NativeWindows.GetForegroundWindow();
            int pid = NativeWindows.ProcessId(target);
            if (pid == 0 || pid == Environment.ProcessId)
            {
                if (foreground != null) Reset();
                return;
            }
            // 同一进程切换聊天、切换页面或改变大小时不重新加载素材。
            if (foreground == null || foreground.Id != pid || foreground.HasExited)
            {
                Reset();
                foreground = Process.GetProcessById(pid);
                var path = foreground.MainModule?.FileName;
                matched = path == null ? null : bindings.FirstOrDefault(rule => rule.Matches(path));
                if (matched != null) session = Identify(foreground);
            }
            if (matched == null || session == null) return;
            if (!NativeWindows.TryFrame(target, out var frame) ||
                !session.Accepts(target, matched.MainWindowOnly,
                    !matched.MainWindowOnly || !session.NeedsPin || NativeWindows.IsUnique(target, pid)))
            {
                Withdraw();
                return;
            }
            if (target == lastTarget) { overlay?.Follow(frame); return; }
            Withdraw();
            // 即使文件损坏也只尝试一次，避免每次轮询重复解码或反复遮挡窗口。
            lastTarget = target;
            bool intro = session.Claim(Now) && matched.Intro.Playable;
            if (!intro && !matched.ResolvedBackground.Playable) return;
            overlay = new Overlay(target, matched, error =>
            {
                overlay = null;
                if (error != null) notify(error);
            });
            overlay.Present(frame, intro);
        }
        catch (Exception error) when (Unavailable(error)) { Reset(); }
    }

    // 先撤层再释放身份缓存，避免最小化、关窗后残留一帧。
    private void Withdraw()
    {
        lastTarget = 0;
        overlay?.Close();
        overlay = null;
    }

    private void Reset()
    {
        Withdraw();
        foreground?.Dispose();
        foreground = null;
        matched = null;
        session = null;
    }

    public void Dispose()
    {
        timer.Stop();
        timer.Tick -= Tick;
        Reset();
        sessions.Clear();
    }
}
