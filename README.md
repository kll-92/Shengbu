<div align="center">
  <img src="docs/icon.png" alt="声部图标" width="88">
  <h1>声部 · Shengbu</h1>
  <p>在 Mac 菜单栏分别调节每个应用的音量，系统总音量保持不变。</p>
  <p><strong>Apple Silicon · macOS 14.2 及以上</strong></p>
  <p><a href="#终端一键安装"><strong>终端一键安装</strong></a>　·　<a href="https://github.com/kll-92/Shengbu/releases/download/v1.0.1/Shengbu-1.0.1-macOS-arm64.zip"><strong>下载 v1.0.1</strong></a>　·　<a href="https://github.com/kll-92/Shengbu/releases">版本记录</a>　·　<a href="#安装与使用">安装与使用</a></p>
  <img src="docs/panel.png" width="400" alt="声部菜单栏面板，音乐设为 30%，Safari 浏览器设为 75%，QuickTime Player 静音">
  <p><sub>使用声部的界面代码和示例音量渲染。实际背景随桌面和系统外观变化。</sub></p>
</div>

一边听歌一边看教程时，可以把音乐调到 30%，让浏览器保持原音量。只想临时关闭某个应用的声音，点一下它的图标就能静音，再点一次恢复之前的音量。

## 终端一键安装

在 Apple 芯片 Mac 上打开「终端」，复制下面一行并按回车。要求 macOS 14.2 及以上，无需 `sudo`、Homebrew 或 Xcode。

```bash
(set -o pipefail && /usr/bin/curl -qfsSL https://raw.githubusercontent.com/kll-92/Shengbu/main/install.sh | /bin/bash)
```

[安装脚本](install.sh)会下载 v1.0.1，核对 SHA-256、应用标识、版本和签名，安装到 `~/Applications/声部.app` 后自动打开。点击菜单栏的三根滑杆即可调音。首次调整正在播放的应用时，请按 macOS 提示允许系统录音。

