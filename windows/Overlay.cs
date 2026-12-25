using System;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Animation;
using AppSplashStudio.Core;

namespace AppSplashStudio;

/// <summary>外置的无边框窗口。只在开场已就绪时接收跳过点击，其余时间始终穿透。</summary>
internal sealed class Overlay : Window, IWindowLayer
{
    private readonly nint target;
    private readonly int pid;
    private readonly Movie movie;
    private readonly Grid surface;
    private readonly Action<IWindowLayer, string?> report;
    private nint handle;
    private bool closed, started, parked;
    private int transition;
    public bool Opening => movie.Opening;
    public double? Position => movie.Position;

    public Overlay(nint target, int pid, Rule rule, Action<IWindowLayer, string?> report)
    {
        this.target = target;
        this.pid = pid;
        this.report = report;
        ShowActivated = false;
        ShowInTaskbar = false;
        WindowStyle = WindowStyle.None;
        ResizeMode = ResizeMode.NoResize;
        AllowsTransparency = true;
        Background = Brushes.Transparent;
        Focusable = false;
        Width = Height = 1;
        // 首次显示及从隐藏状态恢复时先对齐窗口，避免画面在桌面原点或其他程序上方闪现。
        surface = new Grid { ClipToBounds = true, Background = Brushes.Transparent, Opacity = 0 };
        Content = surface;
        movie = new Movie(surface, rule, ChangePhase, Finish);
        MouseLeftButtonUp += SkipIntro;
        Closed += (_, _) => { closed = true; movie.Dispose(); };
    }

    // 只有定位成功才能启动解码。窗口顺序在采样后变化时返回 false，由观察器重试。
    public bool Place(WindowFrame frame, bool requireFocus)
    {
        if (closed) return false;
        if (handle == 0)
        {
            handle = new WindowInteropHelper(this).EnsureHandle();
            HwndSource.FromHwnd(handle).AddHook(KeepFocus);
            if (!NativeWindows.Configure(handle, true)) { Finish("无法开启鼠标穿透。"); return false; }
        }
        if (!IsVisible) Show();
        return NativeWindows.Align(handle, target, pid, frame, requireFocus);
    }

    private static nint KeepFocus(nint window, int message, nint wParam, nint lParam, ref bool handled)
    {
        const int mouseActivate = 0x0021, doNotActivate = 3;
        if (message != mouseActivate) return 0;
        handled = true;
        return doNotActivate;
    }

    // 短时间还原时复用解码器。长时间收起后的新实例在不可见状态下先定位到 offset 秒。
    public void Display(bool intro, double offset, DisplayMode mode)
    {
        bool prepare = mode == DisplayMode.Prepare;
        if (prepare || parked || !started)
        {
            ++transition;
            double prior = surface.Opacity;
            surface.BeginAnimation(OpacityProperty, null);
            surface.Opacity = prepare ? 0 : 1;
            if (!prepare && started && parked)
                surface.BeginAnimation(OpacityProperty, new DoubleAnimation(prior, 1,
                    TimeSpan.FromSeconds(PlaybackPolicy.Shared.BackgroundFade)) { FillBehavior = FillBehavior.Stop });
            parked = prepare;
        }
        if (!started)
        {
            started = true;
            movie.Start(intro, true, offset, mode != DisplayMode.Play);
        }
        else movie.SetPaused(mode != DisplayMode.Play);
    }

    // 始终先暂停并归还鼠标。只有最小化开始且原窗仍在屏上才淡出，切桌面和定位异常立即隐藏。
    public void Park(bool fade)
    {
        if (closed || !IsVisible) return;
        movie.SetPaused(true);
        if (Opening && !NativeWindows.Configure(handle, true)) { Finish("无法恢复鼠标穿透。"); return; }
        int token = ++transition;
        parked = true;
        double prior = surface.Opacity;
        surface.BeginAnimation(OpacityProperty, null);
        surface.Opacity = 0;
        if (!fade || prior <= 0) { Hide(); return; }
        var animation = new DoubleAnimation(prior, 0, TimeSpan.FromMilliseconds(28)) { FillBehavior = FillBehavior.Stop };
        // 快速反向还原会取消上一轮动画，旧完成通知不能再次隐藏已还原的窗口。
        animation.Completed += (_, _) => { if (!closed && token == transition) Hide(); };
        surface.BeginAnimation(OpacityProperty, animation);
    }

    private void SkipIntro(object sender, MouseButtonEventArgs e)
    {
        e.Handled = true;
        movie.Skip();
    }

    private void ChangePhase(bool intro)
    {
        // 视频就绪回调也要复核焦点，不能在文件面板已弹出时重新拦截点击。
        bool interactive = intro && target == NativeWindows.GetForegroundWindow();
        if (!closed && !NativeWindows.Configure(handle, !interactive)) Finish("无法设置鼠标穿透。");
    }

    private void Finish(string? error)
    {
        if (closed) return;
        // 当前观察器负责关窗和释放播放器，过期实例的回调将被忽略。
        report(this, error);
    }
}
