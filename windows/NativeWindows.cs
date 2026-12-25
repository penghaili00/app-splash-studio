using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using AppSplashStudio.Core;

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

    private const int ExtendedStyle = -20, Topmost = 8, ToolWindow = 0x80, Transparent = 0x20, NoActivate = 0x08000000;
    private const uint Owner = 4, Previous = 3, FrameBounds = 9, Cloaked = 14;
    private const uint KeepFocus = 0x10, NoReorder = 0x04, KeepOwner = 0x200;

    private delegate bool Enumerate(nint window, nint context);

    [DllImport("user32.dll")] internal static extern nint GetForegroundWindow();
    [DllImport("user32.dll")] private static extern int GetWindowThreadProcessId(nint window, out int process);
    [DllImport("user32.dll")] private static extern nint GetWindow(nint window, uint relation);
    [DllImport("user32.dll")] private static extern bool IsWindow(nint window);
    [DllImport("user32.dll")] private static extern bool GetWindowRect(nint window, out Bounds bounds);
    [DllImport("user32.dll")] private static extern nint MonitorFromWindow(nint window, uint flags);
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

    /// <summary>区分“确实已关闭或换了进程”和“暂时无法定位”，后者必须保留主窗锁。</summary>
    internal static bool Gone(nint window, int pid)
    {
        int current = ProcessId(window);
        return current == 0 ? !IsWindow(window) : current != pid;
    }

    // 虚拟桌面外的窗口可能仍带可见标志，必须同时检查合成器的隐藏标志。
    private static bool Visible(nint window) => IsWindowVisible(window) && !IsIconic(window) &&
        ReadFlag(window, Cloaked, out int hidden, sizeof(int)) == 0 && hidden == 0;

    /// <summary>每轮共享一份顶层窗口列表，保留文件面板和管理器设置窗的遮挡，排除自己的透明浮层。</summary>
    internal static Desktop Capture()
    {
        nint front = GetForegroundWindow();
        var windows = new List<WindowInfo>();
        bool complete = EnumWindows((window, _) =>
        {
            if (!Visible(window)) return true;
            int pid = ProcessId(window);
            nint style = GetStyle(window, ExtendedStyle);
            if (pid == 0 || (pid == Environment.ProcessId && (style & NoActivate) != 0)) return true;
            if (ReadBounds(window, FrameBounds, out var rect, Marshal.SizeOf<Bounds>()) != 0 ||
                rect.Width <= 0 || rect.Height <= 0) return true;
            nint display = MonitorFromWindow(window, 0);
            if (display == 0) return true;
            double scale = GetDpiForWindow(window) / 96.0;
            // 只在选择播放目标时限制尺寸。小对话框也能覆盖主窗，不能在遮挡计算前过滤掉。
            bool candidate = pid != Environment.ProcessId && GetWindow(window, Owner) == 0 &&
                (style & (ToolWindow | NoActivate | Topmost)) == 0 && scale > 0 &&
                rect.Width >= 300 * scale && rect.Height >= 180 * scale;
            windows.Add(new(window, pid, new(rect.Left, rect.Top, rect.Right, rect.Bottom, display), candidate));
            return true;
        }, 0);
        // 枚举中断时不能根据残缺列表认定某扇窗口是唯一主窗。
        return complete ? new Desktop(front, windows) : new Desktop(0, []);
    }

    /// <summary>背景阶段让鼠标穿透分层窗口。若系统拒绝设置，调用方直接关闭浮层。</summary>
    internal static bool Configure(nint overlay, bool clicksThrough)
    {
        var flags = GetStyle(overlay, ExtendedStyle) | ToolWindow | NoActivate;
        flags = clicksThrough ? flags | Transparent : flags & ~Transparent;
        return SetStyle(overlay, ExtendedStyle, flags) != 0 || Marshal.GetLastWin32Error() == 0;
    }

    /// <summary>把普通浮层插入主窗正上方，其他应用、文件面板仍在它上方，由系统按真实形状遮挡。</summary>
    internal static bool Align(nint overlay, nint target, int pid, WindowFrame frame, bool requireFocus)
    {
        if (ProcessId(target) != pid || !Visible(target) || (requireFocus && target != GetForegroundWindow()) ||
            (GetStyle(target, ExtendedStyle) & Topmost) != 0) return false;
        nint previous = GetWindow(target, Previous);
        bool aligned = previous == overlay;
        if (aligned && GetWindowRect(overlay, out var rect) && rect.Left == frame.Left && rect.Top == frame.Top &&
            rect.Right == frame.Right && rect.Bottom == frame.Bottom) return true;
        // HWND_TOP 仅用于普通层的顶端，不能把背景提升为跨应用置顶窗。仅移动时保持现有顺序。
        nint after = aligned || previous == 0 || (GetStyle(previous, ExtendedStyle) & Topmost) != 0 ? 0 : previous;
        if (!SetWindowPos(overlay, after, frame.Left, frame.Top, frame.Width, frame.Height,
                KeepFocus | KeepOwner | (aligned ? NoReorder : 0))) return false;
        return GetWindow(target, Previous) == overlay && ProcessId(target) == pid && Visible(target) &&
            (!requireFocus || target == GetForegroundWindow());
    }
}
