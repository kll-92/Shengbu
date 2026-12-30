import CoreAudio
import Foundation

/// One private, temporary route per independently adjusted audio source.
/// Neither discovery nor constructing this object starts system audio capture.
@MainActor
final class AudioEngine {
    private var route: MixerRoute?

    var isRunning: Bool { route != nil }
    var hasCallback: Bool { route?.io.map(MixerIOHasCallback) ?? false }
    var hasReceivedAudio: Bool { route?.io.map(MixerIOHasSignal) ?? false }
    var hasFormatError: Bool { route?.io.map(MixerIOHasFormatError) ?? false }

    func start(processes: [AudioObjectID], gain: Float) throws {
        stop()
        let candidate = MixerRoute()
        try candidate.connect(processes: processes, gain: gain)
        route = candidate
    }

    func setGain(_ gain: Float) {
        if let io = route?.io { MixerIOSetGain(io, gain) }
    }

    func stop() { route = nil }
}

private struct MixerRouteError: LocalizedError {
    let errorDescription: String?

    init(_ message: String) { errorDescription = message }

    static func check(_ status: OSStatus, _ action: String) throws {
        guard status == noErr else {
            throw MixerRouteError("\(action)失败（Core Audio \(status)）")
        }
    }
}

/// A partially initialized route also owns its resources, so every failing
/// setup step unwinds in reverse order without leaving the app muted.
private final class MixerRoute {
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var aggregate = AudioDeviceID(kAudioObjectUnknown)
    private(set) var io: OpaquePointer?

