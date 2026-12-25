using System;
using System.ComponentModel;
using System.IO;
using System.Linq;
using System.Security;
using System.Windows;
using System.Windows.Controls;
using AppSplashStudio.Core;
using Microsoft.Win32;
using Forms = System.Windows.Forms;

namespace AppSplashStudio;

/// <summary>设置页管理一条可取消的草稿。只有保存后才把新配置交给窗口观察器。</summary>
public partial class MainWindow : Window
{
    private static PlaybackPolicy Policy => PlaybackPolicy.Shared;
    private readonly SettingsStore store;
    private readonly WindowWatcher watcher;
    private readonly Forms.NotifyIcon tray;
    private readonly Forms.ToolStripItem pauseMenu;
    private Settings saved;
    private Rule? original;
    private string? introPath, backgroundPath;
    private bool loading = true, exiting;
    private Movie? preview;

    internal MainWindow(SettingsStore store, Settings settings)
    {
        this.store = store;
        saved = settings;
        InitializeComponent();
        watcher = new WindowWatcher(Report);
        Login.ToolTip = Policy.LoginHelp;
        OnlyMain.ToolTip = Policy.MainWindowHelp;
        Enabled.ToolTip = Policy.EnabledHelp;
        Limit.ItemsSource = Policy.Limits;
        Tail.Minimum = Policy.TailMin;
        Tail.Maximum = Policy.TailMax;
        BackgroundOpacity.Maximum = Policy.BackgroundMax;
        try { Login.IsChecked = LoginItem.Enabled; }
        catch (Exception e) when (e is IOException or SecurityException or UnauthorizedAccessException)
        { Login.IsEnabled = false; }

        // 登录启动时不弹出主窗口，可从托盘或重复打开程序进入设置。
        var menu = new Forms.ContextMenuStrip();
        menu.Items.Add("打开设置", null, (_, _) => ShowSettings());
        pauseMenu = menu.Items.Add("全部暂停", null, (_, _) => ToggleAll());
        menu.Items.Add("退出", null, (_, _) => RequestExit());
        tray = new Forms.NotifyIcon
        {
            Icon = System.Drawing.Icon.ExtractAssociatedIcon(Environment.ProcessPath!) ?? System.Drawing.SystemIcons.Application,
            Text = "App Splash Studio", ContextMenuStrip = menu, Visible = true
        };
        tray.DoubleClick += (_, _) => ShowSettings();
        Closed += (_, _) =>
        {
            StopPreview();
            watcher.Dispose();
            tray.Visible = false;
            menu.Dispose();
            tray.Dispose();
        };
        ApplySaved();
        Display(saved.Rules.FirstOrDefault());
    }

    internal void ShowSettings()
    {
        Show();
        if (WindowState == WindowState.Minimized) WindowState = WindowState.Normal;
        Activate();
    }

    private void Report(string message) => Status.Text = message;

    // 未保存的新绑定仅临时列在侧栏，取消后不会写入文件。
    private void Display(Rule? rule)
    {
        StopPreview();
        loading = true;
        original = rule;
        Apps.ItemsSource = rule != null && !saved.Rules.Contains(rule) ? saved.Rules.Append(rule).ToArray() : saved.Rules;
        Apps.SelectedItem = rule;
        Empty.Visibility = rule == null ? Visibility.Visible : Visibility.Collapsed;
        Actions.Visibility = Editor.Visibility = rule == null ? Visibility.Collapsed : Visibility.Visible;
        if (rule != null)
        {
            TitleText.Text = rule.Name;
            TitleText.ToolTip = rule.Executable;
            OnlyMain.IsChecked = rule.MainWindowOnly;
            Enabled.IsChecked = rule.Enabled;
            IntroOn.IsChecked = rule.Intro.Enabled;
            BackgroundOn.IsChecked = rule.Background.Enabled;
            introPath = rule.Intro.Path;
            backgroundPath = rule.Background.Path;
            IntroOpacity.Value = rule.Intro.Opacity;
            BackgroundOpacity.Value = rule.Background.Opacity;
            Mode.SelectedValue = rule.Mode;
            Tail.Value = rule.TailSeconds;
            Framing.SelectedValue = rule.Framing;
            Limit.SelectedItem = rule.Limit;
            UpdateLabels();
        }
        loading = false;
        Report(saved.Paused ? "所有动画已暂停" : rule == null ? "仅在本机保存设置" :
            saved.Rules.Contains(rule) ? "已保存 · 更改后请保存设置" : "新绑定 · 尚未保存");
    }

