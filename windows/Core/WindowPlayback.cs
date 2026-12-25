using System;
using System.Collections.Generic;
using System.Linq;

namespace AppSplashStudio.Core;

/// <summary>桌面物理像素及所在显示器，允许负坐标。相邻显示器上仅仅贴边的窗口互不遮挡。</summary>
internal readonly record struct WindowFrame(int Left, int Top, int Right, int Bottom, nint Monitor)
{
    public int Width => Right - Left;
    public int Height => Bottom - Top;
    public bool Overlaps(WindowFrame b) => Left < b.Right && Right > b.Left && Top < b.Bottom && Bottom > b.Top;
}

/// <summary>普通主窗可作为目标。文件面板等只参与遮挡，不会取得背景。</summary>
internal readonly record struct WindowInfo(nint Handle, int Pid, WindowFrame Frame, bool Candidate);

/// <summary>从前到后的同一次桌面采样，所有绑定共享。缺失前台时保留背景但暂停推进。</summary>
internal sealed class Desktop(nint foreground, IReadOnlyList<WindowInfo> windows)
{
    public WindowInfo Front { get; } = windows.FirstOrDefault(w => w.Handle == foreground);
    public IReadOnlyList<WindowInfo> Windows => windows;
    public WindowInfo Find(nint handle) => windows.FirstOrDefault(w => w.Handle == handle);
    public bool Unique(WindowInfo target) => target.Candidate &&
        !windows.Any(w => w.Pid == target.Pid && w.Handle != target.Handle && w.Candidate);

    // 调用方已确认旧句柄仍属于该进程。已有主窗在文件面板、最小化和其他桌面上仍保留原身份。
    public nint Select(int pid, Session session, bool mainOnly, nint current)
    {
        if (Front.Pid == pid && Front.Candidate &&
            session.Accepts(Front.Handle, mainOnly, !mainOnly || !session.NeedsPin || Unique(Front)))
            return Front.Handle;
        if (current != 0 || !mainOnly) return current;
        // 管理器在目标程序之后启动时，也可为副屏上无遮挡的唯一主窗挂载背景。
        var candidate = windows.FirstOrDefault(w => w.Pid == pid && w.Candidate && CanPlay(w));
        return candidate.Handle != 0 && session.Accepts(candidate.Handle, true, Unique(candidate))
            ? candidate.Handle : 0;
    }

    // 焦点切到别屏且原窗口上方没有相交的窗口才继续播放。实际遮挡由系统窗口顺序完成。
    public bool CanPlay(WindowInfo target)
    {
        if (Front.Handle == 0 || !target.Candidate) return false;
        if (Front.Handle == target.Handle) return true;
        if (Front.Frame.Monitor == 0 || Front.Frame.Monitor == target.Frame.Monitor) return false;
        foreach (var window in windows)
        {
            if (window.Handle == target.Handle) return true;
            if (window.Frame.Overlaps(target.Frame)) return false;
        }
        return false;
    }
}

/// <summary>准备首帧但不显示、可见且定格、正常播放。只影响自动播放，不修改保存的开关。</summary>
internal enum DisplayMode { Prepare, Freeze, Play }

/// <summary>真实浮层与测试共用的最小窗口操作。定位可重试，播放正常结束或出错则回调一次。</summary>
internal interface IWindowLayer
{
    bool Opening { get; }
    double? Position { get; }
    bool Place(WindowFrame frame, bool requireFocus);
    void Display(bool intro, double offset, DisplayMode mode);
    void Park(bool fade);
    void Close();
}

