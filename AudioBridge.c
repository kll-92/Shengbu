#include "AudioBridge.h"
#include <Block.h>
#include <math.h>
#include <stdatomic.h>
#include <stddef.h>
#include <stdlib.h>

struct MixerIO {
    AudioDeviceID device;
    AudioDeviceIOProcID ioProc;
    UInt32 hardwareInputs, tapStreams;
    UInt32 leftChannel, rightChannel;
    bool started;
    _Atomic(float) target;
    atomic_bool called, signal, formatError;
    float current; // Owned by the HAL thread while running.
};

_Static_assert(__atomic_always_lock_free(sizeof(float), 0) && ATOMIC_BOOL_LOCK_FREE == 2,
               "Real-time parameters must be lock-free");

static float boundedGain(float gain) {
    return isfinite(gain) ? fminf(fmaxf(gain, 0), 1) : 0;
}

MixerIO *MixerIOCreate(float gain, UInt32 hardwareInputs, UInt32 tapStreams,
                       UInt32 leftChannel, UInt32 rightChannel) {
    if (hardwareInputs > 4096 || tapStreams == 0 || tapStreams > 2) return NULL;
    MixerIO *io = calloc(1, sizeof(*io));
    if (!io) return NULL;
    io->hardwareInputs = hardwareInputs;
    io->tapStreams = tapStreams;
    io->leftChannel = leftChannel;
    io->rightChannel = rightChannel;
    io->current = boundedGain(gain);
    atomic_init(&io->target, io->current);
    atomic_init(&io->called, false);
    atomic_init(&io->signal, false);
    atomic_init(&io->formatError, false);
    return io;
}

void MixerIOSetGain(MixerIO *io, float gain) {
    atomic_store_explicit(&io->target, boundedGain(gain), memory_order_relaxed);
}

bool MixerIOHasCallback(const MixerIO *io) {
    return atomic_load_explicit(&io->called, memory_order_relaxed);
}

bool MixerIOHasSignal(const MixerIO *io) {
    return atomic_load_explicit(&io->signal, memory_order_relaxed);
}

bool MixerIOHasFormatError(const MixerIO *io) {
    return atomic_load_explicit(&io->formatError, memory_order_relaxed);
}

typedef struct {
    float *samples;
    UInt32 stride;
    UInt32 count;
} Channel;

// Resolve a zero-based channel into either a split or interleaved buffer.
static inline Channel channelAt(const AudioBufferList *list, UInt32 first, UInt32 channel) {
    for (UInt32 i = first; i < list->mNumberBuffers; ++i) {
        const AudioBuffer *buffer = &list->mBuffers[i];
        const UInt32 channels = buffer->mNumberChannels;
        if (channel < channels) {
            if (!buffer->mData || buffer->mDataByteSize / sizeof(float) < channels) break;
            return (Channel){ (float *)buffer->mData + channel, channels,
                              (UInt32)(buffer->mDataByteSize / sizeof(float) / channels) };
        }
        channel -= channels;
    }
    return (Channel){0};
}

static inline UInt32 smaller(UInt32 a, UInt32 b) { return a < b ? a : b; }

