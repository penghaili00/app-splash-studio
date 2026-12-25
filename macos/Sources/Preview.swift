import SwiftUI

/// 示例应用轮廓用来判断循环背景对文字和控件的影响，不读取任何真实窗口。
struct MockWindow: View {
    var decorative = false
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                ForEach([Color.red, .orange, .green], id: \.self) { color in
                    Circle().fill(color.opacity(0.72)).frame(width: 8, height: 8)
                }
                Spacer()
            }.padding(12).background(Color.secondary.opacity(0.08))
            HStack(spacing: 0) {
                VStack(spacing: 10) {
                    ForEach(0..<3) { line in
                        Capsule().fill(line == 0 ? Palette.accent.opacity(0.26) : Color.secondary.opacity(0.15)).frame(height: 7)
                    }
                    Spacer()
                }.padding(15).frame(width: 92).background(Color.secondary.opacity(0.04))
                Divider()
                VStack(alignment: .leading, spacing: 12) {
                    if decorative {
                        Capsule().fill(Color.secondary.opacity(0.27)).frame(width: 74, height: 9)
                    } else { Text("窗口预览").font(.headline) }
                    ForEach([0.95, 0.7, 0.84], id: \.self) { scale in
                        Capsule().fill(Color.secondary.opacity(0.16)).frame(height: 7)
                            .scaleEffect(x: scale, y: 1, anchor: .leading)
                    }
                    Spacer(minLength: 0)
                }.padding(17)
            }
        }.background(Palette.pane).clipShape(RoundedRectangle(cornerRadius: 14))
    }
}

/// 把播放器自有的画布放入设置页，关闭和再次打开时不需要复制像素。
private struct SurfaceHost: NSViewRepresentable {
    let movie: Movie
    func makeNSView(context: Context) -> VideoSurface { movie.view }
    func updateNSView(_ nsView: VideoSurface, context: Context) {}
}

/// 一套预览可以单独播放某段，也可以复现实际跳过和交接行为。
struct PreviewBox: View {
    @ObservedObject var model: Studio
    @ObservedObject var movie: Movie
    var rule: BindingRule

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                // 预览底板也从系统强调色取色，实际视频保持原始色彩。
                LinearGradient(colors: [Palette.accent.opacity(0.18), Palette.accent.opacity(0.05)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                ZStack {
                    MockWindow()
                    SurfaceHost(movie: movie).allowsHitTesting(movie.phase == .intro)
                    if movie.phase == .idle {
                        Button { model.playPreview() } label: {
                            Image(systemName: "play.fill").font(.system(size: 21, weight: .bold))
                                .foregroundStyle(.white).padding(17).background(Palette.gradient, in: Circle())
                        }.buttonStyle(.plain).help("预览开场与循环")
                            .disabled(!rule.intro.playable && !rule.background.playable)
                            .opacity(rule.intro.playable || rule.background.playable ? 1 : 0.45)
                    }
                }.frame(maxWidth: 530).clipShape(RoundedRectangle(cornerRadius: 12))
                .shadow(color: .black.opacity(0.05), radius: 6, y: 3).padding(.horizontal, 42).padding(.vertical, 15)
            }.frame(maxHeight: .infinity).clipped()
            HStack(spacing: 12) {
                if movie.phase == .idle {
                    Button("完整预览") { model.playPreview() }
                        .disabled(!rule.intro.playable && !rule.background.playable)
                    Button("仅开场") { model.playPreview(.intro) }.disabled(!rule.intro.playable)
                    Button("仅背景") { model.playPreview(.loop) }.disabled(!rule.background.playable)
                } else {
                    Button(movie.paused ? "继续" : "暂停") { movie.setPaused(!movie.paused) }
                        .disabled(movie.phase == .outro || (movie.phase == .loop && rule.mode == .still))
                    Button("跳过") { movie.skip() }.disabled(movie.phase != .intro)
                    Button("停止") { movie.stop() }
                }
                Spacer()
                if let error = movie.error {
                    Text(error).font(.caption).foregroundStyle(.orange)
                } else {
                    Label(movie.phase == .idle ? "本地静音预览" : movie.phase == .loop ? rule.mode.label : "开场视频",
                          systemImage: "speaker.slash").font(.caption).foregroundStyle(.secondary)
                }
            }.controlSize(.small).padding(.horizontal, 15).frame(height: 43).background(Palette.pane)
        }.clipShape(RoundedRectangle(cornerRadius: 14)).overlay(RoundedRectangle(cornerRadius: 14).stroke(Palette.border))
    }
}