/// <summary>一条绑定在同一进程同一窗口上的播放状态。换进程、换窗或改素材时整体移除。</summary>
internal sealed class WindowPlayback(nint handle, Rule rule, Session session,
    Func<Action<IWindowLayer, string?>, IWindowLayer> create, Action<string> notify) : IDisposable
{
    private IWindowLayer? layer;
    private bool completed;
    private double offset;
    private double? hiddenSince, failedSince;
    private double holdUntil, restoreProbeUntil, stableAt, retryAt, retryDelay;
    private WindowFrame? restoring;
    public nint Handle => handle;
    // 下一次必须复查的单调时钟秒数。空闲时仅由窗口事件或低频轮询触发。
    public double NextCheck { get; private set; } = double.PositiveInfinity;

    // 系统通知可能早于最小化标志。若动画被取消或丢失了还原事件，最多等待 350 毫秒。
    public void Minimize(bool starting, double now)
    {
        holdUntil = starting ? now + 0.35 : 0;
        // 还原通知可能早于可见标志，不能等到下一次空闲轮询才准备首帧。
        restoreProbeUntil = starting ? 0 : now + 0.35;
        failedSince = null;
        retryAt = retryDelay = 0;
        hiddenSince ??= now;
        restoring = null;
        if (layer?.Opening == true) Release();
        else layer?.Park(starting);
    }

    // now 为单调时钟秒数。不可见时停止解码，短时间还原复用播放器，长时间只留播放位置。
    public void Update(Desktop desktop, double now)
    {
        NextCheck = double.PositiveInfinity;
        var window = desktop.Find(handle);
        if (!window.Candidate || now < holdUntil)
        {
            if (!window.Candidate)
            {
                holdUntil = 0;
                if (now < restoreProbeUntil) NextCheck = now + 0.016;
            }
            else NextCheck = Math.Min(holdUntil, now + 0.04);
            hiddenSince ??= now;
            restoring = null;
            if (layer?.Opening == true) Release();
            else if (!window.Candidate) layer?.Park(false);
            if (now >= hiddenSince.Value + 2) Release();
            else if (layer != null) NextCheck = Math.Min(NextCheck, hiddenSince.Value + 2);
            return;
        }

        restoreProbeUntil = 0;
        bool focused = desktop.Front.Handle == handle;
        if (!focused && layer?.Opening == true) Release();
        bool preparing = false;
        if (hiddenSince != null)
        {
            // 系统还原时可能先给出过渡坐标。提前准备解码，但位置连续稳定 50 毫秒后才淡入。
            if (restoring != window.Frame) { restoring = window.Frame; stableAt = now + 0.05; }
            if (now < stableAt) { preparing = true; NextCheck = stableAt; }
            else { hiddenSince = null; restoring = null; }
        }
        bool intro = focused && !preparing && rule.Intro.Playable && session.Pending(now);
        if (!intro && (completed || (layer == null && !rule.ResolvedBackground.Playable))) return;
        if (now < retryAt) { NextCheck = retryAt; return; }
        if (intro) { Release(); completed = false; }
        var current = layer ??= create(Finished);
        if (!current.Place(window.Frame, intro || current.Opening))
        {
            // 定位竞争只撤层，绝不当作视频结束。持续失败时释放解码器，重试只探测窗口，不打开媒体。
            if (!ReferenceEquals(current, layer)) return;
            current.Park(false);
            failedSince ??= now;
            if (current.Opening || now - failedSince >= 2) Release();
            retryDelay = retryDelay == 0 ? 0.04 : Math.Min(1, retryDelay * 2);
            NextCheck = retryAt = now + retryDelay;
            return;
        }
        failedSince = null;
        retryAt = retryDelay = 0;
        if (intro) session.Claim(now);
        current.Display(intro, offset, preparing ? DisplayMode.Prepare :
            desktop.CanPlay(window) ? DisplayMode.Play : DisplayMode.Freeze);
    }

    // 回调可能来自已撤下的窗口。仅当前实例正常结束或媒体失败才阻止轮询重新打开。
    private void Finished(IWindowLayer sender, string? error)
    {
        if (!ReferenceEquals(layer, sender)) return;
        completed = true;
        Release();
        if (error != null) notify(error);
    }

    private void Release()
    {
        var old = layer;
        layer = null;
        if (old?.Position is double seconds) offset = seconds;
        old?.Close();
    }

    // 全局暂停时不再监听系统事件，立即收起并释放资源，保留同一绑定的进度及已消费的开场。
    public void Suspend()
    {
        Release();
        hiddenSince = failedSince = null;
        holdUntil = restoreProbeUntil = retryAt = retryDelay = 0;
        restoring = null;
    }

    public void Dispose() => Release();
}
