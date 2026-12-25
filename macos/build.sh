#!/bin/bash
# 使用方法：bash macos/build.sh 绝对路径的构建目录 [--zip]。每次输出独立本地包，不覆盖正在使用的版本。
set -euo pipefail
src="$(cd "$(dirname "$0")" && pwd)"
out="$1"
[[ "$out" == /* && "$out/" != "$src/"* ]] || { echo "请指定工程外的构建目录"; exit 2; }
mkdir -p "$out"/{Cache,Temp}
cd "$out"
export TMPDIR=./Temp/
run="$(mktemp -d "$out/build.XXXXXXXX")"
# 暂存时不使用 .app 后缀，避免同步工具在签名中途给包根目录写入 Finder 属性。
app="$run/LocalBundle"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$run/Studio.iconset"
compiler="$(xcrun --find swiftc)"
options=(-sdk "$(xcrun --show-sdk-path)" -target "$(uname -m)-apple-macosx13.0" -module-cache-path "$out/Cache")
# 图标工具和工程里的测试程序不进入用户运行包。
"$compiler" "${options[@]}" "$src/Icon.swift" -o "$run/MakeIcon"
"$run/MakeIcon" "$run/Studio.iconset"
iconutil -c icns -o "$app/Contents/Resources/Studio.icns" "$run/Studio.iconset"
# 两个平台读取相同的规则，资源必须在签名前就位。
cp "$src/../shared/Playback.json" "$app/Contents/Resources/Playback.json"
cp "$src/Info.plist" "$app/Contents/Info.plist"
plutil -lint "$app/Contents/Info.plist"
"$compiler" "${options[@]}" -O -whole-module-optimization -parse-as-library "$src"/Sources/*.swift -o "$app/Contents/MacOS/SplashStudio"
# 仅对新生成的包执行本机临时签名，不访问开发者证书或发布服务。
codesign --force --sign - "$app"
codesign --verify --strict "$app"
mv "$app" "$run/App Splash Studio.app"
codesign --verify "$run/App Splash Studio.app"
if [[ "${2:-}" == "--zip" ]]; then
    # 仅压入签名后的应用，退出时收起临时 .app，避免搜索到重复的开发版本。
    cd "$run"
    trap 'mv "App Splash Studio.app" LocalBundle' EXIT
    archive="App-Splash-Studio-macOS-$(uname -m).zip"
    zip -Xqr "$archive" "App Splash Studio.app"
    unzip -tq "$archive"
    echo "$run/$archive"
else
    echo "$run/App Splash Studio.app"
fi
