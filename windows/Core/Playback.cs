using System;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace AppSplashStudio.Core;

/// <summary>从双端共用的内嵌资源读取提示、时间（秒）和不透明度（百分数）。</summary>
internal sealed record PlaybackPolicy(
    string MainWindowHelp, string EnabledHelp, string LoginHelp,
    int[] Limits, int DefaultLimit, double BackgroundDefault, double BackgroundMax,
    double TailMin, double TailMax, double TailDefault, string[] AllowIntroFallback,
    double ColdSeconds, double ReplaySeconds, double FirstFrameSeconds,
    double AutoFade, double SkipFade, double BackgroundFade)
{
    public static PlaybackPolicy Shared { get; } = Read();

    // 规则跟随程序分发，用户配置不能覆盖资源或放宽限制。
    private static PlaybackPolicy Read()
    {
        using var input = Assembly.GetExecutingAssembly().GetManifestResourceStream("Playback.json")
            ?? throw new InvalidDataException("缺少双端播放规则");
        return JsonSerializer.Deserialize<PlaybackPolicy>(input, JsonSerializerOptions.Web)
            ?? throw new InvalidDataException("播放规则格式不正确");
    }
}

/// <summary>每段仅保存本地引用。禁用或透明度为零时不启动播放器。</summary>
internal sealed record Segment(string? Path, bool Enabled, double Opacity)
{
    [JsonIgnore] public bool Playable => Enabled && Opacity > 0 && Rule.LocalFile(Path, ".mp4");
}

/// <summary>每个程序独立保存。界面编辑新副本，保存成功后再交给窗口观察器。</summary>
internal sealed record Rule(string Executable)
{
    private static PlaybackPolicy Policy => PlaybackPolicy.Shared;
    public bool Enabled { get; init; }
    public bool MainWindowOnly { get; init; } = true;
    public Segment Intro { get; init; } = new(null, true, 100);
    public Segment Background { get; init; } = new(null, true, Policy.BackgroundDefault);
    public string Mode { get; init; } = "video";
    public string Framing { get; init; } = "cover";
    public int Limit { get; init; } = Policy.DefaultLimit;
    public double TailSeconds { get; init; } = Policy.TailDefault;
    [JsonIgnore] public string Name => Path.GetFileNameWithoutExtension(Executable);

    // 背景只继承开场的文件路径，开关与透明度仍独立。
    [JsonIgnore] public Segment ResolvedBackground =>
        Background.Path == null && Policy.AllowIntroFallback.Contains(Mode)
            ? Background with { Path = Intro.Path } : Background;
    [JsonIgnore] public bool Playable => Enabled && (Intro.Playable || ResolvedBackground.Playable);

    // 只接受本地盘符绝对路径，防止配置指向网址、UNC 共享或替代数据流。
    public static bool LocalFile(string? path, string extension) =>
        path is { Length: > 3 } && char.IsAsciiLetter(path[0]) && path[1] == ':' && path[2] == '\\'
        && path.IndexOf(':', 2) < 0 && path.EndsWith(extension, StringComparison.OrdinalIgnoreCase);

    // 使用系统返回的实际可执行文件完整路径，避免同名应用串用绑定。
    public bool Matches(string path) => string.Equals(Executable, path, StringComparison.OrdinalIgnoreCase);

    // 对旧配置和手动输入做边界校正。找不到文件时保留引用，便于重新选择。
    public Rule Normalize()
    {
        if (!LocalFile(Executable, ".exe") || Intro == null || Background == null ||
            (Intro.Path != null && !LocalFile(Intro.Path, ".mp4")) ||
            (Background.Path != null && !LocalFile(Background.Path, ".mp4")))
            throw new InvalidDataException("请使用本地 EXE 和 MP4 文件。");
        var result = this with
        {
            Mode = Mode is "tail" or "still" ? Mode : "video",
            Framing = Framing is "fit" or "stretch" ? Framing : "cover",
            Limit = Policy.Limits.Contains(Limit) ? Limit : Policy.DefaultLimit,
            TailSeconds = Math.Clamp(TailSeconds, Policy.TailMin, Policy.TailMax),
            Intro = Intro with { Opacity = Math.Clamp(Intro.Opacity, 0, 100) },
            Background = Background with { Opacity = Math.Clamp(Background.Opacity, 0, Policy.BackgroundMax) }
        };
        return result with { Enabled = result.Playable };
    }

    // 定格时略早于文件尾部定位，防止解码器直接发送播放结束；短片不产生负位置。
    public double StartAt(double duration) => Mode switch
    {
        "still" => Math.Max(0, duration - 0.05),
        "tail" => Math.Max(0, duration - TailSeconds),
        _ => 0
    };

    // 偏移和时长均为秒。片尾定格始终重新定位，末段循环不能跳到所选区间之前。
    public double ResumeAt(double duration, double offset)
    {
        double first = StartAt(duration);
        return Mode != "still" && offset >= first && offset < duration ? offset : first;
    }
}

/// <summary>一个进程实例的一次性开场和主窗口。时间为单调时钟秒数。</summary>
internal sealed class Session(bool isNew, double started)
{
    private double? deadline = isNew ? started + PlaybackPolicy.Shared.ColdSeconds : null;
    private nint pinned;
    public bool NeedsPin => pinned == 0;
    public nint Pinned => pinned;

    // 只有确认窗口已销毁或换了进程才解锁。最小化、隐藏和切换虚拟桌面都保留原锁。
    public void Destroyed(nint handle)
    {
        if (handle == pinned) pinned = 0;
    }

    // 重播需要用户主动请求，超时或消费后不再拦截窗口。
    public void Replay(double now) => deadline = now + PlaybackPolicy.Shared.ReplaySeconds;
    // 预热和定位失败时先不消费。浮层确实贴到前台主窗后才调用 Claim。
    public bool Pending(double now) => now <= deadline;
    public bool Claim(double now)
    {
        bool pending = Pending(now);
        deadline = null;
        return pending;
    }

    // 首次多窗时不猜主窗。已经锁定后，主窗隐藏也不允许查看器接管。
    public bool Accepts(nint handle, bool mainOnly, bool unique)
    {
        if (handle == 0) return false;
        if (!mainOnly) return true;
        if (pinned == 0 && unique) pinned = handle;
        return pinned == handle;
    }
}
