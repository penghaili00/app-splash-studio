# App Splash Studio

给常用应用加一段静音开场，再把循环视频或静态尾帧叠到应用窗口上。照常点击原图标即可启动。管理器使用独立的透明窗口，不修改目标应用或安装包。

[![下载 macOS 版（Apple Silicon，ZIP）](https://img.shields.io/badge/macOS-Apple_Silicon-5146D9?style=for-the-badge&logo=apple&logoColor=white&labelColor=24292F)](https://github.com/penghaili00/app-splash-studio/releases/latest/download/App-Splash-Studio-macOS-arm64.zip)
[![下载 Windows 版（x64，ZIP）](https://img.shields.io/badge/Windows-x64-3364C8?style=for-the-badge&labelColor=24292F)](https://github.com/penghaili00/app-splash-studio/releases/latest/download/App-Splash-Studio-Windows-x64.zip)

**当前为开发版。** 上方按钮预留给 [GitHub Releases](https://github.com/penghaili00/app-splash-studio/releases)。首次发布对应的正式版压缩包后才能直接下载。现在可以从源码构建，仓库不包含可执行程序或视频素材。

| 平台 | 目标环境 | 当前验证范围 |
| --- | --- | --- |
| macOS | macOS 13 及以上，当前打包目标为 Apple 芯片 | 已在 Mac 构建、安装并核对开关提示，使用本机临时签名，未经 Apple 公证 |
| Windows | Windows 11 x64 开发版 | 已在 Mac 交叉编译、自包含打包并运行独立规则测试。界面、视频解码、托盘、登录启动及窗口跟随待 Windows 真机验证 |

两端在同一个仓库中开发。`main` 保存本次同步的代码，后续改动集中在 [`release_1.0`](https://github.com/penghaili00/app-splash-studio/tree/release_1.0)。分支名不代表已发布 1.0。两端共用 [播放规则与提示](shared/Playback.json)，包括开场时限、背景范围、片尾素材回退和淡出时长。系统窗口、界面、播放器及本机设置分别由 [macos](macos) 和 [windows](windows) 实现，各自打包。

## 第一次使用

1. 选择「添加应用」，找到实际显示主窗口的 `.app` 或 `.exe`。通过启动器打开的程序，请绑定最终显示窗口的应用。
2. 为「开场视频」和「背景素材」选取本地 MP4，可以只启用其中一段。建议先使用 H.264 编码的 1080p 视频。播放全程静音。
3. 点「仅背景」检查文字是否清晰。背景不透明度可以从 15% 开始调，范围为 0% 到 60%。设为 0% 时该段不加载。
4. 点「完整预览」检查过渡，勾选「启用动画」并保存。之后从应用原图标启动即可。点击开场画面可跳过，背景阶段的点击和滚动应交给原窗口。

### 三个开关的作用

把鼠标停在开关上可查看说明。

| 开关 | 影响范围 | 何时生效 |
| --- | --- | --- |
| 仅主窗口 | 锁定当前应用的主窗口，避免给独立的图片、文件预览窗口添加背景。关闭后可跟随其他普通窗口 | 保存设置后 |
| 启用动画 | 统一控制当前应用的开场和背景，关闭时保留素材路径、模式和不透明度，其他绑定不变 | 保存设置后 |
| 登录时启动 | 当前用户登录系统时启动管理器，不会启动绑定的应用 | 立即更改系统登录项，无需保存。可能需要在系统设置里确认 |

已运行的应用无需退出即可重播。Mac 从菜单栏「动画」选择目标应用的「切回应用时重播一次」。Windows 在设置页点击「切回应用时重播」。请在 30 秒内切回目标窗口。

## 选择背景模式

| 模式 | 播放方式 | 适合的画面 |
| --- | --- | --- |
| 完整视频 | 从头到尾循环播放所选背景视频 | 首尾能自然衔接的独立循环片 |
| 尾帧定格 | Mac 提取片尾静帧并释放播放器，Windows 定位到结尾前约 0.05 秒暂停 | 想保留开场最后的构图，或降低持续播放的开销 |
| 末段循环 | 循环最后 0.5 至 10 秒，默认 2 秒 | 片尾仍有细微动作的开场视频 |

「尾帧定格」和「末段循环」可以直接使用开场视频。只需启用背景，留空「背景素材」即可。例如，一段 8 秒的开场视频设为最后 2 秒循环后，背景会反复播放第 6 至 8 秒。把开场设为 5 秒自动跳过，不会改变这个区间。

如果循环时有明显跳动，先检查片段首尾的主体位置和亮度。可以调整末段长度，或为背景单独选择一段首尾接近的视频。

## 窗口与播放控制

- **开场**　目标应用冷启动时尝试播放一次，自动跳过可选 3、5、10 或 15 秒。进程已在运行时，从后台切回不会自动重播。首次启动等待主窗口的时间有限，出现过晚会跳过开场。
- **适配**　「完整显示」保留全部画面，边缘可能留空。「铺满裁剪」保持比例并裁去超出窗口的部分。「拉伸铺满」填满窗口，画面比例可能改变。
- **macOS**　同屏切走时，原窗口仍可见的背景停在当前帧，切回继续播放。焦点切到另一屏时，原屏上可见且无遮挡的主窗口可继续播放。最小化或隐藏会收起背景。菜单栏和程序坞菜单提供暂停、继续和重播。
- **Windows 开发版**　当前仅跟随前台普通窗口。切到其他应用、最小化、切到其他虚拟桌面或无法读取进程身份时撤下浮层，切回再加载背景。同屏定格和副屏持续播放尚未接入。关闭设置页会驻留系统托盘，双击图标可重新打开，右键可全部暂停或退出。

主窗口识别依赖进程、窗口归属和几何信息。首次识别有多个候选时，先关闭附属窗口再切回。直接在主窗口内打开的图片、自绘弹窗、全屏或权限更高的窗口可能无法单独识别。请勿为窗口跟随额外提升管理器权限。

## 在 Windows 上继续开发

准备 Git 和 .NET 10 SDK，在 PowerShell 中执行。首次运行需要联网还原构建依赖。已有工作副本时，先保存自己的修改，再切到 `release_1.0`。

```powershell
git clone --branch release_1.0 https://github.com/penghaili00/app-splash-studio.git
Set-Location app-splash-studio
$build = Join-Path $env:TEMP ("AppSplashStudio-" + [guid]::NewGuid())
dotnet run --project windows/Tests/StudioTests.csproj --artifacts-path $build
dotnet run --project windows/AppSplashStudio.csproj --artifacts-path $build
```

规则测试可在装有 .NET 10 SDK 的 Mac 上独立运行。图形程序用 WPF 和 Windows 窗口接口，需要在 Windows 桌面上启动。调试结束后从托盘退出，避免第二次启动只唤回旧实例。

### Windows 真机首轮验证

1. 绑定一个普通桌面程序。分别试播开场、完整背景、尾帧和末段，保存后重启管理器，核对路径和透明度。
2. 彻底退出并重新打开目标程序。检查开场只播放一次、点击能跳过、随后可正常输入和滚动。再从托盘恢复，检查不会自动重播。
3. 在主窗口切换会话或页面，观察是否闪烁。打开独立图片和文件窗口，确认「仅主窗口」生效。关闭查看器后检查背景恢复。
4. 拖动、缩放、最大化、跨屏移动，重点比较 100% 和 150% 缩放下的边缘。切走、最小化和退出后检查是否残留浮层或音视频占用。
5. 检查托盘的暂停、恢复和退出。需要验证登录启动时，先把程序放到固定目录，再切换登录项并核对系统状态。

### 构建 Windows x64 包

从仓库根目录运行以下 PowerShell 命令。生成的 ZIP 含自带 .NET 运行环境的单个 `AppSplashStudio.exe`，未做 Windows 代码签名。解压到固定目录后再启动。仅运行这个包无需安装开发工具。

```powershell
$build = Join-Path $env:TEMP ("AppSplashStudio-" + [guid]::NewGuid())
dotnet publish windows/AppSplashStudio.csproj -c Release --artifacts-path $build -p:StudioPackage=true
```

## 从源码构建 macOS 版

最低部署目标为 macOS 13。构建需要 Xcode 或 Xcode 命令行工具。脚本使用系统提供的 Swift、AppKit、SwiftUI 和 AVFoundation，按当前 Mac 的处理器架构构建。

在包含 `macos/` 的仓库根目录运行以下命令。构建产物存放在仓库外的临时目录。

```bash
build_dir="$(mktemp -d "${TMPDIR:-/tmp}/app-splash-studio.XXXXXXXX")"
bash macos/build.sh "$build_dir" --zip
```

脚本最后一行会打印 ZIP 路径。解压后将 `App Splash Studio.app` 移到「应用程序」再打开。去掉 `--zip` 可直接生成应用目录。重复调试建议使用 ZIP 模式，避免系统搜索到多个同名应用。

### 运行测试

在仓库根目录按需选择测试命令。窗口测试会短暂激活自建的测试应用，运行期间请让它保留焦点。

```bash
test_dir="$(mktemp -d "${TMPDIR:-/tmp}/app-splash-tests.XXXXXXXX")"

# 检查绑定、设置兼容性和窗口选择规则
bash macos/test.sh "$test_dir"

# 额外检查设置界面、视频预览和三种背景模式
bash macos/test.sh "$test_dir" editor

# 检查开场淡出、同屏定格、跨屏继续播放和切回恢复
bash macos/test.sh "$test_dir" switching

# 使用真实测试窗口检查开场、穿透、遮挡和缩放，并运行预览测试
# 接入第二块显示器时还会检查跨屏移动和焦点切换
bash macos/test.sh "$test_dir" flow
```

## 本地数据与卸载

两端只记录本机的绑定与素材引用，不同步用户设置。移动文件后可能需要重新选择。移除绑定不会删除原应用或视频。窗口匹配不读取屏幕图像、窗口标题或聊天内容。

- **macOS**　设置与备份位于 `~/Library/Application Support/App Splash Studio/`。若要清除设置，选择齿轮菜单里的「清除设置并退出…」，再把管理器移到废纸篓。
- **Windows**　设置位于 `%LOCALAPPDATA%\App Splash Studio\settings.json`，上一次保存的副本为同目录的 `previous.json`。关闭「登录时启动」后从托盘退出，再移除程序。若要清除绑定，可删除这两个设置文件。配置损坏时先保留原文件，再按需从备份恢复。

## 打包与贡献

维护者从同一个已验证的提交分别构建两个 ZIP，完成目标系统实测、签名和素材权限检查后，再通过 [GitHub Releases](https://github.com/penghaili00/app-splash-studio/releases) 上传。下载按钮按以下资产名查找最新版，压缩包和私人素材都不放入 Git。

- `App-Splash-Studio-macOS-arm64.zip`
- `App-Splash-Studio-Windows-x64.zip`

欢迎通过 [Issues](https://github.com/penghaili00/app-splash-studio/issues) 反馈系统版本、目标应用版本、显示器数量及缩放、复现步骤和预期效果。不要上传个人设置文件或私人素材。贡献代码可从个人分叉向 `release_1.0` 发起拉取请求，直接推送到官方仓库需要写入权限。

项目代码的开源许可证尚未确定。仓库不附带开场视频或背景素材，请使用自己制作或已获授权的内容。代码许可与素材授权分别处理。
