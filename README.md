# App Splash Studio

给常用应用加一段静音开场，再把循环视频或静态尾帧叠到应用窗口上。照常点击原图标即可启动。管理器使用独立的透明窗口，不修改目标应用或安装包。

[![下载 macOS 0.3.0 构建 16（Apple Silicon，ZIP）](https://img.shields.io/badge/macOS_0.3.0_Build_16-Download_ARM64-5146D9?style=for-the-badge&logo=apple&logoColor=white&labelColor=24292F)](https://github.com/penghaili00/app-splash-studio/releases/download/v0.3.0-build.16/App-Splash-Studio-macOS-arm64.zip)
[![下载 Windows 0.3.0（x64，ZIP）](https://img.shields.io/badge/Windows_0.3.0-Download_x64-3364C8?style=for-the-badge&labelColor=24292F)](https://github.com/penghaili00/app-splash-studio/releases/download/v0.3.0-win.1/App-Splash-Studio-Windows-x64.zip)

**[下载 Mac 版 0.3.0（构建 16，ZIP）](https://github.com/penghaili00/app-splash-studio/releases/download/v0.3.0-build.16/App-Splash-Studio-macOS-arm64.zip)** · [版本说明](https://github.com/penghaili00/app-splash-studio/releases/tag/v0.3.0-build.16) · [对应源码](https://github.com/penghaili00/app-splash-studio/tree/v0.3.0-build.16) · [历史版本](https://github.com/penghaili00/app-splash-studio/releases) · [♥ 支持作者](#支持作者)

**[下载 Windows 版 0.3.0（x64，ZIP）](https://github.com/penghaili00/app-splash-studio/releases/download/v0.3.0-win.1/App-Splash-Studio-Windows-x64.zip)** · [版本说明](https://github.com/penghaili00/app-splash-studio/releases/tag/v0.3.0-win.1) · [对应源码](https://github.com/penghaili00/app-splash-studio/tree/v0.3.0-win.1) · [安装与校验](#安装或更新-windows-版)

**Mac 构建 16 修复了跨桌面唤回管理器的问题。** 设置窗口留在其他桌面时，点击程序坞中的 App Splash Studio 图标即可在当前桌面打开设置。各应用的背景仍跟随原窗口。

支持 **Apple 芯片的 Mac（macOS 13 或更高版本）** 和 **Windows 11 x64**。两个安装包都不含视频，请准备自己的本地 MP4。

## 安装或更新 Mac 版

1. 下载上方 ZIP。若已安装旧版，先从菜单退出 App Splash Studio。
2. 解压后将 `App Splash Studio.app` 拖到「应用程序」。更新时替换旧版即可，设置和素材引用单独保存。
3. 打开管理器，按下方步骤添加应用。安装包不含视频，请准备自己的本地 MP4。

此版本使用本机临时签名，未经 Apple 公证。首次打开若看到开发者验证提示，请先核对下载来源和校验值，参阅 [Apple 的安全提示](https://support.apple.com/zh-cn/guide/mac-help/mh40616/mac)。也可以[从源码构建](#从源码构建-macos-版)。

<details>
<summary>核对 0.3.0（构建 16）下载文件的 SHA-256 校验值</summary>

如果文件保存在「下载」目录，在终端运行以下命令。输出的第一段应与下方校验值完全一致。若不一致，请勿安装。

```bash
shasum -a 256 "$HOME/Downloads/App-Splash-Studio-macOS-arm64.zip"
```

`47c8cb7778f915359aa6aa1d618f01c7e486fbed41e3495ba66004e0110ef300`

</details>

## 安装或更新 Windows 版

1. 下载上方 Windows x64 ZIP。更新时先从系统托盘退出旧版，关闭设置窗口会让程序留在托盘中。
2. 将 `AppSplashStudio.exe` 解压到固定目录，例如 `%LOCALAPPDATA%\Programs\App Splash Studio`。更新时替换原程序，设置和素材引用单独保存。
3. 双击启动。程序自带 .NET 运行环境，无需安装开发工具。双击托盘图标或再次运行程序可打开设置窗口。

此版本未做 Windows 代码签名。首次运行前请确认下载来源，并用 PowerShell 核对压缩包的 SHA-256 校验值。以下命令在下载目录执行。

```powershell
Get-FileHash .\App-Splash-Studio-Windows-x64.zip -Algorithm SHA256
```

`5f3966485705c8071f658330b51095796c15ba4ad81afc2e86e9b309993cfcd5`

## 第一次使用

1. 选择「添加应用」，找到实际显示主窗口的 `.app` 或 `.exe`。通过启动器打开的程序，请绑定最终显示窗口的应用。
2. 为「开场视频」和「背景素材」选取本地 MP4，可以只启用其中一段。建议先使用 H.264 编码的 1080p 视频。播放全程静音。
3. 点「仅背景」检查文字是否清晰。背景不透明度默认为 12%，可在 0% 到 60% 之间调整。设为 0% 时该段不加载。
4. 点「完整预览」检查过渡，勾选「启用动画」并保存。之后从应用原图标启动即可。点击开场画面可跳过，背景阶段的点击和滚动应交给原窗口。

### 三个开关的作用

把鼠标停在开关上可查看说明。Mac 设置页跟随系统强调色。将鼠标停在「我的应用」中的应用上，还能看到开场和背景的实际开关状态及应用路径。

| 开关 | 影响范围 | 何时生效 |
| --- | --- | --- |
| 仅主窗口 | 锁定当前应用的主窗口，避免给独立的图片、文件预览窗口添加背景。关闭后可跟随其他普通窗口 | 保存设置后 |
| 启用动画 | 统一控制当前应用的开场和背景，关闭时保留素材路径、模式和不透明度，其他绑定不变 | 保存设置后 |
| 登录时启动 | 当前用户登录系统时启动管理器，不会启动绑定的应用 | 立即更改系统登录项，无需保存。可能需要在系统设置里确认 |

### Mac 快捷控制

打开「动画」菜单、点击菜单栏右侧的播放图标，或右键点按程序坞中的管理器图标。菜单里的开关立即生效。

- **只改一个应用**　选择应用名称，分别开关「开场动画」和「背景」，也可停用这个应用的全部效果。「暂停循环背景」保留当前画面，「关闭背景」收起画面。
- **统一控制**　「关闭所有开场动画」可保留背景。「关闭所有背景」可保留开场。恢复后仍遵循各应用原来的开关。「全部暂停」同时暂停两类效果。
- **重播开场**　选择目标应用的「切回应用时重播一次」，在 30 秒内切回即可。Windows 版在设置页点击「切回应用时重播」。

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
- **Mac 窗口切换**　同屏切走时，主窗口露出的背景停在当前帧，切回继续。开启「仅主窗口」后，背景会避让上方的普通窗口。打开可识别的系统文件面板时，主窗口其余区域保留背景。
- **Mac 多屏与桌面**　切到另一块屏幕时，原屏上无遮挡的主窗口可继续播放。滑动切换桌面时，背景随原窗口留在所属桌面，减少副屏上的黑影。
- **Mac 最小化与还原**　适配程序坞的「神奇效果」和「缩放效果」。收起时背景快速淡出，短时间还原会复用播放器。持续收起约 2 秒后释放播放器并保留进度。还原时等窗口位置稳定后淡入，手动暂停状态保持不变。
- **Windows 窗口切换**　同屏切走时背景定格，原窗口露出的部分仍保留画面。系统文件面板和其他应用按窗口顺序遮挡背景。焦点移到另一屏时，无遮挡的主窗口可继续播放。开场只在前台播放。
- **Windows 最小化与还原**　收起窗口或切到其他虚拟桌面时隐藏背景，短时间还原复用播放器，约 2 秒后释放播放器并保留进度。还原时等窗口位置稳定后再淡入。关闭管理器设置页会驻留系统托盘，双击图标可重新打开，右键可全部暂停或退出。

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

规则测试可在装有 .NET 10 SDK 的 Mac 上独立运行。测试用模拟窗口和时钟检查选窗、定位失败重试、遮挡和进度恢复。实际窗口顺序、鼠标穿透、视频解码与动画流畅度仍需在 Windows 桌面上验证。调试结束后从托盘退出，避免第二次启动只唤回旧实例。

### Windows 真机首轮验证

1. 绑定一个普通桌面程序。分别试播开场、完整背景、尾帧和末段，保存后重启管理器，核对路径和透明度。
2. 彻底退出并重新打开目标程序。检查开场只播放一次、点击能跳过、随后可正常输入和滚动。再从托盘恢复，检查不会自动重播。
3. 用管理器遮住部分主窗口，交替点击任务栏图标和窗口边缘切回。打开文件选择框，检查背景只出现在原窗口露出的区域，面板仍可正常点击。启用「仅主窗口」后，独立查看器不能接管背景。原主窗口销毁后，同一进程新建的唯一主窗应能重新显示背景。
4. 在两块屏幕分别打开绑定应用，切换焦点时检查另一屏无遮挡的背景能否继续播放。拖动遮挡窗、跨屏移动和最大化时检查边缘，特别留意 100% 与 150% 混合缩放。修改一个绑定时，另一应用不应重播。
5. 用容易辨认进度的视频，分别在最小化后立即还原、等待 3 秒再还原，检查是否续播、是否留有矩形残影。切换虚拟桌面时背景不应跟过去。全部暂停后切窗或还原，背景须等到选择「全部继续」才重新出现。
6. 检查托盘的暂停、恢复和退出。退出后检查浮层和播放器是否已释放。需要验证登录启动时，先把程序放到固定目录，再切换登录项并核对系统状态。

### 构建 Windows x64 包

从仓库根目录运行以下 PowerShell 命令。生成的 ZIP 含自带 .NET 运行环境的单个 `AppSplashStudio.exe`，未做 Windows 代码签名。解压到固定目录后再启动。仅运行这个包无需安装开发工具。

```powershell
$build = Join-Path $env:TEMP ("AppSplashStudio-" + [guid]::NewGuid())
dotnet publish windows/AppSplashStudio.csproj -c Release --artifacts-path $build -p:StudioPackage=true
```

## 从源码构建 macOS 版

构建下载版对应的源码时，请选用 [`v0.3.0-build.16`](https://github.com/penghaili00/app-splash-studio/tree/v0.3.0-build.16) 标签。参与开发时使用 [`release_1.0`](https://github.com/penghaili00/app-splash-studio/tree/release_1.0) 分支。最低部署目标为 macOS 13。构建需要 Xcode 或 Xcode 命令行工具，脚本按当前 Mac 的处理器架构构建。

```bash
git clone --branch v0.3.0-build.16 --depth 1 https://github.com/penghaili00/app-splash-studio.git
cd app-splash-studio
```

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

# 使用当前程序坞动画检查收起、快速还原、长时间最小化和手动暂停
# 分别选择「神奇效果」和「缩放效果」各运行一次，脚本不会更改系统偏好
bash macos/test.sh "$test_dir" minimize

# 按终端提示手动切到相邻桌面，再切回测试窗口
bash macos/test.sh "$test_dir" spaces

# 使用真实测试窗口检查开场、穿透、遮挡和缩放，并运行预览测试
# 接入第二块显示器时还会检查跨屏移动和焦点切换
bash macos/test.sh "$test_dir" flow
```

## 本地数据与卸载

两端只记录本机的绑定与素材引用，不同步用户设置。移动文件后可能需要重新选择。移除绑定不会删除原应用或视频。窗口匹配不读取屏幕图像、窗口标题或聊天内容。

- **macOS**　设置与备份位于 `~/Library/Application Support/App Splash Studio/`。若要清除设置，选择齿轮菜单里的「清除设置并退出…」，再把管理器移到废纸篓。
- **Windows**　设置位于 `%LOCALAPPDATA%\App Splash Studio\settings.json`，上一次保存的副本为同目录的 `previous.json`。关闭「登录时启动」后从托盘退出，再移除程序。若要清除绑定，可删除这两个设置文件。配置损坏时先保留原文件，再按需从备份恢复。

## 打包与贡献

两端在 [`release_1.0`](https://github.com/penghaili00/app-splash-studio/tree/release_1.0) 分支共同开发，使用同一份[播放规则与提示](shared/Playback.json)。窗口、界面、播放器及本机设置由两个平台分别实现。下载版的源码以对应的发布标签为准。

各平台独立打包，通过 [GitHub Releases](https://github.com/penghaili00/app-splash-studio/releases) 发布。更新下载链接时请同时核对标签、文件名和 ZIP 校验值。压缩包和私人素材不放入 Git。

- `App-Splash-Studio-macOS-arm64.zip`
- `App-Splash-Studio-Windows-x64.zip`

欢迎通过 [Issues](https://github.com/penghaili00/app-splash-studio/issues) 反馈系统版本、目标应用版本、显示器数量及缩放、复现步骤和预期效果。不要上传个人设置文件或私人素材。贡献代码可从个人分叉向 `release_1.0` 发起拉取请求，直接推送到官方仓库需要写入权限。

项目代码的开源许可证尚未确定。仓库不附带开场视频或背景素材，请使用自己制作或已获授权的内容。代码许可与素材授权分别处理。

## 支持作者

如果你喜欢 App Splash Studio，欢迎请我喝杯可乐 🥤

<p align="center">
  <a href=".github/assets/wechat-reward.jpg"><img src=".github/assets/wechat-reward.jpg" width="360" alt="Cola 的微信赞赏码，点击查看原图"></a>
  <br>
  微信扫一扫 · 点击图片查看原图
</p>

赞赏完全自愿。谢谢你支持我继续维护 Mac 和 Windows 版。
