import SwiftUI
import ServiceManagement

@MainActor
final class PanelState: ObservableObject {
    enum Page { case applications, windows }
    @Published var page: Page = .applications
    @Published var settings = false
    @Published var expanded = false
    @Published var pinned: [String]?
    @Published var query = ""
    @Published var quickTime = UserDefaults.standard.bool(forKey: "quickTimeEnabled") {
        didSet { UserDefaults.standard.set(quickTime, forKey: "quickTimeEnabled") }
    }
    var resize: ((CGFloat) -> Void)?
    func closeSearch() { query = ""; pinned = nil; expanded = false }
}

enum PrivacyPane {
    static func open(automation: Bool = false) {
        let key = automation ? "Privacy_Automation" : "Privacy_ScreenCapture"
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(key)") {
            NSWorkspace.shared.open(url)
        }
    }
}

struct MixerPanel: View {
    static let width: CGFloat = 296
    @ObservedObject var model: MixerModel
    @ObservedObject var chrome: ChromeWindows
    @ObservedObject var movies: QuickTimeWindows
    @ObservedObject var state: PanelState
    @State private var oldMovieVolumes = [Int: Int]()
    @FocusState private var searchFocused: Bool

    private var canReset: Bool { !model.levels.isEmpty || chrome.hasChanges || movies.hasChanges }
    private var needsPermission: Bool { !model.failures.isEmpty || !model.waiting.isEmpty }
    private var rows: [MixerApp] {
        if let pinned = state.pinned { return pinned.compactMap { id in model.apps.first { $0.id == id } } }
        let relevant = model.apps.filter { $0.isPlaying || model.level($0.id) < 100 }
        if !relevant.isEmpty { return Array(relevant.prefix(4)) }
        // Prefer apps with audio clients when nothing is currently playing.
        let withAudio = model.apps.filter { !$0.processIDs.isEmpty }
        return Array((withAudio + model.apps.filter { $0.processIDs.isEmpty }).prefix(3))
    }

