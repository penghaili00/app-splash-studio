using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;

namespace AppSplashStudio;

/// <summary>仅在创建观察器的界面线程接收系统窗口变化，不把代码加载到其他进程。</summary>
internal sealed class WindowEvents : IDisposable
{
    // 系统前台变化、收起前和还原前通知，以及窗口销毁、显示、隐藏、位置和虚拟桌面可见性变化。
    internal const uint Foreground = 0x0003, MinimizeStart = 0x0016, MinimizeEnd = 0x0017;
    internal const uint Destroy = 0x8001;
    private const uint Hide = 0x8003, Location = 0x800B, Cloaked = 0x8017, Uncloaked = 0x8018;
    private const uint SkipOwnProcess = 2, RootWindow = 2;
    private delegate void WinEvent(nint hook, uint kind, nint window, int objectId, int child, uint thread, uint time);

    [DllImport("user32.dll")] private static extern nint SetWinEventHook(uint first, uint last,
        nint module, WinEvent callback, uint process, uint thread, uint flags);
    [DllImport("user32.dll")] private static extern bool UnhookWinEvent(nint hook);
    [DllImport("user32.dll")] private static extern nint GetAncestor(nint window, uint flags);

    private readonly List<nint> hooks = [];
    private readonly Action<uint, nint> changed;
    // 原生回调存活期必须覆盖所有注册句柄，直到解除最后一个监听。
    private readonly WinEvent handler;
    private bool disposed;
    public bool Complete { get; private set; } = true;

    public WindowEvents(Action<uint, nint> changed)
    {
        this.changed = changed;
        handler = Received;
        // 前台通知包含本管理器，便于打开设置时立即定格。几何通知跳过自己，避免移动浮层触发循环。
        Watch(Foreground, Foreground, 0);
        Watch(MinimizeStart, MinimizeEnd, SkipOwnProcess);
        Watch(Destroy, Hide, SkipOwnProcess);
        Watch(Location, Location, SkipOwnProcess);
        Watch(Cloaked, Uncloaked, SkipOwnProcess);
    }

    // WINEVENT_OUTOFCONTEXT 的值为 0。部分监听不可用时仍让定时器按原频率兜底。
    private void Watch(uint first, uint last, uint flags)
    {
        nint hook = SetWinEventHook(first, last, 0, handler, 0, 0, flags);
        if (hook == 0) Complete = false;
        else hooks.Add(hook);
    }

    // 只关心顶层窗口本身，忽略光标和子控件。销毁时句柄可能已无效，交给观察器复核。
    private void Received(nint hook, uint kind, nint window, int objectId, int child, uint thread, uint time)
    {
        if (disposed || window == 0 || objectId != 0 || child != 0) return;
        if (kind > Destroy && GetAncestor(window, RootWindow) != window) return;
        changed(kind, window);
    }

    public void Dispose()
    {
        if (disposed) return;
        disposed = true;
        foreach (nint hook in hooks) UnhookWinEvent(hook);
        hooks.Clear();
        GC.KeepAlive(handler);
    }
}
