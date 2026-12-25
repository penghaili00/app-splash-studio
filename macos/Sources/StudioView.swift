import SwiftUI
import ServiceManagement

/// 原生控件继承系统强调色。自绘区域保留动态颜色，由 SwiftUI 按当前窗口外观解析。
enum Palette {
    static let accent = Color.accentColor
    static let pane = Color(nsColor: .controlBackgroundColor)
    static let surface = Color(nsColor: .windowBackgroundColor)
    static let border = Color.primary.opacity(0.09)
    static var gradient: AnyGradient { accent.gradient }
}

/// 将悬停位置交给窗口最外层绘制，提示不会被侧栏的滚动区域或素材卡片裁切。
private struct HoverHint: PreferenceKey {
    struct Target {
        let message: String
        let anchor: Anchor<CGRect>
    }
    static var defaultValue: Target? { nil }
    static func reduce(value: inout Target?, nextValue: () -> Target?) {
        if let target = nextValue() { value = target }
    }
}

/// 让窗口未激活、开关禁用和可滚动列表也能收到悬停事件。只追踪可见区域，不拦截点击。
private struct HintRegion: NSViewRepresentable {
    @Binding var hovered: Bool

    final class Area: NSView {
        var changed: ((Bool) -> Void)?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func mouseEntered(with event: NSEvent) { changed?(true) }
        override func mouseExited(with event: NSEvent) { changed?(false) }
    }

    func makeNSView(context: Context) -> Area {
        let area = Area()
        area.addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
                                            owner: area, userInfo: nil))
        return area
    }

    func updateNSView(_ area: Area, context: Context) {
        area.changed = { hovered = $0 }
    }
}

/// 停留片刻才显示，移开或视图消失立即取消，避免扫过列表时不断闪动。
private struct HintSource: ViewModifier {
    let message: String
    @State private var hovered = false
    @State private var visible = false

    func body(content: Content) -> some View {
        content
            .accessibilityHint(Text(message))
            .background(HintRegion(hovered: $hovered))
            .task(id: hovered) {
                guard hovered else { visible = false; return }
                do { try await Task.sleep(nanoseconds: 350_000_000) } catch { return }
                if !Task.isCancelled && hovered { visible = true }
            }
            .onDisappear { hovered = false; visible = false }
            .anchorPreference(key: HoverHint.self, value: .bounds) { bounds in
                hovered && visible ? HoverHint.Target(message: message, anchor: bounds) : nil
            }
    }
}

private extension View {
    /// 同一份文案用于可见提示和辅助功能，避免与系统的延迟提示重叠。
    func studioHint(_ message: String) -> some View { modifier(HintSource(message: message)) }
}

/// 根据实际文字高度在控件上下选择可用空间，宽度在窗口两侧留出边距。
private struct HintBubble: View {
    let target: HoverHint.Target