    private Rule Draft() => original! with
    {
        Enabled = Enabled.IsChecked == true,
        MainWindowOnly = OnlyMain.IsChecked == true,
        Intro = new Segment(introPath, IntroOn.IsChecked == true, IntroOpacity.Value),
        Background = new Segment(backgroundPath, BackgroundOn.IsChecked == true, BackgroundOpacity.Value),
        Mode = (string)Mode.SelectedValue,
        Framing = (string)Framing.SelectedValue,
        Limit = (int)Limit.SelectedItem,
        TailSeconds = Tail.Value
    };

    // 切换目标或退出前保护未保存的编辑；取消会回到原来那一行。
    private bool Dirty => original != null && (!saved.Rules.Contains(original) || Draft() != original);
    private bool Confirm(string question) =>
        MessageBox.Show(this, question, "App Splash Studio", MessageBoxButton.YesNo,
            MessageBoxImage.Question, MessageBoxResult.No) == MessageBoxResult.Yes;
    private bool CanLeave() => !Dirty || Confirm("当前设置尚未保存，放弃更改吗？");

    private void SelectApp(object sender, SelectionChangedEventArgs e)
    {
        if (loading || Apps.SelectedItem is not Rule rule || rule == original) return;
        if (CanLeave()) Display(rule);
        else Apps.SelectedItem = original;
    }

    private void Add(object sender, RoutedEventArgs e)
    {
        var picker = new OpenFileDialog { Title = "选择显示主窗口的程序", Filter = "应用程序 (*.exe)|*.exe" };
        if (picker.ShowDialog(this) != true) return;
        if (!Rule.LocalFile(picker.FileName, ".exe") || string.Equals(picker.FileName,
            Environment.ProcessPath, StringComparison.OrdinalIgnoreCase))
        { Report("请选择本地其他应用的 EXE 文件。"); return; }
        if (original?.Matches(picker.FileName) == true || !CanLeave()) return;
        Display(saved.Rules.FirstOrDefault(rule => rule.Matches(picker.FileName)) ?? new Rule(picker.FileName));
    }

    private void ChooseClip(object sender, RoutedEventArgs e)
    {
        var picker = new OpenFileDialog { Title = "选择本地视频", Filter = "MP4 视频 (*.mp4)|*.mp4" };
        if (picker.ShowDialog(this) != true) return;
        if (!Rule.LocalFile(picker.FileName, ".mp4")) { Report("请选择本地盘符下的 MP4 视频。"); return; }
        if (introPath == null && backgroundPath == null) Enabled.IsChecked = true;
        bool intro = (string)((Button)sender).Tag == "intro";
        if (intro) { IntroOn.IsChecked = true; introPath = picker.FileName; }
        else { BackgroundOn.IsChecked = true; backgroundPath = picker.FileName; }
        StopPreview();
        UpdateLabels();
        Report("更改尚未保存");
    }

    private void ClearClip(object sender, RoutedEventArgs e)
    {
        if ((string)((Button)sender).Tag == "intro") introPath = null;
        else backgroundPath = null;
        StopPreview();
        UpdateLabels();
        Report("已清除引用，保存后生效");
    }

    // 只刷新展示值，不播放素材或写入配置。
    private void RefreshMode(object sender, SelectionChangedEventArgs e)
    {
        if (!loading) UpdateLabels();
    }

    private void UpdateLabels(object sender, RoutedPropertyChangedEventArgs<double> e)
    {
        if (!loading) UpdateLabels();
    }

    private void UpdateLabels()
    {
        string mode = (string)Mode.SelectedValue;
        IntroName.Text = Path.GetFileName(introPath) ?? "选择开场 MP4";
        BackgroundName.Text = Path.GetFileName(backgroundPath) ??
            (introPath != null && Policy.AllowIntroFallback.Contains(mode) ? "使用开场原片" : "选择背景 MP4");
        IntroName.ToolTip = introPath;
        BackgroundName.ToolTip = backgroundPath;
        IntroPercent.Text = $"{IntroOpacity.Value:0}%";
        BackgroundPercent.Text = $"{BackgroundOpacity.Value:0}%";
        Tail.Visibility = mode == "tail" ? Visibility.Visible : Visibility.Collapsed;
        ModeDescription.Text = mode switch
        {
            "tail" => $"循环最后 {Tail.Value:0.#} 秒",
            "still" => "静止显示片尾画面，可留空背景并使用开场原片",
            _ => "从头到尾重复播放所选的背景视频"
        };
    }

