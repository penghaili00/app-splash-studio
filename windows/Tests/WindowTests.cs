using System;
using System.Collections.Generic;
using AppSplashStudio.Core;

/// <summary>模拟系统提供的窗口顺序和播放器回调，时间均为秒，无需真实桌面或视频文件。</summary>
internal static class WindowTests
{
    // 可让一次定位失败，或在销毁后补送旧回调，检查管理器不会误清新的播放器。
    private sealed class Layer(Action<IWindowLayer, string?> completed) : IWindowLayer
    {
        public bool Opening { get; set; }
        public double? Position { get; set; }
        public bool Visible, Closed, FailPlacement, Faded;
        public int Placements;
        public double Offset;
        public DisplayMode Mode;

        public bool Place(WindowFrame frame, bool requireFocus)
        {
            Placements++;
            return !FailPlacement;
        }

        public void Display(bool intro, double offset, DisplayMode mode)
        {
            Opening |= intro;
            Offset = offset;
            Mode = mode;
            Visible = mode != DisplayMode.Prepare;
        }

        public void Park(bool fade) { Visible = false; Faded |= fade; }
        public void Close() { Closed = true; Visible = false; }
        public void Finish(string? error) => completed(this, error);
    }

    internal static void Run(Action<bool, string> check, Rule tail)
    {
        var main = new WindowInfo(11, 5, new WindowFrame(-1600, 0, -10, 900, 1), true);
        var other = new WindowInfo(12, 6, new WindowFrame(0, 0, 1920, 1080, 2), true);
        var dialog = new WindowInfo(13, 5, new WindowFrame(-600, 60, 200, 800, 1), false);
        var sameScreen = new WindowInfo(14, 7, new WindowFrame(-1600, 910, -1000, 1020, 1), true);
        var active = new Desktop(11, [main, other]);
        var picker = new Desktop(13, [dialog, main, other]);
        var second = new Desktop(12, [other, main]);
        check(picker.Unique(main) && !picker.Front.Candidate, "文件面板不计作第二个候选主窗");
        check(!new Desktop(11, [main, other with { Pid = 5 }]).Unique(main), "首次发现同进程多窗时不猜主窗");
        check(second.CanPlay(main) && second.CanPlay(other), "两块屏幕的无遮挡主窗可同时播放");
        check(!new Desktop(14, [sameScreen, main]).CanPlay(main), "同屏切走即使无遮挡也要定格");
        check(!new Desktop(12, [other, dialog, main]).CanPlay(main), "副屏被第三扇窗部分遮挡应定格");
        check(new Desktop(12, [other, main, dialog]).CanPlay(main), "主窗后方的窗口不参与遮挡");
        check(!new Desktop(0, [main]).CanPlay(main), "前台暂时未知不恢复播放");
        check(new Desktop(12, [other, main with { Frame = main.Frame with { Right = 0 } }])
            .CanPlay(main with { Frame = main.Frame with { Right = 0 } }), "负坐标屏幕紧贴主屏时不产生遮挡");

        var pin = new Session(false, 0);
        check(second.Select(5, pin, true, 0) == 11 && pin.Pinned == 11, "管理器后启动也能锁定副屏唯一主窗");
        check(picker.Select(5, pin, true, 11) == 11 && picker.Select(5, pin, false, 11) == 11,
            "文件面板不论主窗模式都不接管");
        var viewer = new Desktop(12, [other with { Pid = 5 }, main]);
        check(viewer.Select(5, pin, true, 11) == 11 && viewer.Select(5, pin, false, 11) == 12,
            "独立查看器只有关闭主窗锁定后才允许接管");
        pin.Destroyed(12);
        check(!pin.Accepts(12, true, true), "隐藏主窗或销毁其他窗不能解除锁定");
        pin.Destroyed(11);
        check(!pin.Accepts(12, true, false) && pin.Accepts(12, true, true), "旧窗确认销毁后新窗仍须唯一");

        var layers = new List<Layer>();
        var errors = new List<string>();
        IWindowLayer Make(Action<IWindowLayer, string?> done)
        {
            var item = new Layer(done);
            layers.Add(item);
            return item;
        }
        var session = new Session(false, 0);
        using var track = new WindowPlayback(11, tail, session, Make, errors.Add);
        track.Update(active, 0);
        var first = layers[0];
        check(first.Visible && first.Mode == DisplayMode.Play, "首次挂载完整背景");
        first.FailPlacement = true;
        track.Update(active, 0.1);
        check(!first.Visible, "定位失败首先撤层");
        track.Update(active, 0.101);
        check(first.Placements == 2, "定位失败有退避，不在同一帧重试");
        first.FailPlacement = false;
        track.Update(active, 0.3);
        check(first.Visible && layers.Count == 1, "无需切到其他窗口即可自行恢复");
        track.Update(picker, 0.4);
        check(first.Visible && first.Mode == DisplayMode.Freeze, "文件面板置前保留主窗画面");
        track.Update(second, 0.5);
        check(first.Visible && first.Mode == DisplayMode.Play, "焦点跨屏继续使用原播放器");

        var hidden = new Desktop(12, [other]);
        track.Minimize(true, 1);
        track.Update(active, 1.01);
        check(!first.Visible && first.Faded, "最小化开始通知先于实际状态也要及时淡出");
        track.Update(hidden, 1.2);
        track.Minimize(false, 1.5);
        track.Update(hidden, 1.501);
        check(track.NextCheck < 1.54, "系统还原通知早于窗口可见时须主动复查，不能等到空闲轮询");
        track.Update(active, 1.51);
        check(!first.Visible && first.Mode == DisplayMode.Prepare, "还原中途不显示浮层");
        track.Update(active, 1.6);
        check(first.Visible && layers.Count == 1, "快速还原复用原播放器");
        first.Position = 7.1;
        track.Update(hidden, 2);
        track.Update(hidden, 3.99);
        check(!first.Closed, "不足两秒只暂停");
        track.Update(hidden, 4);
        check(first.Closed, "超过两秒释放播放器");
        track.Update(active, 4.1);
        var restored = layers[1];
        check(!restored.Visible && restored.Offset == 7.1, "长时间收起后预热时使用保存的进度");
        var resized = new Desktop(11, [main with { Frame = other.Frame }]);
        track.Update(resized, 4.13);
        track.Update(resized, 4.15);
        check(!restored.Visible, "还原过程中位置变化需要重新等待稳定");
        track.Update(resized, 4.22);
        first.Finish("已过期");
        check(restored.Visible && !restored.Closed && errors.Count == 0, "迟到的旧回调不能关闭新播放器");
        restored.Position = 7.6;
        track.Suspend();
        check(restored.Closed, "全部暂停时立即释放解码器");
        track.Update(active, 4.5);
        restored = layers[^1];
        check(restored.Visible && restored.Offset == 7.6, "全部继续从同一播放位置恢复");
        restored.Finish("文件损坏");
        track.Update(active, 5);
        track.Update(active, 8);
        check(layers.Count == 3 && errors.Count == 1, "媒体错误只提示一次，不循环加载坏文件");

        var startup = new Session(true, 10);
        using var opening = new WindowPlayback(11, tail with { Intro = tail.Intro with { Enabled = true } },
            startup, Make, errors.Add);
        opening.Update(second, 10);
        check(!layers[^1].Opening, "副屏只能自动挂载背景");
        opening.Update(active, 10.1);
        var intro = layers[^1];
        check(intro.Opening && !startup.Claim(10.2), "首次置前才消费一次开场");
        opening.Update(picker, 10.3);
        check(intro.Closed && !layers[^1].Opening && layers[^1].Visible, "失焦立即撤掉可点击的开场，文件面板下只保留背景");
        var introOnly = new Session(true, 12);
        using var single = new WindowPlayback(11, tail with { Mode = "video", Intro = tail.Intro with { Enabled = true } },
            introOnly, Make, errors.Add);
        single.Update(active, 12);
        int count = layers.Count;
        layers[^1].Finish(null);
        single.Update(active, 13);
        check(layers.Count == count, "仅开场正常完成不误重试");
        introOnly.Replay(14);
        single.Update(active, 14);
        check(layers.Count == count + 1 && layers[^1].Opening, "显式重播允许重新开启一次");
        check(tail.ResumeAt(8, 7.1) == 7.1 && tail.ResumeAt(8, 1) == 6 && tail.ResumeAt(8, 8) == 6,
            "末段只从有效区间恢复，片尾回绕");
        var still = tail with { Mode = "still" };
        check(still.ResumeAt(8, 7.98) == still.StartAt(8), "定格不沿用普通视频进度");
        check((tail with { Mode = "video" }).ResumeAt(8, 3.2) == 3.2, "完整视频从有效位置续播");

        // 最小化被系统取消时没有配对的还原事件，不能无限等待。
        using var cancelled = new WindowPlayback(11, tail, new Session(false, 0), Make, errors.Add);
        cancelled.Update(active, 20);
        cancelled.Minimize(true, 20.1);
        cancelled.Update(active, 20.5);
        cancelled.Update(active, 20.6);
        check(layers[^1].Visible && !layers[^1].Closed, "取消最小化后可自行恢复");
    }
}