    var height: CGFloat {
        if state.settings { return 336 }
        if state.page == .windows {
            if !chrome.connected || !state.quickTime || movies.error != nil { return 314 }
            return min(344, 174 + CGFloat(chrome.windows.count + movies.windows.count) * 38)
        }
        let count = state.expanded ? min(6, max(rows.count + 1, model.apps.count)) : max(1, rows.count)
        return 86 + CGFloat(count) * 38 + (state.expanded ? 32 : 0) + (needsPermission ? 31 : 0)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if state.settings {
                MixerSettings(model: model, chrome: chrome, movies: movies, state: state)
            } else if state.page == .applications {
                applicationList
            } else {
                windowList
            }
            footer
            if state.page == .applications && !state.settings && state.expanded {
                additionalApplications
            }
        }
        .frame(width: Self.width, height: height, alignment: .topLeading)
        // During a resize, the window and content can be different heights.
        // Keep the header in the same place and reveal the extra rows below.
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
        .clipped()
        .onChange(of: height, initial: true) { _, h in state.resize?(h) }
        .onChange(of: state.page) { _, page in
            if page == .windows && state.quickTime { movies.refresh() }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            if state.settings {
                RoundButton(symbol: "chevron.left", name: "返回") { state.settings = false }
                Text("声部设置").font(.system(size: 13, weight: .semibold))
                Spacer()
            } else {
                Text(state.page == .applications ? "应用音量" : "窗口音量")
                    .font(.system(size: 13, weight: .semibold)).help(model.output)
                Spacer()
                Button {
                    state.closeSearch()
                    state.page = state.page == .applications ? .windows : .applications
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: state.page == .applications ? "macwindow.on.rectangle" : "square.grid.2x2")
                        Text(state.page == .applications ? "窗口" : "应用")
                    }
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 9).frame(height: 24)
                    .background(.primary.opacity(0.055), in: Capsule())
                }.buttonStyle(.plain)
                RoundButton(symbol: "gearshape", name: "声部设置") {
                    state.closeSearch()
                    state.settings = true
                }.keyboardShortcut(",", modifiers: .command)
            }
        }.padding(.leading, 18).padding(.trailing, 15).padding(.top, 5).frame(height: 44)
    }

    private var footer: some View {
        HStack(spacing: 6) {
            if state.settings {
                Button("退出声部") { NSApp.terminate(nil) }.keyboardShortcut("q", modifiers: .command)
            } else if state.page == .applications {
                Button {
                    if state.expanded {
                        state.closeSearch()
                    } else {
                        state.pinned = rows.map(\.id)
                        state.expanded = true
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(state.expanded ? "收起应用列表" : "所有应用（\(model.apps.count)）")
                        Image(systemName: state.expanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9, weight: .bold))
                    }.frame(height: 28).contentShape(Rectangle())
                }.keyboardShortcut("f", modifiers: .command)
            } else {
                Label("窗口音量受应用音量影响", systemImage: "info.circle").font(.system(size: 10.5))
            }
            Spacer()
            if canReset {
                Button("全部还原") { restoreAll() }.help("恢复原声并清除应用音量设置")
            } else if state.page == .applications && !state.settings {
                Text(model.output).font(.system(size: 11)).lineLimit(1).truncationMode(.middle)
            }
        }.buttonStyle(.plain).font(.system(size: 11.5, weight: .medium))
        .foregroundStyle(.secondary).padding(.horizontal, 18).padding(.bottom, 5)
        .frame(maxWidth: .infinity).frame(height: 42)
    }

    private var applicationList: some View {
        let apps = rows
        return VStack(spacing: 0) {
            if needsPermission {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(model.failures.isEmpty ? "暂未检测到声音" : "音频连接失败").lineLimit(1)
                        .help(model.failures.values.first ?? "若正在播放，请检查系统录音权限")
                    Spacer(minLength: 0)
                    Button("权限") { PrivacyPane.open() }
                    Button("重试") { model.retry() }
                }.font(.system(size: 11)).controlSize(.small).padding(.horizontal, 15).frame(height: 31)
            }
            if apps.isEmpty {
                Text("打开应用后即可调节")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).frame(height: 38)
            } else {
                ForEach(apps) { app in appRow(app) }
            }
        }.frame(maxWidth: .infinity)
    }

    private var additionalApplications: some View {
        let listed = Set(rows.map(\.id))
        let query = state.query.trimmingCharacters(in: .whitespaces)
        let matching = model.apps.filter { app in
            query.isEmpty || app.name.localizedCaseInsensitiveContains(query) || app.id.localizedCaseInsensitiveContains(query)
        }
        let remaining = matching.filter { !listed.contains($0.id) }
        return VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索应用", text: $state.query).textFieldStyle(.plain)
                    .focused($searchFocused).onAppear { searchFocused = true }.onExitCommand { state.closeSearch() }
                if !state.query.isEmpty {
                    Button { state.query = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain)
                }
            }.font(.system(size: 12)).padding(.horizontal, 10).frame(height: 24)
                .background(.primary.opacity(0.065), in: Capsule())
                .padding(.horizontal, 15).frame(height: 32)
            if remaining.isEmpty {
                Text(query.isEmpty ? "没有其他应用" : (matching.isEmpty ? "没有匹配的应用" : "匹配的应用已在上方显示"))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 0) { ForEach(remaining) { app in appRow(app) } }
                }.id(state.query)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func appRow(_ app: MixerApp) -> some View {
        let failed = model.failures[app.id] != nil
        return LevelRow(icon: app.icon, name: app.name, note: failed ? "未接入" : "",
            warning: failed || model.waiting.contains(app.id), playing: app.isPlaying, value: model.level(app.id),
            set: { model.set(app.id, $0) }, mute: { model.toggleMute(app.id) },
            edit: { dragging in
                if !state.expanded { state.pinned = dragging ? rows.map(\.id) : nil }
                model.edit(app.id, dragging: dragging)
            })
    }

    private var windowList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                group("Google Chrome")
                ForEach(chrome.windows) { row in
                    LevelRow(icon: icon("com.google.Chrome"), name: "窗口 \(row.number)\(row.info.active ? " · 当前" : "")",
                             note: "\(row.info.tabs) 个标签页", playing: row.info.playing,
                             value: row.volume, set: { chrome.set(row.id, $0) }, mute: { chrome.toggleMute(row) })
                }
                if chrome.windows.isEmpty {
                    if chrome.connected {
                        helper("在普通 Chrome 窗口播放网页音视频即可。")
                    } else {
                        ChromeGuide(chrome: chrome)
                    }
                }
                group("QuickTime Player")
                if state.quickTime {
                    ForEach(movies.windows) { movie in
                        let v = movie.muted ? 0 : movie.volume
                        LevelRow(icon: icon("com.apple.QuickTimePlayerX"), name: movie.name,
                                 playing: movie.playing, value: v,
                                 set: { movies.setVolume(id: movie.id, volume: $0) },
                                 mute: {
                                     if v > 0 { oldMovieVolumes[movie.id] = v }
                                     let previous = oldMovieVolumes[movie.id] ?? (movie.volume > 0 ? movie.volume : 100)
                                     movies.setVolume(id: movie.id, volume: v == 0 ? previous : 0)
                                 })
                    }
                    if let error = movies.error {
                        helper(error)
                        HStack {
                            Button("自动化权限") { PrivacyPane.open(automation: true) }
                            Button("重试") { movies.refresh() }
                        }.controlSize(.small).padding(.leading, 17)
                    } else if movies.windows.isEmpty {
                        helper("请在 QuickTime Player 中打开影片或音频文件。")
                    }
                } else {
                    Button("启用 QuickTime 分窗") {
                        state.quickTime = true
                        movies.refresh()
                    }.controlSize(.small).padding(.leading, 17).padding(.bottom, 6)
                }
            }
        }
    }

    private func group(_ title: String) -> some View {
        Text(title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary)
            .padding(.horizontal, 17).frame(height: 25)
    }
    private func icon(_ id: String) -> NSImage? { model.apps.first { $0.id == id }?.icon }
    private func restoreAll() {
        chrome.restoreAll()
        movies.restoreAll()
        oldMovieVolumes.removeAll()
        model.restoreAll()
    }
}