    // 先落盘再切换观察器，写入失败时画面和已保存副本保持不变。
    private bool Persist(Settings next)
    {
        try { saved = store.Save(next); }
        catch (Exception e) when (e is IOException or InvalidDataException or UnauthorizedAccessException)
        { Report($"保存失败，原设置已保留。{e.Message}"); return false; }
        ApplySaved();
        return true;
    }

    private void ApplySaved()
    {
        watcher.Apply(saved);
        GlobalPause.Content = pauseMenu.Text = saved.Paused ? "全部继续" : "全部暂停";
    }

    private void Save(object sender, RoutedEventArgs e)
    {
        var draft = Draft();
        if (draft.Enabled && !draft.Playable) { Report("请启用至少一段视频，并调高不透明度。"); return; }
        var rules = saved.Rules.ToList();
        int index = rules.FindIndex(rule => rule.Matches(draft.Executable));
        if (index == -1) { index = rules.Count; rules.Add(draft); }
        else rules[index] = draft;
        if (Persist(saved with { Rules = rules.ToArray() })) Display(saved.Rules[index]);
    }

    private void Revert(object sender, RoutedEventArgs e) =>
        Display(saved.Rules.FirstOrDefault(rule => rule == original) ?? saved.Rules.FirstOrDefault());

    private void Remove(object sender, RoutedEventArgs e)
    {
        if (original == null || !Confirm($"移除 {original.Name} 的绑定？原程序和视频文件都会保留。")) return;
        if (!saved.Rules.Contains(original) ||
            Persist(saved with { Rules = saved.Rules.Where(rule => rule != original).ToArray() }))
            Display(saved.Rules.FirstOrDefault());
    }

    // 预览读取草稿，保留开关和画面设置，但无需先启用真实绑定。
    private void Play(object sender, RoutedEventArgs e)
    {
        StopPreview();
        var rule = Draft();
        var mode = (string)((Button)sender).Tag;
        bool intro = mode != "background" && rule.Intro.Playable;
        bool background = mode != "intro" && rule.ResolvedBackground.Playable;
        if (!intro && !background) { Report("请先选择并开启要预览的视频。"); return; }
        preview = new Movie(Surface, rule, _ => { }, error =>
        {
            StopPreview();
            Report(error ?? "预览结束");
        });
        Report("正在预览 · 不影响实际绑定");
        preview.Start(intro, background);
    }

    private void PausePreview(object sender, RoutedEventArgs e)
    {
        preview?.TogglePause();
        PauseButton.Content = preview?.Paused == true ? "继续" : "暂停";
    }

    private void Stop(object sender, RoutedEventArgs e)
    {
        StopPreview();
        Report("预览已停止");
    }

    private void StopPreview()
    {
        preview?.Dispose();
        preview = null;
        PauseButton.Content = "暂停";
    }

    private void Replay(object sender, RoutedEventArgs e)
    {
        if (Dirty) { Report("请先保存当前设置。"); return; }
        Report(original != null && watcher.Replay(original) ?
            $"请在 {Policy.ReplaySeconds:0} 秒内切回目标应用。" : "请确认应用已运行、开场已开启且未全部暂停。");
    }

    private void PauseAll(object sender, RoutedEventArgs e) => ToggleAll();
    private void ToggleAll()
    {
        if (Persist(saved with { Paused = !saved.Paused })) Report(saved.Paused ? "所有动画已暂停" : "已恢复窗口跟随");
    }

    private void ChangeLogin(object sender, RoutedEventArgs e)
    {
        bool requested = Login.IsChecked == true;
        try
        {
            LoginItem.Set(requested);
            Report(requested ? "登录时自动启动管理器" : "已取消登录启动");
        }
        catch (Exception error) when (error is IOException or SecurityException or UnauthorizedAccessException or InvalidOperationException)
        {
            Login.IsChecked = !requested;
            Report($"无法更改登录项。{error.Message}");
        }
    }

    // 点关闭隐藏到托盘，保留未保存草稿；明确退出时才销毁观察器。
    private void ClosingSettings(object? sender, CancelEventArgs e)
    {
        if (exiting) return;
        e.Cancel = true;
        StopPreview();
        Hide();
    }

    private void Exit(object sender, RoutedEventArgs e) => RequestExit();
    private void RequestExit()
    {
        if (Dirty) ShowSettings();
        if (!CanLeave()) return;
        exiting = true;
        Application.Current.Shutdown();
    }
}
