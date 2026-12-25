import Foundation

/// 菜单控制的两种画面。背景同时包括完整视频、静态尾帧和末段循环。
enum Effect: String, Codable, CaseIterable {
    case intro, background
    var title: String { self == .intro ? "开场动画" : "背景" }
}

extension BindingRule {
    /// 背景可复用开场文件，但仍用自己的开关和不透明度。
    func segment(_ effect: Effect) -> Segment { effect == .intro ? intro : background }

    /// 主开关关闭后保留各段选择。两段都已关闭时允许从菜单直接恢复任一可用段。
    func canToggle(_ effect: Effect) -> Bool {
        let part = segment(effect)
        return part.file != nil && part.opacity > 0 && (enabled || (!intro.playable && !background.playable))
    }
}

/// 版本化的全局设置。临时暂停、窗口编号、进程号等状态不落盘。
struct Preferences: Codable, Equatable {
    var version = 1
    var paused = false
    var rules: [BindingRule] = []
    /// 旧版配置没有此字段，缺省表示两类画面都遵循各应用的选择。
    private(set) var disabledEffects: Set<Effect>?

    func allows(_ effect: Effect) -> Bool { disabledEffects?.contains(effect) != true }

    /// 只修改全局限制，保留已关闭的单应用效果，包括以后新加的绑定。
    mutating func toggleGlobal(_ effect: Effect) {
        var disabled = disabledEffects ?? []
        if !disabled.insert(effect).inserted { disabled.remove(effect) }
        disabledEffects = disabled.isEmpty ? nil : disabled
    }

    /// 给运行时传副本。编辑器和预览始终使用原始绑定，不把临时屏蔽写回素材设置。
    func effective(_ row: BindingRule) -> BindingRule {
        var result = row
        if !allows(.intro) { result.intro.enabled = false }
        if !allows(.background) { result.loop.enabled = false }
        return result
    }

    /// 只改变指定应用的一段。最后一段关闭后与设置页保持一致，再次开启时只启用该段。
    mutating func toggleEffect(_ effect: Effect, for id: UUID) -> Bool {
        guard let index = rules.firstIndex(where: { $0.id == id }), rules[index].canToggle(effect) else { return false }
        var row = rules[index]
        switch effect {
        case .intro: row.intro.enabled.toggle()
        case .background: row.loop.enabled.toggle()
        }
        row.enabled = row.intro.playable || row.background.playable
        rules[index] = row
        return true
    }
}

/// 禁止覆盖未来版本或无法恢复的损坏文件。
enum PreferencesError: Error { case newerVersion, unreadable }

/// 只管理本应用的两个固定文件，绝不沿配置内的引用改动原应用或媒体。
final class PreferencesStore {
    let directory: URL
    var file: URL { directory.appendingPathComponent("settings.json") }
    private var backup: URL { directory.appendingPathComponent("previous.json") }
    private(set) var recovered = false

    /// 常规运行使用独立支持目录，测试注入临时位置。
    init(directory: URL) { self.directory = directory }

    /// 先检查版本，再解码字段，避免新格式被误当成文件损坏而回滚。
    private func decode(_ data: Data) throws -> Preferences {
        struct Header: Decodable { let version: Int }
        let decoder = JSONDecoder()
        guard try decoder.decode(Header.self, from: data).version == 1 else { throw PreferencesError.newerVersion }
        var result = try decoder.decode(Preferences.self, from: data)
        guard Set(result.rules.map(\.id)).count == result.rules.count,
              Set(result.rules.map(\.app.path)).count == result.rules.count else { throw PreferencesError.unreadable }
        for i in result.rules.indices { result.rules[i].sanitize() }
        return result
    }

    /// 当前文件缺失或损坏时保留原件，尝试读取上一次有效保存结果。
    func read() throws -> Preferences {
        let fm = FileManager.default
        if !fm.fileExists(atPath: file.path) && !fm.fileExists(atPath: backup.path) { return Preferences() }
        do {
            return try decode(Data(contentsOf: file))
        } catch PreferencesError.newerVersion {
            throw PreferencesError.newerVersion
        } catch {
            guard let old = try? decode(Data(contentsOf: backup)) else { throw PreferencesError.unreadable }
            recovered = true
            return old
        }
    }

    /// 单实例串行保存。先备份可解码的旧文件，再同目录原子替换主文件。
    func write(_ prefs: Preferences) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        let data = try JSONEncoder().encode(prefs)
        _ = try decode(data)
        if fm.fileExists(atPath: file.path) {
            let current = try Data(contentsOf: file)
            do {
                _ = try decode(current)
                try current.write(to: backup, options: .atomic)
            } catch PreferencesError.newerVersion {
                throw PreferencesError.newerVersion
            } catch {
                if !recovered { throw error }
            }
        }
        try data.write(to: file, options: .atomic)
        recovered = false
    }

    /// 仅在用户确认清理后调用，不递归删除目录。
    func clear() throws {
        for url in [backup, file] where FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }
}
