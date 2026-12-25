using System;
using System.IO;
using System.Linq;
using System.Text.Json;

namespace AppSplashStudio.Core;

/// <summary>版本号用于阻止旧版本误写未来格式。登录启动由系统单独管理。</summary>
internal sealed record Settings(Rule[] Rules, bool Paused = false, int Version = 1);

/// <summary>调用方提供当前用户的独立目录，测试传入一次性目录。</summary>
internal sealed class SettingsStore(string directory)
{
    private readonly string path = Path.Combine(directory, "settings.json");
    private static readonly JsonSerializerOptions Format = new() { WriteIndented = true };

    // 读取失败时阻止编辑，避免把空列表覆盖到原配置或备份。
    public Settings Load()
    {
        if (!File.Exists(path)) return new Settings([]);
        try
        {
            return Validate(JsonSerializer.Deserialize<Settings>(File.ReadAllBytes(path), Format));
        }
        catch (JsonException error)
        {
            throw new InvalidDataException("设置格式损坏，请检查 settings.json 或从 previous.json 恢复。", error);
        }
    }

    // 归一化后才允许进入运行时，重复路径会导致同一目标匹配多个浮层。
    private static Settings Validate(Settings? value)
    {
        if (value?.Version != 1 || value.Rules == null || value.Rules.Any(rule => rule == null))
            throw new InvalidDataException("设置版本或绑定列表无效。");
        var rules = value.Rules.Select(rule => rule.Normalize()).ToArray();
        if (rules.Select(rule => rule.Executable).Distinct(StringComparer.OrdinalIgnoreCase).Count() != rules.Length)
            throw new InvalidDataException("同一应用只能绑定一次。");
        return value with { Rules = rules };
    }

    // 在同一目录写完新文件后再替换，磁盘出错时原设置保持不变。
    public Settings Save(Settings value)
    {
        var next = Validate(value);
        Directory.CreateDirectory(directory);
        var temporary = Path.Combine(directory, $"{Guid.NewGuid():N}.tmp");
        try
        {
            File.WriteAllBytes(temporary, JsonSerializer.SerializeToUtf8Bytes(next, Format));
            if (File.Exists(path)) File.Replace(temporary, path, Path.Combine(directory, "previous.json"));
            else File.Move(temporary, path);
            return next;
        }
        finally { File.Delete(temporary); }
    }
}
