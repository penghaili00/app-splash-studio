using System;
using System.IO;
using AppSplashStudio.Core;

// 人工时钟和虚构的路径仅用于规则验证，不探测本机进程，不创建真实绑定。
int passed = 0;
void Check(bool condition, string reason)
{
    if (!condition) throw new Exception(reason);
    passed++;
}

var policy = PlaybackPolicy.Shared;
Check(policy.MainWindowHelp.Contains("当前应用") && policy.MainWindowHelp.Contains("保存"), "主窗提示范围");
Check(policy.EnabledHelp.Contains("保留") && policy.EnabledHelp.Contains("当前应用"), "动画提示范围");
Check(policy.LoginHelp.Contains("立即") && policy.LoginHelp.Contains("管理器"), "登录提示范围");
var rule = new Rule(@"C:\Samples\Editor.exe")
{
    Enabled = true,
    Intro = new Segment(@"D:\Clips\Opening.mp4", true, 100)
};
Check(rule.Playable && !rule.ResolvedBackground.Playable, "完整视频必须独立选择背景");
var tail = rule with { Mode = "tail", Intro = rule.Intro with { Enabled = false } };
Check(tail.Playable && tail.ResolvedBackground.Opacity == 12, "末段可复用已关闭的开场原片");
Check(tail.StartAt(8) == 6 && tail.StartAt(1) == 0, "从素材结尾倒推并限制短片");
Check((tail with { Mode = "still" }).StartAt(8) is > 7.9 and < 8, "定格停在可解码区间");
var clipped = (tail with { Limit = 20, TailSeconds = 18, Background = new Segment(null, true, 90) }).Normalize();
Check(clipped.Limit == 5 && clipped.TailSeconds == 10 && clipped.Background.Opacity == 60, "设置越界收窄");
Check(!(tail with { Background = new Segment(null, true, 0) }).Normalize().Enabled, "零透明度不占用窗口");
Check(!rule.Matches(@"C:\Other\Editor.exe") && rule.Matches(@"c:\SAMPLES\Editor.exe"), "完整路径匹配");
Check(!Rule.LocalFile(@"\\server\share\app.exe", ".exe") && !Rule.LocalFile("https://example.org/a.mp4", ".mp4"), "拒绝远程路径");
Check(!Rule.LocalFile(@"C:\target.exe:stream.exe", ".exe"), "拒绝替代数据流");

var existing = new Session(false, 100);
Check(!existing.Claim(101), "管理器启动时已在运行的进程不播开场");
existing.Replay(110);
Check(existing.Claim(139) && !existing.Claim(140), "手动重播只消费一次");
var cold = new Session(true, 50);
Check(cold.Claim(65) && !cold.Claim(66), "冷启动期限边界");
Check(!new Session(true, 50).Claim(65.1), "启动超时不补播");
Check(!cold.Accepts(11, true, false), "首次多窗有歧义时等待");
Check(cold.Accepts(11, true, true) && !cold.Accepts(12, true, true), "文件查看器不抢占主窗口");
Check(cold.Accepts(11, true, false) && cold.Accepts(12, false, false), "返回主窗以及关闭锁定");
Check(!cold.Accepts(0, false, true), "无有效窗口不接管");

// 通过与桌面端相同的状态机，检查短暂失焦、跨屏、主窗重建及播放器回收。
WindowTests.Run(Check, tail);

var root = Directory.CreateTempSubdirectory("StudioTests-");
try
{
    var store = new SettingsStore(root.FullName);
    Check(store.Load().Rules.Length == 0, "首次启动为空");
    store.Save(new Settings([tail]));
    Check(store.Load().Rules[0] == tail, "完整保存配置并重读");
    store.Save(new Settings([rule]));
    Check(File.Exists(Path.Combine(root.FullName, "previous.json")), "更新前保留一份备份");
    File.WriteAllText(Path.Combine(root.FullName, "settings.json"), "{");
    try { store.Load(); throw new Exception("损坏的配置不得静默覆盖"); }
    catch (InvalidDataException) { passed++; }
}
finally { root.Delete(true); }
Console.WriteLine($"PASS · {passed} 项 Windows 规则断言");
