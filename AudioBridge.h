#pragma once

#include <CoreAudio/AudioHardware.h>
#include <stdbool.h>

typedef struct MixerIO MixerIO;

// The IO thread never calls Swift or retains any audio samples.
MixerIO * _Nullable MixerIOCreate(float gain, UInt32 hardwareInputs, UInt32 tapStreams,
                                  UInt32 leftChannel, UInt32 rightChannel);
OSStatus MixerIOAttach(MixerIO * _Nonnull io, AudioDeviceID device);
OSStatus MixerIOStart(MixerIO * _Nonnull io);
void MixerIORelease(MixerIO * _Nonnull io);
void MixerIOSetGain(MixerIO * _Nonnull io, float gain);
bool MixerIOHasCallback(const MixerIO * _Nonnull io);
bool MixerIOHasSignal(const MixerIO * _Nonnull io);
bool MixerIOHasFormatError(const MixerIO * _Nonnull io);

// Retain one block identity across registration and deregistration.
void * _Nonnull MixerListenerCreate(AudioObjectPropertyListenerBlock _Nonnull block);
void MixerListenerDestroy(void * _Nonnull token);
OSStatus MixerListen(AudioObjectID id, const AudioObjectPropertyAddress * _Nonnull addr, void * _Nonnull token, bool add);
