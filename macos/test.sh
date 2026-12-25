#!/bin/bash
# 使用方法：bash macos/test.sh 绝对路径的临时目录 [flow|editor|exit|switching|spaces|minimize]。除 editor 外的图形测试会短暂显示自建窗口。
set -euo pipefail
src="$(cd "$(dirname "$0")" && pwd)"
out="$1"
[[ "$out" == /* && "$out/" != "$src/"* ]] || { echo "请指定工程外的临时目录"; exit 2; }
mkdir -p "$out"/{Cache,Temp}
cd "$out"
# Swift 驱动使用本地套接字，临时文件名不能超过系统长度限制。
export TMPDIR=./Temp/
# 命令行测试从可执行文件所在目录读取与安装包相同的规则。
cp "$src/../shared/Playback.json" "$out/Playback.json"
compiler="$(xcrun --find swiftc)"
options=(-sdk "$(xcrun --show-sdk-path)" -target "$(uname -m)-apple-macosx13.0" -module-cache-path "$out/Cache" -parse-as-library)
"$compiler" "${options[@]}" "$src/Sources/Rules.swift" "$src/Sources/Preferences.swift" "$src/Tests/RulesTests.swift" -o RulesTests
./RulesTests
if [[ "${2:-}" != flow && "${2:-}" != editor && "${2:-}" != exit && "${2:-}" != switching && "${2:-}" != spaces && "${2:-}" != minimize ]]; then exit 0; fi
# 独立目录与测试标识隔离素材、动作和启动会话，不安装任何应用。
run="$(mktemp -d "$out/run.XXXXXXXX")"
app="$run/FixtureBundle"
mkdir -p "$app/Contents/MacOS"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleName</key><string>WindowSample</string>
<key>CFBundleExecutable</key><string>WindowSample</string>
<key>CFBundleIdentifier</key><string>local.splashstudio.fixture</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
</dict></plist>
PLIST
"$compiler" "${options[@]}" "$src/Tests/TestWindow.swift" -o "$app/Contents/MacOS/WindowSample"
# 先对临时目录签名，验证后再改扩展名，避免同步工具附加 Finder 属性。
codesign --force --sign - "$app"
codesign --verify --strict "$app"
mv "$app" "$run/WindowSample.app"
"$compiler" "${options[@]}" "$src"/Sources/{Rules,Preferences,Media,WindowSource,Monitor,Studio,StudioView,Preview}.swift "$src/Tests/MacFlow.swift" "$src/Tests/EditorFlow.swift" -o MacFlow
./MacFlow "$run" "--$2"