- **重复安装**　若已安装同一份应用，脚本会直接打开它，保留现有设置。也会识别手动安装在 `/Applications` 的相同版本。
- **更新旧版**　如果旧版正在运行，请先右键点顶栏图标并选择「退出声部」。更新个人应用目录中的旧版时会保留备份并打印位置。脚本不会覆盖其他应用、不同的同版本构建或更高版本。
- **安装前检查**　该命令会执行本仓库的脚本。可以先阅读[脚本全文](install.sh)或选择[手动安装](#安装与使用)。应用采用本地临时签名，尚未经过 Apple 公证。脚本不更改系统安全设置，也不会自动授予权限。

## 能调哪些声音

| 使用场景 | 控制范围 | 如何启用 |
| --- | --- | --- |
| 分别调节音乐、浏览器、聊天软件等 | 每个应用一条音量条，同一应用的多个音频进程会尽量合并 | 首次调节正在播放的应用时，允许系统录音 |
| 同时打开多个 QuickTime 影片 | 每个影片窗口独立调节 | 在「窗口」中启用 QuickTime 分窗，允许自动化控制 |
| 用不同 Chrome 窗口播放视频 | 每个普通窗口单独调节，同一窗口的标签页一起变化 | 安装[随附的可选扩展](#chrome-分窗) |

声部使用 [Core Audio 进程音频接口](https://developer.apple.com/documentation/coreaudio/capturing-system-audio-with-core-audio-taps)。多个窗口共用同一音频进程时，通用音量条会一起调节这些窗口。QuickTime 和 Chrome 的分窗功能各自通过应用接口实现。

## 系统兼容性

**v1.0.1 的下载包适用于 Apple 芯片 Mac（arm64），最低部署版本为 macOS 14.2。** 可以从苹果菜单  →「关于本机」查看芯片和系统版本。

| macOS 版本 | 面板效果与验证情况 |
| --- | --- |
| 14.1 及更早 | 不支持，低于应用的最低部署版本 |
| Sonoma 14.2 至 14.x、Sequoia 15.x | 使用系统磨砂背景，尚未在这些版本上实机测试 |
| Tahoe 26.x | 使用原生 [NSGlassEffectView](https://developer.apple.com/documentation/appkit/nsglasseffectview) 玻璃效果，尚未在此版本上实机测试 |
| 27 及以上 | 使用原生玻璃效果。在 macOS 27.3 的 Apple 芯片 Mac 上验证过启动、应用识别和面板展开收起 |

当前下载包未包含 Intel（x86_64）架构。构建脚本按当前机器的架构编译，Intel Mac 上的构建和运行尚未验证。

## 安装与使用

如果已经通过终端安装，从第 2 步开始。

1. 在 [Releases](https://github.com/kll-92/Shengbu/releases/latest) 下载 `Shengbu-1.0.1-macOS-arm64.zip`，解压后把 `声部.app` 移到「应用程序」。
2. 打开声部，点击屏幕顶部菜单栏里的三根竖向滑杆。声部不占用程序坞图标。
3. 播放一段音频，拖动该应用的白色音量条。首次使用时按系统提示允许系统录音。
4. 点「所有应用」在下方展开列表并搜索。也可以预先设置尚未播放的应用，检测到音频输出后生效。

> **签名说明**　下载包采用本地临时签名（ad hoc），未经过 Apple 公证。macOS 可能阻止直接打开。请先确认来源并比对发布页提供的 SHA-256 校验值，也可以[从源码构建](#从源码构建)。

| 操作 | 效果 |
| --- | --- |
| 拖动音量条 | 在 0–100% 之间缩放应用的原始音频信号，100% 恢复原声 |
| 点应用图标或喇叭 | 静音或恢复原来的音量 |
| 右键点音量条 | 快速选择 25%、50%、75% 或 100% |
| 点齿轮 | 设置是否记住应用音量，或开启登录时自动启动。默认记住音量，默认关闭自启 |
| 右键点顶栏图标 | 全部还原或退出。全部还原会清除已保存的音量，正常退出会释放音频通道 |

绿色小点表示应用有活动的输出流，静音数据也可能让它亮起。应用和窗口音量会叠加，例如应用设为 50%，Chrome 窗口也设为 50%，该窗口网页音频的信号幅度约为原来的 25%。

## 权限与隐私

- **系统录音**　声部在本机实时接收所选应用的输出，调整幅度后送回系统默认输出设备。不保存录音，不上传音频，无需麦克风权限。
- **QuickTime 自动化**　仅在启用分窗后使用。声部读取影片窗口的名称、播放和音量状态，直接调整影片音量。全部还原或正常退出时会尝试恢复原始设置。
- **Chrome 网页访问**　扩展在网页内操作 HTML 音视频元素，仅向本机助手发送窗口编号、标签页数量、播放状态和当前窗口标记，不发送标题、网址或网页内容。

### Chrome 分窗

适用于 Google Chrome 105 及以上的普通 HTTP/HTTPS 网页。无痕窗口、受限制页面、仅使用 Web Audio 的网页及部分自定义播放器可能无法调节。

1. 在声部选择「窗口 → 准备 Chrome 扩展」。访达会选中 `ChromeWindows` 文件夹。
2. 在 Chrome 打开 `chrome://extensions`，启用「开发者模式」，点「加载已解压的扩展程序」，选择上一步的文件夹。
3. 切换到要调整的 Chrome 窗口，再打开声部的「窗口」页。「当前」标记最近聚焦的普通窗口。

可在安装前查看[扩展源码](ChromeWindows)和[本机通信助手](ChromeHost/main.swift)。移动声部后，需要从新位置重新准备扩展。停用时先在声部设置中点「断开」，再从 Chrome 的扩展管理页移除扩展。

<details>
<summary>扩展和本机通信配置保存在哪里？</summary>

- 扩展目录为 `~/Library/Application Support/声部/ChromeWindows`
- Chrome 本机通信配置为 `~/Library/Application Support/Google/Chrome/NativeMessagingHosts/local.shengbu.mixer.json`

</details>

## 调节后没有声音或音量没变化

1. 点「全部还原」恢复原声，确认播放器自身和系统输出正常。
2. 到「系统设置 → 隐私与安全 → 录屏与系统录音」检查声部的系统录音权限。不同系统版本的栏目名称可能有所不同。
3. 回到声部设置点「重新连接音频」。若系统提示重新打开应用，请退出后重启。
4. 检查应用是否使用系统默认输出设备。应用单独指定其他输出设备时，调节可能无效。新进程启动时，极短的提示音也可能在接入前以原音量播放。

## 从源码构建

在 Mac 上准备包含 macOS 26 或更新 SDK 的 Xcode 或 Command Line Tools。构建时需要新版 SDK 来编译玻璃效果，运行时会按系统版本选择界面。

```bash
git clone https://github.com/kll-92/Shengbu.git
cd Shengbu
./build.sh
open "build/声部.app"
```

运行 `./test.sh` 可检查音频增益、静音还原、进程变更、输出设备切换、QuickTime 模拟事件和 Chrome 原生消息传输。安装 Node.js 后还会运行模拟网页测试。若已启用 Chrome 分窗，请先退出声部，避免占用测试所需的本机消息端口。

要单独测试安装流程，先下载发布页的应用 ZIP，再执行 `./Tests/InstallTests.sh "$HOME/Downloads/Shengbu-1.0.1-macOS-arm64.zip"`。测试在临时个人目录中进行，模拟下载和启动，不替换现有应用。

这些自动化测试不会申请录音权限或安装扩展。真实应用的播放效果、QuickTime 授权和 Chrome 网页兼容性仍需在相应环境中验证。
