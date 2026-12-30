#include "../AudioBridge.c"
#include <assert.h>
#include <stdio.h>

typedef struct {UInt32 mNumberBuffers; AudioBuffer mBuffers[3];} List;
static void run(MixerIO *io, List *in, List *out) {
    AudioTimeStamp zero = {0};
    assert(render(0, &zero, (const AudioBufferList *)in, &zero, (AudioBufferList *)out, &zero, io) == noErr);
}
int main(void) {
    float in[] = {1.0f, -0.5f, -0.5f, 1.0f}, out[4] = {0};
    List input = {1, {{2, sizeof(in), in}}};
    List output = {1, {{2, sizeof(out), out}}};
    MixerIO *io = MixerIOCreate(0.25, 0, 1, 0, 1);
    assert(io && !MixerIOHasCallback(io) && !MixerIOHasSignal(io));
    run(io, &input, &output);
    for(int i = 0; i < 4; ++i) assert(out[i] == in[i] * 0.25);
    assert(MixerIOHasCallback(io) && MixerIOHasSignal(io) && !MixerIOHasFormatError(io));
    MixerIOSetGain(io, -1);
    run(io, &input, &output);
    assert(out[0] == 0.125 && out[2] == 0 && out[3] == 0);
    run(io, &input, &output);
    for(int i = 0; i < 4; ++i) assert(out[i] == 0);
    MixerIOSetGain(io, 2);
    run(io, &input, &output);
    run(io, &input, &output);
    for(int i = 0; i < 4; ++i) assert(out[i] == in[i]);
    MixerIORelease(io);

    float left[] = {1, -0.5f}, right[] = {-0.5f, 1};
    float outL[2] = {0}, outR[2] = {0}, mockMic[] = {99, 99};
    List multiIn = {3, {{1, sizeof(mockMic), mockMic}, {1, sizeof(left), left}, {1, sizeof(right), right}}};
    List multiOut = {2, {{1, sizeof(outR), outR}, {1, sizeof(outL), outL}}};
    io = MixerIOCreate(0.75, 1, 2, 1, 0);
    run(io, &multiIn, &multiOut);
    for(int i = 0; i < 2; ++i) assert(outL[i] == 0.75 * left[i] && outR[i] == 0.75 * right[i]);
    run(io, &input, &multiOut);
    assert(MixerIOHasFormatError(io));
    MixerIORelease(io);

    float mono[2] = {0};
    List monoOut = {1, {{1, sizeof(mono), mono}}};
    io = MixerIOCreate(1, 0, 1, 0, 0);
    run(io, &input, &monoOut);
    assert(mono[0] == 0.25 && mono[1] == 0.25);
    MixerIORelease(io);

    float silent[4] = {0};
    List quiet = {1, {{2, sizeof(silent), silent}}};
    io = MixerIOCreate(1, 0, 1, 0, 1);
    run(io, &quiet, &output);
    assert(!MixerIOHasSignal(io) && MixerIOHasCallback(io) && !MixerIOHasFormatError(io));
    float shortOut[] = {42,42,42};
    List shortList = {1, {{2, 2 * sizeof(float), shortOut}}};
    run(io, &input, &shortList);
    assert(shortOut[0] == 1 && shortOut[1] == -0.5 && shortOut[2] == 42);
    MixerIORelease(io);
    puts("PASS: gain, mute, clamping, transitions, mono, split stereo, reverse channel order, ignored hardware inputs, stale layouts, bounded writes, signal flags");
}
