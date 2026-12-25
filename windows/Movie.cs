using System;
using System.Diagnostics;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Threading;
using AppSplashStudio.Core;

namespace AppSplashStudio;

/// <summary>预览与真实浮层共用静音播放流程。所有回调在界面线程上执行。</summary>
internal sealed class Movie : IDisposable
{
    private static PlaybackPolicy Policy => PlaybackPolicy.Shared;
    private readonly Grid host;
    private readonly Rule rule;
    private readonly Action<bool> introChanged;
    private readonly Action<string?> finished;
    private readonly DispatcherTimer timer = new() { Interval = TimeSpan.FromMilliseconds(33) };
    private readonly Stopwatch waiting = new();
    private MediaElement? current, fading;
    private bool intro, useBackground, disposed, ended;
    private double duration, lastPosition;
    private string? pendingError;
    public bool Paused { get; private set; }

    /// <summary>introChanged 在阶段切换时通知窗口更新穿透，finished 返回播放错误或正常结束。</summary>
    public Movie(Grid host, Rule rule, Action<bool> introChanged, Action<string?> finished)
    {
        this.host = host;
        this.rule = rule;
        this.introChanged = introChanged;
        this.finished = finished;
        timer.Tick += Tick;
    }

    // 预览可以独立选择开场、背景或完整流程，不改变绑定的总开关。
    public void Start(bool withIntro, bool withBackground)
    {
        useBackground = withBackground && rule.ResolvedBackground.Playable;
        if (withIntro && rule.Intro.Playable) Open(rule.Intro, true);
        else Next();
    }

    // 每次切段使用新的播放器，异步迟到的通知必须匹配当前实例。
    private void Open(Segment segment, bool isIntro)
    {
        intro = isIntro;
        duration = 0;
        lastPosition = -1;
        if (!File.Exists(segment.Path)) { Fail("找不到所选视频，请重新选择。"); return; }
        var video = new MediaElement
        {
            LoadedBehavior = MediaState.Manual, UnloadedBehavior = MediaState.Close,
            IsMuted = true, Volume = 0, ScrubbingEnabled = true, IsHitTestVisible = false,
            Stretch = rule.Framing switch
            {
                "fit" => Stretch.Uniform, "stretch" => Stretch.Fill, _ => Stretch.UniformToFill
            },
            Opacity = 0
        };
        current = video;
        host.Children.Insert(0, video);
        video.MediaOpened += Opened;
        video.MediaEnded += ReachedEnd;
        video.MediaFailed += Failed;
        try
        {
            waiting.Restart();
            timer.Start();
            video.Source = new Uri(segment.Path, UriKind.Absolute);
            video.Play();
        }
        catch (Exception error) when (error is ArgumentException or InvalidOperationException or UriFormatException)
        { Fail("无法打开视频，请检查文件和编码。"); }
    }

    // 得到真实时长后定位；定格以暂停和精确定位保留片尾附近的画面。
    private void Opened(object sender, RoutedEventArgs e)
    {
        if (sender != current || current == null) return;
        if (!current.NaturalDuration.HasTimeSpan || current.NaturalDuration.TimeSpan <= TimeSpan.Zero ||
            current.NaturalVideoWidth == 0)
        {
            Fail("视频没有可用的画面或时长。");
            return;
        }
        duration = current.NaturalDuration.TimeSpan.TotalSeconds;
        if (intro)
        {
            duration = Math.Min(duration, rule.Limit);
            current.Opacity = rule.Intro.Opacity / 100;
            introChanged(true);
        }
        else
        {
            if (rule.Mode == "still") { current.Pause(); timer.Stop(); }
            current.Position = TimeSpan.FromSeconds(rule.StartAt(duration));
            current.BeginAnimation(UIElement.OpacityProperty,
                Fade(0, rule.ResolvedBackground.Opacity / 100, Policy.BackgroundFade));
        }
        if (Paused) current?.Pause();
        waiting.Restart();
    }