private func helper(_ text: String) -> some View {
    Text(text).font(.system(size: 11.5)).foregroundStyle(.secondary)
        .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 17).padding(.bottom, 7)
}

private struct ChromeGuide: View {
    @ObservedObject var chrome: ChromeWindows
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            helper("按窗口调节网页音视频。可选扩展需要网页访问权限，仅在本机传递窗口状态。")
            HStack {
                Button(chrome.enabled ? "显示扩展文件夹" : "准备 Chrome 扩展") { chrome.prepare() }
                if chrome.enabled {
                    Button("断开") { chrome.disable() }.buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }.controlSize(.small).padding(.leading, 17).padding(.bottom, 7)
            if let status = chrome.status { helper(status) }
            helper("在 chrome://extensions 开启开发者模式，点「加载已解压的扩展程序」，选择访达中显示的 ChromeWindows 文件夹。")
        }
    }
}
private struct MixerSettings: View {
    @ObservedObject var model: MixerModel
    @ObservedObject var chrome: ChromeWindows
    @ObservedObject var movies: QuickTimeWindows
    @ObservedObject var state: PanelState
    @State private var login = false
    @State private var loginIssue: String?
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                setting("记住应用音量", isOn: $model.remember)
                setting("登录时自动启动", isOn: Binding(get: { login }, set: setLogin))
                if let message = loginIssue { helper(message) }
                setting("QuickTime 分窗", isOn: Binding(get: { state.quickTime }, set: { flag in
                    state.quickTime = flag
                    if flag { movies.refresh() } else { movies.stop() }
                }))
                if chrome.enabled {
                    HStack {
                        Text("Chrome 分窗")
                        Spacer()
                        Button("重新准备") { chrome.prepare() }
                        Button("断开") { chrome.disable() }
                    }.padding(.horizontal, 16).padding(.vertical, 6)
                }
                Divider().padding(.horizontal, 16).padding(.vertical, 6)
                Text("应用音量").font(.headline).padding(.horizontal, 16).padding(.vertical, 6)
                helper("拖动滑块即可调节，点喇叭可静音或取消静音。右键可选 100% 恢复原声。尚未播放的应用会在检测到输出后生效。")
                helper("首次调节时请允许系统录音。声部只在本机实时处理声音，不保存录音。退出后应用恢复原声。")
                HStack {
                    Button("打开录音权限") { PrivacyPane.open() }
                    Button("重新连接音频") { model.retry() }
                }.padding(.leading, 10).padding(.bottom, 12)
            }
        }
        .onAppear { login = SMAppService.mainApp.status == .enabled }
    }

    private func setting(_ name: String, isOn: Binding<Bool>) -> some View {
        HStack {
            Text(name)
            Spacer()
            Toggle(name, isOn: isOn).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }.padding(.horizontal, 16).frame(height: 32)
    }

    private func setLogin(_ enabled: Bool) {
        loginIssue = nil
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            if SMAppService.mainApp.status == .requiresApproval {
                loginIssue = "请在系统设置的「通用 → 登录项与扩展」中允许声部。"
                SMAppService.openSystemSettingsLoginItems()
            }
        } catch { loginIssue = "无法修改登录项，\(error.localizedDescription)" }
        login = SMAppService.mainApp.status == .enabled
    }
}
