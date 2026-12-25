using System;
using System.Runtime.InteropServices;

namespace AppSplashStudio;

/// <summary>只取进程归属、窗口样式和几何数据，不读取窗口标题或内容。</summary>
internal static class NativeWindows
{
    // 系统合成器返回的是物理像素，可含位于主屏左侧或上方的负坐标。
    [StructLayout(LayoutKind.Sequential)]
    internal struct Bounds
    {
        public int Left, Top, Right, Bottom;
        public readonly int Width => Right - Left;
        public readonly int Height => Bottom - Top;
    }

    private const int ExtendedStyle = -20, ToolWindow = 0x80, Transparent = 0x20, NoActivate = 0x08000000;
    private const uint Owner = 4, Previous = 3, FrameBounds = 9, Cloaked = 14;
    private const uint KeepFocus = 0x10, NoReorder = 0x04;

    private delegate bool Enumerate(nint window, nint context);

    [DllImport("user32.dll")] internal static extern nint GetForegroundWindow();
    [DllImport("user32.dll")] private static extern int GetWindowThreadProcessId(nint window, out int process);
    [DllImport("user32.dll")] private static extern nint GetWindow(nint window, uint relation);
    [DllImport("user32.dll")] private static extern bool IsWindowVisible(nint window);
    [DllImport("user32.dll")] private static extern bool IsIconic(nint window);
    [DllImport("user32.dll")] private static extern bool EnumWindows(Enumerate callback, nint context);
    [DllImport("user32.dll")] private static extern uint GetDpiForWindow(nint window);
    [DllImport("user32.dll", EntryPoint = "GetWindowLongPtrW")] private static extern nint GetStyle(nint window, int index);
    [DllImport("user32.dll", EntryPoint = "SetWindowLongPtrW", SetLastError = true)]
    private static extern nint SetStyle(nint window, int index, nint value);
    [DllImport("user32.dll")] private static extern bool SetWindowPos(nint window, nint after, int x, int y, int width, int height, uint flags);
    [DllImport("dwmapi.dll", EntryPoint = "DwmGetWindowAttribute")]
    private static extern int ReadBounds(nint window, uint attribute, out Bounds bounds, int size);
    [DllImport("dwmapi.dll", EntryPoint = "DwmGetWindowAttribute")]
    private static extern int ReadFlag(nint window, uint attribute, out int flag, int size);

    /// <summary>句柄已失效时返回零，调用方随即撤去浮层。</summary>
    internal static int ProcessId(nint window)
    {
        GetWindowThreadProcessId(window, out int id);
        return id;
    }

    /// <summary>只跟踪普通、可见、未最小化且不在其他虚拟桌面的候选窗口。</summary>
    internal static bool TryFrame(nint window, out Bounds frame)
    {
        frame = default;
        if (window == 0 || !IsWindowVisible(window) || IsIconic(window) || GetWindow(window, Owner) != 0 ||
            (GetStyle(window, ExtendedStyle) & (ToolWindow | NoActivate)) != 0 ||
            ReadFlag(window, Cloaked, out int hidden, sizeof(int)) != 0 || hidden != 0 ||
            ReadBounds(window, FrameBounds, out frame, Marshal.SizeOf<Bounds>()) != 0) return false;
        double scale = GetDpiForWindow(window) / 96.0;
        return scale > 0 && frame.Width >= 300 * scale && frame.Height >= 180 * scale;
    }

    /// <summary>仅在首次确认主窗口时枚举，发现同进程第二个候选立即停止。</summary>
    internal static bool IsUnique(nint target, int pid)
    {
        bool complete = EnumWindows((window, context) =>
            window == target || ProcessId(window) != pid || !TryFrame(window, out _), 0);
        return complete && target == GetForegroundWindow() && ProcessId(target) == pid;
    }

    /// <summary>背景阶段让鼠标穿透分层窗口。若系统拒绝设置，调用方直接关闭浮层。</summary>
    internal static bool Configure(nint overlay, bool clicksThrough)
    {
        var flags = GetStyle(overlay, ExtendedStyle) | ToolWindow | NoActivate;
        flags = clicksThrough ? flags | Transparent : flags & ~Transparent;
        return SetStyle(overlay, ExtendedStyle, flags) != 0 || Marshal.GetLastWin32Error() == 0;
    }

    /// <summary>只在前台目标上方显示普通层，不设置跨应用的永久置顶，不抢焦点。</summary>
    internal static bool Align(nint overlay, nint target, Bounds frame, bool moved)
    {
        if (target != GetForegroundWindow()) return false;
        bool above = GetWindow(target, Previous) == overlay;
        if (above && !moved) return true;
        return SetWindowPos(overlay, 0, frame.Left, frame.Top, frame.Width, frame.Height,
            KeepFocus | (above ? NoReorder : 0));
    }
}
