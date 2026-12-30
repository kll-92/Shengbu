#!/bin/bash
# Shengbu · macOS terminal installer. Compatible with the system Bash 3.2.
# Keep the release, build number and pinned SHA-256 in sync.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin

readonly VERSION=1.0.1 BUILD=2
readonly SHA256=4968b60ea63ee56657ed587ad6ed517430b50911ca049e95c83452c9cf8ce54d
readonly URL="https://github.com/kll-92/Shengbu/releases/download/v$VERSION/Shengbu-$VERSION-macOS-arm64.zip"
readonly BUNDLE=local.shengbu.mixer
readonly APP=声部.app

fail() { printf '声部安装失败：%s\n' "$*" >&2; exit 1; }
info() { printf '%s\n' "$*"; }

check_platform() {
    [[ $(uname -s) == Darwin ]] || fail "仅支持 macOS。"
    if [[ $(uname -m) != arm64 && $(sysctl -n hw.optional.arm64 2>/dev/null || true) != 1 ]]; then
        fail "此版本需要 Apple 芯片，暂不提供 Intel 安装包。"
    fi
    local os major minor
    os=$(SYSTEM_VERSION_COMPAT=0 sw_vers -productVersion)
    IFS=. read -r major minor _ <<< "$os"
    [[ $major =~ ^[0-9]+$ && $minor =~ ^[0-9]+$ ]] || fail "无法识别系统版本 ${os}。"
    (( 10#$major > 14 || (10#$major == 14 && 10#$minor >= 2) )) ||
        fail "当前为 macOS ${os}，需 macOS 14.2 或更高版本。"
    (( EUID != 0 )) || fail "请用当前用户运行，无需 sudo。"
    [[ ${HOME:-} == /* && $HOME != / && -d $HOME ]] || fail "未找到用户个人目录。"
}

bundle_value() {
    plutil -extract "$2" raw -o - "$1/Contents/Info.plist" 2>/dev/null
}

valid_bundle() {
    local path=$1
    [[ -d "$path" && ! -L "$path" &&
       -x "$path/Contents/MacOS/Shengbu" &&
       -x "$path/Contents/MacOS/ShengbuChromeHost" &&
       $(bundle_value "$path" CFBundleIdentifier) == "$BUNDLE" &&
       $(bundle_value "$path" CFBundleExecutable) == Shengbu ]] &&
       codesign --verify --deep --strict -R="identifier \"$BUNDLE\"" "$path"
}

fetch_release() {
    curl -q --proto '=https' --proto-redir '=https' -fsSL --retry 2 \
        --connect-timeout 15 --max-time 120 -o "$1" "$URL" ||
        fail "无法从 GitHub 下载安装包。请检查网络后重试。"
}

cleanup() {
    # Only remove the private staging directory. Never discard a previous app.
    if [[ -n ${stage:-} && -d $stage ]]; then
        if [[ -d "$stage/previous" && ! -e $dest && ! -L $dest ]]; then
            mv "$stage/previous" "$dest" || true
        fi
        if [[ -d "$stage/previous" ]]; then
            info "旧版保留在 $stage/previous"
        else
            rm -rf -- "$stage"
        fi
    fi
    if [[ ${locked:-0} == 1 ]]; then rmdir "$lock" || true; fi
}

main() {
    local launch=1 archive actual candidate old_build backup
    if [[ ${1:-} == --no-open ]]; then launch=0; shift; fi
    [[ $# == 0 ]] || fail "用法：bash install.sh [--no-open]"
    check_platform
    umask 077
    parent="$HOME/Applications"
    dest="$parent/$APP"
    [[ ! -L $parent && ! -L $dest ]] || fail "安装位置是符号链接，已停止以保护原文件。"
    mkdir -p "$parent"
    lock="$parent/.shengbu-install.lock"
    stage=
    locked=0
    trap cleanup EXIT
    trap 'exit 1' INT TERM HUP
    mkdir "$lock" 2>/dev/null || fail "已有安装正在运行，或无法写入 ${parent}。"
    locked=1
    stage=$(mktemp -d "$parent/.shengbu.XXXXXXXX")
    archive="$stage/release.zip"
    candidate="$stage/unpacked/$APP"
    info "正在下载声部 ${VERSION}（Apple Silicon）…"
    fetch_release "$archive"
    actual=$(shasum -a 256 < "$archive")
    [[ ${actual%% *} == "$SHA256" ]] || fail "安装包 SHA-256 不匹配，已停止。"
    ditto -x -k "$archive" "$stage/unpacked" || fail "无法解压安装包。"
    valid_bundle "$candidate" &&
        [[ $(bundle_value "$candidate" CFBundleShortVersionString) == "$VERSION" &&
           $(bundle_value "$candidate" CFBundleVersion) == "$BUILD" ]] ||
        fail "应用标识、签名或版本校验失败。"
    info "安装包校验通过。"

    # Reuse an identical copy installed manually in /Applications, but never
    # replace a system-wide app or another developer's local build.
    if [[ ! -e $dest && -e "/Applications/$APP" ]]; then
        dest="/Applications/$APP"
    fi
    if [[ -e $dest || -L $dest ]]; then
        valid_bundle "$dest" || fail "$dest 已存在且无法验证，已保留原文件。"
        old_build=$(bundle_value "$dest" CFBundleVersion) || fail "无法确定已安装版本。"
        [[ $old_build =~ ^[0-9]{1,9}$ ]] || fail "未知的构建号，已保留原文件。"
        if diff -qr "$candidate" "$dest" >/dev/null; then
            info "声部 $VERSION 已安装，保留现有应用和设置。"
        else
            [[ $dest == "$parent/$APP" ]] || fail "已检测到系统级安装。请在「应用程序」中手动更新，避免安装两份。"
            (( 10#$old_build < BUILD )) || fail "本机为更新版本或不同的同版本构建，已保留原文件。"
            if pgrep -x -U "$UID" Shengbu >/dev/null; then
                fail "请右键点顶栏图标，选择「退出声部」，再运行同一条命令更新。"
            fi
            backup=$(mktemp -d "$parent/.shengbu-backup.XXXXXXXX")
            mv "$dest" "$stage/previous"
            mv "$candidate" "$dest"
            mv "$stage/previous" "$backup/声部-$old_build.app.backup"
            info "旧版已备份至 $backup/声部-$old_build.app.backup"
        fi
    else
        mv "$candidate" "$dest"
    fi
    info "安装位置：$dest"
    if (( launch )); then
        open "$dest" --args --show || {
            info "声部已安装，但 macOS 未能打开它。请通过访达检查系统提示。" >&2
            exit 1
        }
        info "请点击菜单栏的三根滑杆。首次调节正在播放的应用时，按系统提示允许系统录音。"
    fi
}

# Do not begin installation until the entire function has been read.
main "$@"
