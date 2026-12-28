#pragma once
#include <CoreAudio/CoreAudio.h>
#include <AudioToolbox/AudioToolbox.h>

// Internal channel order (WAVE 7.1): FL FR C LFE BL BR SL SR
enum { RS_FL, RS_FR, RS_C, RS_LFE, RS_BL, RS_BR, RS_SL, RS_SR, RS_CHANNELS };

typedef struct RSEngine RSEngine;

typedef enum {
    RSParamBypass,       // 0/1: plain stereo, for comparison
    RSParamUpmix,        // 0/1: spread stereo into 7.1
    RSParamSwapSideBack, // 0/1: input channels 5-6 are sides, 7-8 are backs
    RSParamVolume,       // linear
    RSParamRoom,         // 0...1 reverb amount
    RSParamBass,         // linear LFE gain
    RSParamCenter,       // linear centre gain
    RSParamFrontAngle,   // degrees
    RSParamSideAngle,
    RSParamBackAngle,
    RSParamMute,         // 0/1: process and meter, but output silence
    RSParamCount
} RSParam;

RSEngine * _Nullable rs_create(double sampleRate, OSStatus * _Nullable outStatus);
void rs_destroy(RSEngine * _Nonnull e);

void  rs_set_param(RSEngine * _Nonnull e, RSParam p, float value);
// Where the source lives in the device's flattened input channels, and where to write output.
void  rs_set_io(RSEngine * _Nonnull e, int inputOffset, int inputChannels, int outputOffset);
// Play test noise from one speaker for a while. channel < 0 stops it.
void  rs_play_test(RSEngine * _Nonnull e, int channel, float seconds);

// Peak since last call. Channels 0-7 are the virtual speakers, 8-9 the headphone output.
float rs_take_peak(RSEngine * _Nonnull e, int channel);
// Peak of the raw captured source since last call.
float rs_take_source_peak(RSEngine * _Nonnull e);
uint64_t rs_callback_count(RSEngine * _Nonnull e);
uint64_t rs_error_count(RSEngine * _Nonnull e);

// in[c] may be NULL for silence. Any frame count.
void rs_process(RSEngine * _Nonnull e, const float * _Nullable const * _Nonnull in, int inChannels,
                float * _Nonnull outL, float * _Nonnull outR, int frames);

// AudioDeviceIOProc; client data is the RSEngine.
OSStatus rs_io_proc(AudioObjectID dev, const AudioTimeStamp * _Nonnull now,
                    const AudioBufferList * _Nonnull in, const AudioTimeStamp * _Nonnull inTime,
                    AudioBufferList * _Nonnull out, const AudioTimeStamp * _Nonnull outTime,
                    void * _Nullable client);
