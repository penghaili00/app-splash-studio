using System;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using AppSplashStudio.Core;

namespace AppSplashStudio;

/// <summary>外置的无边框窗口。只在开场已就绪时接收跳过点击，其余时间始终穿透。</summary>
internal sealed class Overlay : Window
{
    private readonly nint target;
    private readonly Movie movie;
    private readonly Action<string?> report;
    private nint handle;
    private bool closed;
    private NativeWindows.Bounds previous;

    public Overlay(nint target, Rule rule, Action<string?> report)
    {
        this.target = target;
        this.report = report;
        ShowActivated = false;
        ShowInTaskbar = false;
        WindowStyle = WindowStyle.None;
        ResizeMode = ResizeMode.NoResize;
        AllowsTransparency = true;
        Background = Brushes.Transparent;
        Focusable = false;
        Width = Height = 1;
        var surface = new Grid { ClipToBounds = true, Background = Brushes.Transparent };
        Content = surface;
        movie = new Movie(surface, rule, ChangePhase, Finish);
        MouseLeftButtonUp += SkipIntro;
        Closed += (_, _) => { closed = true; movie.Dispose(); };
    }

    // 创建句柄时拦截鼠标激活，避免点击开场把用户从目标程序切走。
    public void Present(NativeWindows.Bounds frame, bool intro)
    {
        handle = new WindowInteropHelper(this).EnsureHandle();
        HwndSource.FromHwnd(handle).AddHook(KeepFocus);
        if (!NativeWindows.Configure(handle, true)) { Finish("无法开启鼠标穿透。"); return; }
        Show();
        if (Follow(frame)) movie.Start(intro, true);
    }

    private static nint KeepFocus(nint window, int message, nint wParam, nint lParam, ref bool handled)
    {
        const int mouseActivate = 0x0021, doNotActivate = 3;
        if (message != mouseActivate) return 0;
        handled = true;
        return doNotActivate;
    }

    // 系统拒绝坐标或焦点已经切换时先撤层，下一轮观察再判断新目标。
    public bool Follow(NativeWindows.Bounds frame)
    {
        if (closed) return false;
        if (!NativeWindows.Align(handle, target, frame, !frame.Equals(previous)))
        {
            Finish(null);
            return false;
        }
        previous = frame;
        return true;
    }

    private void SkipIntro(object sender, MouseButtonEventArgs e)
    {
        e.Handled = true;
        movie.Skip();
    }

    private void ChangePhase(bool intro)
    {
        if (!closed && !NativeWindows.Configure(handle, !intro)) Finish("无法设置鼠标穿透。");
    }

    private void Finish(string? error)
    {
        if (closed) return;
        Close();
        report(error);
    }
}