    // 以视频进度而非墙上时间决定开场结束。解码超时则让出窗口，不让透明层挡住鼠标。
    private void Tick(object? sender, EventArgs e)
    {
        if (current == null || Paused) return;
        if (duration <= 0)
        {
            if (waiting.Elapsed.TotalSeconds > Policy.FirstFrameSeconds) Fail("视频打开超时。");
            return;
        }
        double position = current.Position.TotalSeconds;
        double fade = Math.Min(Policy.AutoFade, duration / 4);
        if (intro && position >= duration - fade) { EndIntro(fade); return; }
        if (Math.Abs(position - lastPosition) > 0.001)
        {
            lastPosition = position;
            waiting.Restart();
        }
        else if (waiting.Elapsed.TotalSeconds > 2) Fail("视频播放停滞。");
    }

    // 背景循环只复位播放位置，避免每轮重新打开解码器。
    private void ReachedEnd(object sender, RoutedEventArgs e)
    {
        if (sender != current || current == null) return;
        if (intro) { EndIntro(Policy.SkipFade); return; }
        if (rule.Mode == "still") return;
        current.Position = TimeSpan.FromSeconds(rule.StartAt(duration));
        if (!Paused) current.Play();
        waiting.Restart();
    }

    private void Failed(object? sender, ExceptionRoutedEventArgs e)
    {
        if (sender == current) Fail("无法解码视频，请尝试本地 H.264 MP4。");
    }

    // 打开失败后不反复重试，开场失败仍可进入独立背景。
    private void Fail(string message)
    {
        pendingError = message;
        bool tryBackground = intro;
        Release(current);
        current = null;
        if (tryBackground) Next();
        else Complete();
    }

    public void Skip()
    {
        if (intro && current != null && duration > 0) EndIntro(Policy.SkipFade);
    }

    private static DoubleAnimation Fade(double from, double to, double seconds) =>
        new(from, to, TimeSpan.FromSeconds(seconds)) { EasingFunction = new SineEase() };

    // 旧层淡出期间先准备新层，鼠标立即恢复穿透，不等待淡出动画完成。
    private void EndIntro(double seconds)
    {
        if (current == null) return;
        fading = current;
        current = null;
        var animation = Fade(fading.Opacity, 0, seconds);
        animation.Completed += (_, _) =>
        {
            if (disposed) return;
            Release(fading);
            fading = null;
            if (current == null) Complete();
        };
        fading.BeginAnimation(UIElement.OpacityProperty, animation);
        Next();
    }

    private void Next()
    {
        intro = false;
        introChanged(false);
        if (disposed) return;
        if (useBackground) Open(rule.ResolvedBackground, false);
        else if (fading == null) Complete();
    }

    // 暂停期间停止进度检查。已定格的背景始终保持静止。
    public void TogglePause()
    {
        if (current == null || duration <= 0 || (!intro && rule.Mode == "still")) return;
        Paused = !Paused;
        if (Paused) { current.Pause(); timer.Stop(); }
        else { waiting.Restart(); current.Play(); timer.Start(); }
    }

    private void Complete()
    {
        if (ended || disposed) return;
        ended = true;
        timer.Stop();
        finished(pendingError);
    }

    // 移除事件后再关闭解码器，防止迟到的结束通知触发下一轮播放。
    private void Release(MediaElement? video)
    {
        if (video == null) return;
        video.MediaOpened -= Opened;
        video.MediaEnded -= ReachedEnd;
        video.MediaFailed -= Failed;
        video.BeginAnimation(UIElement.OpacityProperty, null);
        video.Close();
        host.Children.Remove(video);
    }

    public void Dispose()
    {
        if (disposed) return;
        disposed = true;
        timer.Stop();
        timer.Tick -= Tick;
        Release(current);
        Release(fading);
        current = fading = null;
    }
}