    var body: some View {
        GeometryReader { geometry in
            let rect = geometry[target.anchor]
            let size = geometry.size
            ZStack(alignment: .topLeading) {
                Color.clear
                Text(target.message)
                    .font(.callout).foregroundStyle(.primary)
                    .lineSpacing(3).multilineTextAlignment(.leading)
                    .frame(maxWidth: 250, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .background(Palette.pane, in: RoundedRectangle(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).stroke(Palette.border))
                    .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
                    .alignmentGuide(.leading) { box in
                        -max(8, min(rect.midX - box.width / 2, size.width - box.width - 8))
                    }
                    .alignmentGuide(.top) { box in
                        let below = rect.maxY + 7
                        return below + box.height <= size.height - 8 ? -below : box.height + 7 - rect.minY
                    }
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// 应用列表、全局控制和当前应用编辑页。实际用户应用图标只在运行时本机加载。
struct StudioView: View {
    @ObservedObject var model: Studio
    @ObservedObject var monitor: Monitor

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 238)
            Divider()
            VStack(spacing: 0) {
                if !model.notice.isEmpty {
                    HStack {
                        Label(model.notice, systemImage: "info.circle").font(.callout)
                        Spacer()
                        if !model.readOnly {
                            Button { model.notice = "" } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
                        }
                    }.padding(12).background(.orange.opacity(0.12))
                }
                if let row = Binding($model.draft) {
                    Editor(model: model, monitor: monitor, row: row)
                        .id(row.wrappedValue.id)
                } else {
                    welcome
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Palette.surface)
        }
        .tint(Palette.accent)
        .frame(minWidth: 930, minHeight: 660)
        .overlayPreferenceValue(HoverHint.self) { target in
            if let target { HintBubble(target: target) }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 40, height: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text("App Splash Studio").font(.system(size: 15, weight: .bold))
                    Text("开屏动画管理器").font(.caption).foregroundStyle(.secondary)
                }
            }.padding(.top, 8).padding(.horizontal, 6)
            HStack {
                HStack {
                    Text("我的应用").font(.subheadline.bold()).foregroundStyle(.secondary)
                    Text("\(model.prefs.rules.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }.contentShape(Rectangle())
                    .studioHint("这里列出已绑定的应用。点击应用可单独设置开场和背景，点击右侧的加号可添加应用。")
                Spacer()
                Button { model.chooseApp() } label: { Image(systemName: "plus") }
                    .keyboardShortcut("n").disabled(model.readOnly)
                    .studioHint("选择本机的 .app 添加绑定，保留原应用图标和启动方式。")
            }.padding(.horizontal, 8).padding(.top, 12)
            ScrollView {
                VStack(spacing: 5) {
                    ForEach(model.prefs.rules) { item in
                        let selected = item.id == model.draft?.id
                        let effective = model.prefs.effective(item)
                        Button { model.edit(item) } label: {
                            HStack(spacing: 10) {
                                AppIcon(path: item.app.path, size: 32)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.app.title).fontWeight(.medium).lineLimit(1)
                                    Text(selected && model.dirty ? "有未保存的更改" : monitor.states[item.id] ?? "未启用")
                                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer(minLength: 0)
                                Circle().fill(effective.playable && !model.prefs.paused ? Color.green : Color.secondary.opacity(0.36))
                                    .frame(width: 7, height: 7)
                            }
                            .padding(10).background(selected ? Palette.accent.opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: 10))
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain).studioHint(appHint(item, effective: effective))
                    }
                    if model.prefs.rules.isEmpty {
                        Text("添加后可在这里切换应用").font(.callout).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8)
                    }
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 15) {
                Toggle("登录时启动", isOn: Binding(
                    get: { model.loginStatus == .enabled || model.loginStatus == .requiresApproval },
                    set: { model.changeLogin($0) }
                )).toggleStyle(.switch).controlSize(.small)
                    .studioHint(PlaybackPolicy.shared.loginHelp)
                if model.loginStatus == .requiresApproval {
                    Button("在系统设置中允许") { SMAppService.openSystemSettingsLoginItems() }
                        .buttonStyle(.link)
                }
                HStack {
                    Button { model.toggleAll() } label: {
                        Label(model.prefs.paused ? "全部继续" : "全部暂停", systemImage: model.prefs.paused ? "play.circle" : "pause.circle")
                    }.buttonStyle(.plain).disabled(model.readOnly)
                        .studioHint("立即暂停或恢复所有应用的开场和背景。各应用的开关和素材设置会保留。")
                    Spacer()
                    Menu {
                        Button("查看诊断信息…") { model.reviewDiagnostics() }
                        Button("打开设置文件夹") { NSWorkspace.shared.open(model.store.directory) }
                        Button("清除设置并退出…") { model.clearAndExit() }.disabled(model.readOnly)
                        Divider()
                        Button("退出管理器") { NSApp.terminate(nil) }.keyboardShortcut("q")
                    } label: { Image(systemName: "gearshape") }
                    .menuStyle(.borderlessButton).fixedSize().help("设置与退出")
                }
            }.padding(.horizontal, 8).padding(.bottom, 8)
        }.padding(16).background(.regularMaterial)
    }

    /// 展示实际生效的状态，区分单独停用、全局关闭与暂停，并保留同名应用的路径线索。
    private func appHint(_ item: BindingRule, effective: BindingRule) -> String {
        func state(_ effect: Effect) -> String {
            if model.prefs.paused { return "全部暂停" }
            if !model.prefs.allows(effect) { return "全局已关" }
            return effective.enabled && effective.segment(effect).playable ? "开启" : "关闭"
        }
        return "\(item.app.title) · 点击编辑此应用的设置\n开场动画：\(state(.intro))　背景：\(state(.background))\n\(item.app.path)"
    }

    /// 空列表下给出可立即完成的第一步，示意图内不包含任何第三方品牌或资源。
    private var welcome: some View {
        VStack(spacing: 16) {
            ZStack {
                RoundedRectangle(cornerRadius: 26).fill(Palette.gradient.opacity(0.12))
                    .frame(width: 289, height: 166).rotationEffect(.degrees(-10))
                MockWindow(decorative: true).frame(width: 290, height: 166).shadow(color: .black.opacity(0.14), radius: 17, y: 10)
                RoundedRectangle(cornerRadius: 17).fill(Palette.gradient.opacity(0.87)).frame(width: 156, height: 97)
                    .overlay(Image(systemName: "play.fill").font(.system(size: 32)).foregroundColor(.white))
                    .offset(x: 62, y: 27)
            }.padding(.bottom, 26)
            Text("给应用加一段开场").font(.system(size: 26, weight: .bold))
            Text("选择一个 Mac 应用，再绑定本地视频。\n以后照常从原图标启动，视频只在这台 Mac 上播放。")
                .font(.body).lineSpacing(5).multilineTextAlignment(.center).foregroundStyle(.secondary)
            Button { model.chooseApp() } label: {
                Label("添加应用", systemImage: "plus").frame(width: 125)
            }.controlSize(.large).buttonStyle(.borderedProminent).padding(.top, 8).disabled(model.readOnly)
            Text("支持本地 .app 和 MP4 视频").font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 为当前目标展示系统图标，不持久化图像副本。
struct AppIcon: View {
    let path: String
    let size: CGFloat
    var body: some View {
        Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().frame(width: size, height: size)
    }
}

/// 一次只编辑一条草稿，保存前改动只出现在独立预览中。
private struct Editor: View {
    @ObservedObject var model: Studio
    @ObservedObject var monitor: Monitor
    @Binding var row: BindingRule
    var body: some View {
        VStack(spacing: 13) {
            HStack(spacing: 12) {
                AppIcon(path: row.app.path, size: 46)
                VStack(alignment: .leading, spacing: 4) {
                    Text(row.app.title).font(.title2.bold()).lineLimit(1)
                    Text(row.app.bundleID).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }.help(row.app.path)
                Spacer()
                Toggle("仅主窗口", isOn: $row.onlyMainWindow).toggleStyle(.checkbox)
                    .studioHint(PlaybackPolicy.shared.mainWindowHelp)
                Toggle("启用动画", isOn: $row.enabled).toggleStyle(.switch)
                    .disabled(!row.intro.playable && !row.background.playable)
                    .studioHint(PlaybackPolicy.shared.enabledHelp)
                Menu {
                    Button("重新选择应用…") { model.chooseApp(replacing: true) }
                    Button("移除绑定…", role: .destructive) { model.remove() }
                } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).fixedSize()
            }
            PreviewBox(model: model, movie: model.preview, rule: row)
                .frame(minHeight: 178, maxHeight: 350)
            HStack(alignment: .top, spacing: 14) {
                ClipCard(segment: $row.intro, intro: true, model: model)
                ClipCard(segment: $row.loop, intro: false, model: model,
                         fallback: row.mode == .video ? nil : row.intro.file)
            }
            backgroundControls
            HStack {
                Text("自动跳过").foregroundStyle(.secondary)
                Picker("自动跳过", selection: $row.limit) {
                    ForEach(PlaybackPolicy.shared.limits, id: \.self) { Text("\($0) 秒").tag($0) }
                }.labelsHidden().frame(width: 86)
                Spacer()
                Picker("画面适配", selection: $row.framing) {
                    ForEach(Framing.allCases, id: \.self) { Text($0.label).tag($0) }
                }.pickerStyle(.segmented).frame(width: 320).help("完整显示保留比例，铺满裁剪会裁去边缘，拉伸铺满会随窗口改变比例。")
            }.padding(.horizontal, 3)
            Divider()
            HStack {
                if model.checking {
                    ProgressView().controlSize(.small)
                    Text("正在检查视频")
                } else if model.dirty {
                    Text("更改尚未生效").foregroundStyle(.secondary)
                } else if !row.intro.playable && !row.background.playable {
                    Text("请选择至少一段视频").foregroundStyle(.secondary)
                } else if !model.prefs.paused, let disabled = model.prefs.disabledEffects, !disabled.isEmpty {
                    Text("菜单栏已关闭" + Effect.allCases.filter(disabled.contains).map(\.title).joined(separator: "和"))
                        .foregroundStyle(.secondary)
                } else {
                    Text(monitor.states[row.id] ?? "已保存").foregroundStyle(.secondary)
                }
                Spacer()
                Button("取消更改") { model.revert() }.disabled(!model.dirty || model.checking)
                Button("保存设置") { model.save() }.buttonStyle(.borderedProminent)
                    .keyboardShortcut("s").disabled(!model.dirty || model.checking)
            }.controlSize(.large)
        }.padding(24)
        .onChange(of: row) { updated in model.preview.adjustPreview(updated) }
    }

    /// 用源视频的真实片尾决定截取区间，自动跳过仅影响开场，不缩短背景素材。
    private var backgroundControls: some View {
        HStack(spacing: 10) {
            Text("背景模式").foregroundStyle(.secondary)
            Picker("背景模式", selection: $row.mode) {
                ForEach(BackgroundMode.allCases, id: \.self) { Text($0.label).tag($0) }
            }.labelsHidden().pickerStyle(.segmented).frame(width: 267)
            Spacer(minLength: 6)
            switch row.mode {
            case .tail:
                if let clip = row.background.file {
                    Text("\(row.tailStart(duration: clip.duration), specifier: "%.1f")–\(clip.duration, specifier: "%.1f") 秒")
                        .foregroundStyle(.secondary).font(.caption.monospacedDigit())
                }
                Stepper(value: $row.tailSeconds, in: PlaybackPolicy.shared.tailMin...PlaybackPolicy.shared.tailMax, step: 0.5) {
                    Text("最后 \(row.tailSeconds, specifier: "%g") 秒").monospacedDigit()
                }.fixedSize().help("短于所选长度时，循环实际可用的视频段。")
            case .still:
                Text("只显示片尾画面，不持续解码").font(.caption).foregroundStyle(.secondary)
            case .video:
                Text("从头到尾重复播放背景视频").font(.caption).foregroundStyle(.secondary)
            }
        }.padding(.horizontal, 3)
    }
}

/// 管理单段素材的替换、解除引用、开关和不透明度，所有修改仍属草稿。
private struct ClipCard: View {
    @Binding var segment: Segment
    let intro: Bool
    @ObservedObject var model: Studio
    var fallback: ClipFile? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(intro ? "开场视频" : "背景素材", systemImage: intro ? "play.rectangle.fill" : "repeat")
                    .font(.headline).foregroundStyle(Palette.accent)
                Spacer()
                Toggle("使用", isOn: $segment.enabled).labelsHidden().toggleStyle(.switch)
                    .controlSize(.small).disabled(segment.file == nil && fallback == nil)
                    .studioHint(intro ? "保存后控制当前应用的开场动画，关闭后仍可使用背景。"
                                : "保存后控制当前应用的背景。关闭会收起画面，保留开场动画。")
            }
            HStack(spacing: 8) {
                Button { model.chooseFile(intro: intro) } label: {
                    HStack(spacing: 9) {
                        Image(systemName: segment.file == nil ? "plus.circle" : "film")
                            .font(.title3).foregroundStyle(Palette.accent)
                        VStack(alignment: .leading, spacing: 3) {
                            if let file = segment.file ?? fallback {
                                Text(segment.file == nil ? "使用开场视频" : file.title).lineLimit(1).truncationMode(.middle)
                                Text("\(file.width) × \(file.height)  ·  \(file.duration, specifier: "%.1f") 秒").font(.caption).foregroundStyle(.secondary)
                            } else {
                                Text("选择本地视频")
                                Text(intro ? "启动时播放，可点击跳过" : "半透明循环，鼠标可穿透").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "folder").foregroundStyle(.secondary)
                    }.padding(10).frame(height: 56).background(Palette.surface, in: RoundedRectangle(cornerRadius: 8)).contentShape(Rectangle())
                }.buttonStyle(.plain).help(segment.file?.path ?? fallback?.path ?? "选择 MP4 视频").disabled(model.checking)
                if segment.file != nil {
                    Button { segment.file = nil } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).help("移除引用，保留文件").disabled(model.checking)
                }
            }
            HStack {
                Text("不透明度").font(.callout)
                // 连续滑杆避免为每个百分比绘制刻度，写回时保留整百分数。
                Slider(value: Binding(get: { segment.opacity }, set: { segment.opacity = $0.rounded() }),
                       in: 0...(intro ? 100 : PlaybackPolicy.shared.backgroundMax))
                Text("\(Int(segment.opacity))%").monospacedDigit().frame(width: 40, alignment: .trailing)
            }.disabled((segment.file == nil && fallback == nil) || !segment.enabled)
        }.padding(15).frame(maxWidth: .infinity)
        .background(Palette.pane, in: RoundedRectangle(cornerRadius: 13))
        .overlay(RoundedRectangle(cornerRadius: 13).stroke(Palette.border))
    }
}