    deinit {
        if let io { MixerIORelease(io) }
        if aggregate != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregate) }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
    }

    func connect(processes: [AudioObjectID], gain: Float) throws {
        // Exclude stale objects and this mixer itself to prevent a feedback loop.
        let sources = Set(processes).filter { id in
            guard id != kAudioObjectUnknown,
                  let pid = try? read(id, kAudioProcessPropertyPID, pid_t(-1))
            else { return false }
            return pid > 0 && pid != getpid()
        }
        guard !sources.isEmpty else { throw MixerRouteError("应用的音频进程已退出") }
        let output = try read(AudioObjectID(kAudioObjectSystemObject),
                              kAudioHardwarePropertyDefaultOutputDevice, AudioDeviceID(0))
        guard output != kAudioObjectUnknown else { throw MixerRouteError("没有可用的声音输出设备") }
        let outputUID = try uid(output, kAudioDevicePropertyDeviceUID)
        let deviceOutputs = try streams(output, kAudioObjectPropertyScopeOutput)
        guard let first = deviceOutputs.first else { throw MixerRouteError("所选设备没有输出声道") }
        let deviceInputs = try streams(output, kAudioObjectPropertyScopeInput)
        let firstFormat = try format(of: first)
        let description: CATapDescription
        if deviceOutputs.count == 1 && firstFormat.mChannelsPerFrame <= 2 {
            // Matching the actual stream avoids sample-rate and channel conversion.
            description = CATapDescription(processes: Array(sources), deviceUID: outputUID, stream: 0)
        } else {
            description = CATapDescription(stereoMixdownOfProcesses: Array(sources))
            description.deviceUID = outputUID
        }
        let title = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? ProcessInfo.processInfo.processName
        description.name = title
        description.isPrivate = true
        description.isExclusive = false
        description.muteBehavior = .mutedWhenTapped
        if #available(macOS 26, *) { description.isProcessRestoreEnabled = false }
        try MixerRouteError.check(AudioHardwareCreateProcessTap(description, &tap), "接入应用音频")
        let tapUID = try uid(tap, kAudioTapPropertyUID)
        let config: [String: Any] = [
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceNameKey: title,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapAutoStartKey: false,
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: tapUID,
                kAudioSubTapDriftCompensationKey: true
            ]]
        ]
        try MixerRouteError.check(AudioHardwareCreateAggregateDevice(config as CFDictionary, &aggregate),
                                  "连接声音输出设备")

        let inputs = try streams(aggregate, kAudioObjectPropertyScopeInput)
        let tapInputs = inputs.dropFirst(deviceInputs.count)
        let outputs = try streams(aggregate, kAudioObjectPropertyScopeOutput)
        guard (1...2).contains(tapInputs.count), !outputs.isEmpty else {
            throw MixerRouteError("设备的音频通道已变化，请重试")
        }

        // Refuse unexpected layouts before the IOProc is allowed to read data.
        let tapChannels = try tapInputs.map { try format(of: $0).mChannelsPerFrame }
        guard tapChannels == [2] || tapChannels == [1] || tapChannels == [1, 1] else {
            throw MixerRouteError("无法识别应用的音频通道")
        }
        let channels = try outputs.map { try format(of: $0).mChannelsPerFrame }.reduce(0, +)
        let (left, right) = outputPair(output, channels: channels)
        guard let context = MixerIOCreate(gain, UInt32(deviceInputs.count), UInt32(tapInputs.count),
                                          left, right) else {
            throw MixerRouteError("无法创建音频处理器")
        }
        io = context
        try MixerRouteError.check(MixerIOAttach(context, aggregate), "配置应用音频通道")
        let status = MixerIOStart(context)
        guard status == noErr else {
            throw MixerRouteError("无法启动调音，请检查系统音频录制权限（Core Audio \(status)）")
        }
    }

    private func format(of stream: AudioStreamID) throws -> AudioStreamBasicDescription {
        let value = try read(stream, kAudioStreamPropertyVirtualFormat, AudioStreamBasicDescription())
        guard value.mFormatID == kAudioFormatLinearPCM, value.mBitsPerChannel == 32,
              value.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              value.mFormatFlags & kAudioFormatFlagIsBigEndian == 0,
              value.mChannelsPerFrame > 0 else {
            throw MixerRouteError("当前设备的音频格式暂不支持")
        }
        return value
    }

    private func outputPair(_ device: AudioDeviceID, channels: UInt32) -> (UInt32, UInt32) {
        if channels == 1 { return (0, 0) }
        if let pair = try? read(device, kAudioDevicePropertyPreferredChannelsForStereo,
                                (UInt32(1), UInt32(2)), scope: kAudioObjectPropertyScopeOutput),
           pair.0 > 0, pair.1 > 0, pair.0 != pair.1, pair.0 <= channels, pair.1 <= channels {
            return (pair.0 - 1, pair.1 - 1)
        }
        return (0, 1)
    }

    private func uid(_ object: AudioObjectID, _ property: AudioObjectPropertySelector) throws -> String {
        let result = try read(object, property, Optional<Unmanaged<CFString>>.none)
        guard let result else { throw MixerRouteError("无法读取音频设备标识") }
        return result.takeRetainedValue() as String
    }

    private func streams(_ device: AudioDeviceID, _ scope: AudioObjectPropertyScope) throws -> [AudioStreamID] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
            mScope: scope, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(device, &address) else { return [] }
        var size: UInt32 = 0
        try MixerRouteError.check(AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size),
                                  "读取设备声道")
        let stride = MemoryLayout<AudioStreamID>.stride
        guard size > 0 else { return [] }
        guard Int(size).isMultiple(of: stride) else { throw MixerRouteError("设备音频流格式异常") }
        var ids = [AudioStreamID](repeating: 0, count: Int(size) / stride)
        let status = ids.withUnsafeMutableBytes { bytes in
            AudioObjectGetPropertyData(device, &address, 0, nil, &size, bytes.baseAddress!)
        }
        try MixerRouteError.check(status, "读取设备音频流")
        return Array(ids.prefix(Int(size) / stride))
    }

    private func read<T>(_ object: AudioObjectID, _ property: AudioObjectPropertySelector, _ initial: T,
                         scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) throws -> T {
        var address = AudioObjectPropertyAddress(mSelector: property, mScope: scope,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0)
        }
        try MixerRouteError.check(status, "读取音频属性")
        return value
    }
}