// HAL zeroes output buffers before invoking the IOProc. Do not overwrite other
// channels, touch hardware input samples, allocate, log, or take locks here.
static OSStatus render(AudioDeviceID device, const AudioTimeStamp *now,
                       const AudioBufferList *input, const AudioTimeStamp *inputTime,
                       AudioBufferList *output, const AudioTimeStamp *outputTime,
                       void *context) CA_REALTIME_API {
    (void)device; (void)now; (void)inputTime; (void)outputTime;
    MixerIO *io = context;
    atomic_store_explicit(&io->called, true, memory_order_relaxed);
    if (input->mNumberBuffers != io->hardwareInputs + io->tapStreams) {
        atomic_store_explicit(&io->formatError, true, memory_order_relaxed);
        return noErr;
    }
    const Channel inL = channelAt(input, io->hardwareInputs, 0);
    Channel inR = channelAt(input, io->hardwareInputs, 1);
    if (io->tapStreams == 1 && input->mBuffers[io->hardwareInputs].mNumberChannels == 1) inR = inL;
    const Channel outL = channelAt(output, 0, io->leftChannel);
    const Channel outR = channelAt(output, 0, io->rightChannel);
    const UInt32 count = smaller(smaller(inL.count, inR.count), smaller(outL.count, outR.count));
    if (!count) {
        // No frames during a transient device pause is not a layout change.
        if (!input->mNumberBuffers || !output->mNumberBuffers ||
            (input->mBuffers[io->hardwareInputs].mDataByteSize && output->mBuffers[0].mDataByteSize)) {
            atomic_store_explicit(&io->formatError, true, memory_order_relaxed);
        }
        return noErr;
    }
    const float target = atomic_load_explicit(&io->target, memory_order_relaxed);
    const float previous = io->current;
    const UInt32 fade = previous == target ? 0 : smaller(count, 128);
    const float step = fade ? (target - previous) / (float)fade : 0;
    bool signal = atomic_load_explicit(&io->signal, memory_order_relaxed);
    for (UInt32 i = 0; i < count; ++i) {
        const float left = inL.samples[i * inL.stride];
        const float right = inR.samples[i * inR.stride];
        if (!signal && (left != 0 || right != 0)) {
            atomic_store_explicit(&io->signal, true, memory_order_relaxed);
            signal = true;
        }
        const float gain = i + 1 < fade ? previous + (float)(i + 1) * step : target;
        if (outL.samples == outR.samples) {
            outL.samples[i * outL.stride] = (left + right) * 0.5f * gain;
        } else {
            outL.samples[i * outL.stride] = left * gain;
            outR.samples[i * outR.stride] = right * gain;
        }
    }
    io->current = target;
    return noErr;
}

OSStatus MixerIOAttach(MixerIO *io, AudioDeviceID device) {
    io->device = device;
    OSStatus status = AudioDeviceCreateIOProcID(device, render, io, &io->ioProc);
    if (status != noErr || io->hardwareInputs == 0) return status;

    // A duplex output contributes its own input streams before the tap. Disable
    // all physical inputs on this IOProc *before* starting the aggregate.
    const UInt32 count = io->hardwareInputs + io->tapStreams;
    const UInt32 size = (UInt32)offsetof(AudioHardwareIOProcStreamUsage, mStreamIsOn)
                      + count * (UInt32)sizeof(UInt32);
    AudioHardwareIOProcStreamUsage *usage = calloc(1, size);
    if (!usage) return kAudioHardwareUnspecifiedError;
    usage->mIOProc = (void *)io->ioProc;
    usage->mNumberStreams = count;
    UInt32 *flags = (UInt32 *)((char *)usage + offsetof(AudioHardwareIOProcStreamUsage, mStreamIsOn));
    for (UInt32 i = io->hardwareInputs; i < count; ++i) flags[i] = 1;
    AudioObjectPropertyAddress address = {kAudioDevicePropertyIOProcStreamUsage,
        kAudioObjectPropertyScopeInput, kAudioObjectPropertyElementMain};
    status = AudioObjectSetPropertyData(device, &address, 0, NULL, size, usage);
    free(usage);
    return status;
}

OSStatus MixerIOStart(MixerIO *io) {
    if (!io->ioProc) return kAudioHardwareIllegalOperationError;
    const OSStatus status = AudioDeviceStart(io->device, io->ioProc);
    io->started = status == noErr;
    return status;
}

void MixerIORelease(MixerIO *io) {
    if (io->started) AudioDeviceStop(io->device, io->ioProc);
    if (io->ioProc && AudioDeviceDestroyIOProcID(io->device, io->ioProc) != noErr) {
        // If HAL cannot detach the callback, never free a possibly live context.
        return;
    }
    free(io);
}

void *MixerListenerCreate(AudioObjectPropertyListenerBlock block) {
    return (void *)Block_copy(block);
}
void MixerListenerDestroy(void *token) {
    Block_release((AudioObjectPropertyListenerBlock)token);
}
OSStatus MixerListen(AudioObjectID id, const AudioObjectPropertyAddress *addr, void *token, bool add) {
    AudioObjectPropertyListenerBlock block = (AudioObjectPropertyListenerBlock)token;
    return add ? AudioObjectAddPropertyListenerBlock(id, addr, dispatch_get_main_queue(), block)
               : AudioObjectRemovePropertyListenerBlock(id, addr, dispatch_get_main_queue(), block);
}
