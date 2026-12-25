using System;
using System.IO;
using System.Linq;
using System.Threading;
using System.Windows;
using AppSplashStudio.Core;
using Microsoft.Win32;

namespace AppSplashStudio;

/// <summary>当前桌面会话只保留一个管理器，再次打开时唤回已有设置页。</summary>
public partial class App : Application
{
    private EventWaitHandle? signal;
    private RegisteredWaitHandle? listener;

    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);
        signal = new EventWaitHandle(false, EventResetMode.AutoReset, @"Local\AppSplashStudio.Show", out bool first);
        if (!first) { signal.Set(); Shutdown(); return; }
        var store = new SettingsStore(Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "App Splash Studio"));
        try
        {
            var window = new MainWindow(store, store.Load());
            MainWindow = window;
            listener = ThreadPool.RegisterWaitForSingleObject(signal,
                (_, _) => Dispatcher.InvokeAsync(window.ShowSettings), null, Timeout.Infinite, false);
            if (!e.Args.Contains("--login")) window.ShowSettings();
        }
        catch (Exception error) when (error is IOException or InvalidDataException or UnauthorizedAccessException)
        {
            MessageBox.Show($"无法打开设置，原文件保持不变。\n{error.Message}", "App Splash Studio");
            Shutdown(1);
        }
    }

    protected override void OnExit(ExitEventArgs e)
    {
        listener?.Unregister(null);
        signal?.Dispose();
        base.OnExit(e);
    }
}

/// <summary>仅操作当前用户的管理器登录项。绑定程序及系统其他启动项均不受影响。</summary>
internal static class LoginItem
{
    private const string Key = @"Software\Microsoft\Windows\CurrentVersion\Run";
    private const string Name = "App Splash Studio";

    public static bool Enabled
    {
        get
        {
            using var key = Registry.CurrentUser.OpenSubKey(Key);
            return key?.GetValue(Name) is string;
        }
    }

    // 直接注册用户当前打开的程序，显式登录启动仅驻留托盘。
    public static void Set(bool enabled)
    {
        using var key = Registry.CurrentUser.CreateSubKey(Key);
        if (!enabled) { key.DeleteValue(Name, false); return; }
        if (Environment.ProcessPath is not string path ||
            !string.Equals(Path.GetFileName(path), "AppSplashStudio.exe", StringComparison.OrdinalIgnoreCase))
            throw new InvalidOperationException("请从固定位置运行 AppSplashStudio.exe 后开启登录启动。");
        key.SetValue(Name, $"\"{path}\" --login");
    }
}
