import SwiftUI
import AppKit

struct RoundButton: View {
    let symbol: String
    let name: String
    var onTap: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: onTap) {
            Image(systemName: symbol).font(.system(size: 13, weight: .medium))
                .foregroundStyle(.primary.opacity(0.8))
                .frame(width: 24, height: 24)
                .background(.primary.opacity(hover ? 0.12 : 0.055), in: Circle())
                .contentShape(Circle())
        }.buttonStyle(.plain).onHover { hover = $0 }.help(name).accessibilityLabel(name)
    }
}

struct LevelRow: View {
    let icon: NSImage?
    let name: String
    var note = ""
    var warning = false
    var playing = false
    let value: Int
    let set: (Int) -> Void
    let mute: () -> Void
    var edit: (Bool) -> Void = { _ in }
    @State private var hovered = false
    @State private var down = false
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var scheme

    private var speaker: String {
        if value == 0 { return "speaker.slash.fill" }
        if value < 34 { return "speaker.wave.1.fill" }
        return value < 68 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
    }

    private var message: String {
        let status = note.isEmpty ? "" : " · " + note
        return "\(name) · \(value)%\(status)"
    }

    var body: some View {
        HStack(spacing: 9) {
            Button(action: mute) {
                Group {
                    if let icon { Image(nsImage: icon).resizable().interpolation(.high) }
                    else { Image(systemName: "macwindow").resizable().scaledToFit().padding(3) }
                }
                .frame(width: 26, height: 26)
                .overlay(alignment: .bottomTrailing) {
                    if playing || warning {
                        Circle().fill(warning ? Color.orange : Color.green)
                            .frame(width: 6, height: 6)
                            .overlay(Circle().stroke(.white.opacity(0.8), lineWidth: 1))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(value == 0 ? "取消\(name)静音" : "静音\(name)")
            .accessibilityLabel(value == 0 ? "取消\(name)静音" : "静音\(name)")
            GeometryReader { proxy in
                let width = max(1, proxy.size.width)
                let fill = width * CGFloat(value) / 100
                ZStack(alignment: .leading) {
                    Capsule().fill(.black.opacity(scheme == .dark ? 0.32 : 0.15))
                    markings.foregroundStyle(.primary.opacity(0.8))
                    markings.foregroundStyle(.black.opacity(0.72))
                        .background(.white)
                        .mask(alignment: .leading) { Rectangle().frame(width: fill) }
                }
                .clipShape(Capsule())
                .overlay(Capsule().strokeBorder(.black.opacity(0.12), lineWidth: 0.65))
                .shadow(color: .black.opacity(0.065), radius: 1, y: 0.7)
                .contentShape(Capsule())
                .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                    let x = event.location.x
                    // The speaker doubles as a mute button. Dragging across it still reaches zero.
                    if !down && event.startLocation.x < 30 && abs(event.translation.width) < 2 { return }
                    if !down { down = true; edit(true) }
                    set(Int((min(1, max(0, x / width)) * 100).rounded()))
                }.onEnded { event in
                    if !down && event.startLocation.x < 30 { mute() }
                    if down { down = false; edit(false) }
                })
                .help(message)
            }
            .frame(height: 24)
            .focusable(true, interactions: .activate).focused($focused).focusEffectDisabled()
            .overlay { if focused { Capsule().stroke(.tint, lineWidth: 1.4) } }
            .onKeyPress(.leftArrow) { set(max(0, value - 5)); return .handled }
            .onKeyPress(.rightArrow) { set(min(100, value + 5)); return .handled }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(name)音量").accessibilityValue("\(value)%")
            .accessibilityAdjustableAction { direction in
                set(max(0, min(100, value + (direction == .increment ? 5 : -5))))
            }
            .onDisappear { if down { down = false; edit(false) } }
        }
        .frame(height: 38)
        .padding(.horizontal, 15)
        .onHover { hovered = $0 }
        .contextMenu {
            Button(value == 0 ? "取消静音" : "静音", action: mute)
            Divider()
            ForEach([25, 50, 75, 100], id: \.self) { target in
                Button { set(target) } label: {
                    if value == target { Label("\(target)%", systemImage: "checkmark") }
                    else { Text("\(target)%") }
                }
            }
        }
    }

    private var markings: some View {
        HStack(spacing: 6) {
            Image(systemName: speaker).font(.system(size: 12.5, weight: .semibold))
                .frame(width: 17).accessibilityHidden(true)
            Text(name).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
            if hovered || down || value < 100 {
                Text("\(value)%").monospacedDigit().layoutPriority(1)
            } else if !note.isEmpty {
                Text(note).lineLimit(1).font(.system(size: 10)).opacity(0.75)
            }
        }
        .font(.system(size: 11.5, weight: .medium))
        .padding(.horizontal, 10).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
