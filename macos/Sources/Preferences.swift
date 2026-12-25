import Foundation

/// 版本化的全局设置。临时暂停、窗口编号、进程号等状态不落盘。
struct Preferences: Codable, Equatable {
    var version = 1
    var paused = false
    var rules: [BindingRule] = []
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
