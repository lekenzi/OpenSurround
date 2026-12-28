#include "SurroundDSP.h"
#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

#define BLOCK 512
#define MAX_IN 64
#define DELAY_LEN 16384 // > 40 ms at 192 kHz, power of two
#define BUSES 7

static const int kBusChannel[BUSES] = { RS_FL, RS_FR, RS_C, RS_BL, RS_BR, RS_SL, RS_SR };

struct RSEngine {
    AudioUnit mixer;
    double rate;
    double sampleTime;
    _Atomic float params[RSParamCount];
    _Atomic uint32_t paramVersion;
    uint32_t seenVersion;

    int inOffset, inChannels, outOffset; // set before the device starts

    float ch[RS_CHANNELS][BLOCK];
    float scratch[MAX_IN][BLOCK];
    float outL[BLOCK], outR[BLOCK];

    float delay[DELAY_LEN];
    uint32_t delayPos;
    float upLP;          // surround low-pass
    float upHP;          // surround high-pass state
    float lfe1, lfe2;    // LFE low-pass
    float limGain;
    float volume;        // smoothed

    _Atomic int testChannel;
    _Atomic int testFrames;
    uint32_t noise;
    float testEnv;

    _Atomic float peaks[RS_CHANNELS + 2];
    _Atomic float sourcePeak;
    _Atomic uint64_t callbacks, errors;
};

static inline float param(RSEngine *e, RSParam p) {
    return atomic_load_explicit(&e->params[p], memory_order_relaxed);
}

static void bump_peak(_Atomic float *slot, float v) {
    // The UI resets this with an exchange; losing one update there is harmless.
    if (v > atomic_load_explicit(slot, memory_order_relaxed))
        atomic_store_explicit(slot, v, memory_order_relaxed);
}

static OSStatus pull_input(void *ref, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *ts,
                           UInt32 bus, UInt32 frames, AudioBufferList *io) {
    RSEngine *e = ref;
    if (bus >= BUSES || frames > BLOCK) return kAudioUnitErr_TooManyFramesToProcess;
    memcpy(io->mBuffers[0].mData, e->ch[kBusChannel[bus]], frames * sizeof(float));
    return noErr;
}

static void apply_params(RSEngine *e) {
    uint32_t v = atomic_load_explicit(&e->paramVersion, memory_order_acquire);
    if (v == e->seenVersion) return;
    e->seenVersion = v;
    float f = param(e, RSParamFrontAngle), s = param(e, RSParamSideAngle), b = param(e, RSParamBackAngle);
    const float az[BUSES] = { -f, f, 0, -b, b, -s, s };
    float room = param(e, RSParamRoom);
    for (int i = 0; i < BUSES; i++) {
        AudioUnitSetParameter(e->mixer, kSpatialMixerParam_Azimuth, kAudioUnitScope_Input, i, az[i], 0);
        AudioUnitSetParameter(e->mixer, kSpatialMixerParam_ReverbBlend, kAudioUnitScope_Input, i, room * 60.f, 0);
    }
}

RSEngine *rs_create(double rate, OSStatus *outStatus) {
    OSStatus st = noErr;
    RSEngine *e = calloc(1, sizeof *e);
    if (!e) return NULL;
    e->rate = rate;
    e->limGain = 1;
    e->noise = 0x12345678;
    e->inChannels = 2;
    e->volume = 0.8f;
    atomic_store(&e->testChannel, -1);
    const float d[RSParamCount] = {
        [RSParamUpmix] = 1, [RSParamVolume] = 0.8f, [RSParamRoom] = 0.2f, [RSParamBass] = 0.7f,
        [RSParamCenter] = 1, [RSParamFrontAngle] = 30, [RSParamSideAngle] = 100, [RSParamBackAngle] = 145 };
    for (int i = 0; i < RSParamCount; i++) atomic_store(&e->params[i], d[i]);
    atomic_store(&e->paramVersion, 1);

    AudioComponentDescription cd = { kAudioUnitType_Mixer, kAudioUnitSubType_SpatialMixer,
                                     kAudioUnitManufacturer_Apple, 0, 0 };
    AudioComponent comp = AudioComponentFindNext(NULL, &cd);
    if (!comp) { st = kAudioUnitErr_InvalidElement; goto fail; }
#define TRY(x) do { st = (x); if (st) goto fail; } while (0)
#define SET(prop, scope, el, val) AudioUnitSetProperty(e->mixer, prop, scope, el, &(val), sizeof(val))
    TRY(AudioComponentInstanceNew(comp, &e->mixer));
    UInt32 n = BUSES, maxFrames = BLOCK;
    TRY(SET(kAudioUnitProperty_ElementCount, kAudioUnitScope_Input, 0, n));
    TRY(SET(kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, maxFrames));

    AudioStreamBasicDescription f = { rate, kAudioFormatLinearPCM,
        kAudioFormatFlagsNativeFloatPacked | kAudioFormatFlagIsNonInterleaved, 4, 1, 4, 1, 32, 0 };
    AudioStreamBasicDescription o = f;
    o.mChannelsPerFrame = 2;
    TRY(SET(kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0, o));
    UInt32 outType = kSpatialMixerOutputType_Headphones;
    TRY(SET(kAudioUnitProperty_SpatialMixerOutputType, kAudioUnitScope_Global, 0, outType));
    UInt32 on = 1, room = kReverbRoomType_SmallRoom;
    TRY(SET(kAudioUnitProperty_UsesInternalReverb, kAudioUnitScope_Global, 0, on));
    TRY(SET(kAudioUnitProperty_ReverbRoomType, kAudioUnitScope_Global, 0, room));

    for (UInt32 i = 0; i < BUSES; i++) {
        UInt32 algo = kSpatializationAlgorithm_HRTFHQ, mode = kSpatialMixerSourceMode_PointSource, flags = 0;
        AURenderCallbackStruct cb = { pull_input, e };
        TRY(SET(kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, i, f));
        TRY(SET(kAudioUnitProperty_SpatializationAlgorithm, kAudioUnitScope_Input, i, algo));
        TRY(SET(kAudioUnitProperty_SpatialMixerSourceMode, kAudioUnitScope_Input, i, mode));
        TRY(SET(kAudioUnitProperty_SpatialMixerRenderingFlags, kAudioUnitScope_Input, i, flags));
        TRY(SET(kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, i, cb));
        TRY(AudioUnitSetParameter(e->mixer, kSpatialMixerParam_Distance, kAudioUnitScope_Input, i, 1.5f, 0));
    }
    apply_params(e);
    TRY(AudioUnitInitialize(e->mixer));
    if (outStatus) *outStatus = noErr;
    return e;
fail:
    if (outStatus) *outStatus = st;
    rs_destroy(e);
    return NULL;
}

void rs_destroy(RSEngine *e) {
    if (e->mixer) { AudioUnitUninitialize(e->mixer); AudioComponentInstanceDispose(e->mixer); }
    free(e);
}

void rs_set_param(RSEngine *e, RSParam p, float v) {
    if (p < 0 || p >= RSParamCount || !isfinite(v)) return;
    atomic_store_explicit(&e->params[p], v, memory_order_relaxed);
    atomic_fetch_add_explicit(&e->paramVersion, 1, memory_order_release);
}

void rs_set_io(RSEngine *e, int inOff, int inCh, int outOff) {
    e->inOffset = inOff; e->inChannels = inCh; e->outOffset = outOff;
}

void rs_play_test(RSEngine *e, int c, float seconds) {
    atomic_store(&e->testFrames, c < 0 ? 0 : (int)(seconds * e->rate));
    atomic_store(&e->testChannel, c < RS_CHANNELS ? c : -1);
}

float rs_take_peak(RSEngine *e, int c) {
    return c >= 0 && c < RS_CHANNELS + 2 ? atomic_exchange(&e->peaks[c], 0.f) : 0;
}
float rs_take_source_peak(RSEngine *e) { return atomic_exchange(&e->sourcePeak, 0.f); }
uint64_t rs_callback_count(RSEngine *e) { return atomic_load(&e->callbacks); }
uint64_t rs_error_count(RSEngine *e) { return atomic_load(&e->errors); }

static inline float onepole(float hz, double rate) { return 1.f - expf(-2.f * (float)M_PI * hz / (float)rate); }

// Stereo to 7.1: what both sides share goes partly to the centre; what differs between them
// (ambience, width) goes to delayed, softened surrounds.
static void upmix(RSEngine *e, const float *l, const float *r, int n) {
    const float lp = onepole(7000, e->rate), hp = onepole(150, e->rate);
    const uint32_t mask = DELAY_LEN - 1;
    const uint32_t dSL = e->rate * .011, dSR = e->rate * .013, dBL = e->rate * .019, dBR = e->rate * .023;
    for (int i = 0; i < n; i++) {
        float mid = .5f * (l[i] + r[i]), side = .5f * (l[i] - r[i]);
        e->upLP += lp * (side - e->upLP);
        e->upHP += hp * (e->upLP - e->upHP);
        uint32_t p = e->delayPos++;
        e->delay[p & mask] = e->upLP - e->upHP;
        e->ch[RS_C][i]  = .5f * mid;
        e->ch[RS_FL][i] = l[i] - .3f * mid;
        e->ch[RS_FR][i] = r[i] - .3f * mid;
        e->ch[RS_SL][i] =  .75f * e->delay[(p - dSL) & mask];
        e->ch[RS_SR][i] = -.75f * e->delay[(p - dSR) & mask];
        e->ch[RS_BL][i] =  .6f  * e->delay[(p - dBL) & mask];
        e->ch[RS_BR][i] = -.6f  * e->delay[(p - dBR) & mask];
        e->ch[RS_LFE][i] = .35f * mid;
    }
}

static void inject_test(RSEngine *e, int n) {
    int c = atomic_load(&e->testChannel);
    if (c < 0) return;
    int left = atomic_load(&e->testFrames);
    float step = 1.f / (float)(e->rate * .02);
    for (int i = 0; i < n; i++) {
        float target = left > e->rate * .02 ? 1.f : 0.f;
        e->testEnv += e->testEnv < target ? step : (e->testEnv > target ? -step : 0);
        e->testEnv = fminf(1, fmaxf(0, e->testEnv));
        e->noise = e->noise * 1664525u + 1013904223u;
        e->ch[c][i] += .2f * e->testEnv * (float)(int32_t)e->noise / 2147483648.f;
        if (left > 0) left--;
    }
    // Only write back if the UI has not asked for another speaker meanwhile.
    if (atomic_load(&e->testChannel) == c) {
        atomic_store(&e->testFrames, left);
        if (left == 0) atomic_store(&e->testChannel, -1);
    }
}

static void process_block(RSEngine *e, const float *const *in, int inCh, float *outL, float *outR, int n) {
    static const float zeros[BLOCK];
    apply_params(e);
    float srcPeak = 0;
    for (int c = 0; c < inCh; c++)
        if (in[c]) for (int i = 0; i < n; i++) srcPeak = fmaxf(srcPeak, fabsf(in[c][i]));
    bump_peak(&e->sourcePeak, srcPeak);

    const float *l = inCh > 0 && in[0] ? in[0] : zeros;
    const float *r = inCh > 1 && in[1] ? in[1] : l;
    if (inCh >= RS_CHANNELS) {
        int swap = param(e, RSParamSwapSideBack) > .5f;
        for (int c = 0; c < RS_CHANNELS; c++) {
            int s = swap && c >= 4 ? (c < 6 ? c + 2 : c - 2) : c;
            memcpy(e->ch[c], in[s] ? in[s] : zeros, n * sizeof(float));
        }
    } else if (param(e, RSParamUpmix) > .5f) {
        upmix(e, l, r, n);
    } else {
        memset(e->ch, 0, sizeof e->ch);
        memcpy(e->ch[RS_FL], l, n * sizeof(float));
        memcpy(e->ch[RS_FR], r, n * sizeof(float));
    }
    inject_test(e, n);
    float cg = param(e, RSParamCenter);
    for (int i = 0; i < n; i++) e->ch[RS_C][i] *= cg;

    for (int c = 0; c < RS_CHANNELS; c++) {
        float p = 0;
        for (int i = 0; i < n; i++) p = fmaxf(p, fabsf(e->ch[c][i]));
        bump_peak(&e->peaks[c], p);
    }

    // Always run the spatial mixer so switching the comparison on and off is seamless.
    struct { UInt32 count; AudioBuffer b[2]; } abl = { 2, {
        { 1, n * sizeof(float), outL }, { 1, n * sizeof(float), outR } } };
    AudioTimeStamp ts = { .mSampleTime = e->sampleTime, .mFlags = kAudioTimeStampSampleTimeValid };
    AudioUnitRenderActionFlags flags = 0;
    OSStatus st = AudioUnitRender(e->mixer, &flags, &ts, 0, n, (AudioBufferList *)&abl);
    e->sampleTime += n;
    if (st) {
        atomic_fetch_add(&e->errors, 1);
        memset(outL, 0, n * sizeof(float));
        memset(outR, 0, n * sizeof(float));
    } else {
        // The unit may hand back its own buffers.
        if (abl.b[0].mData != outL) memcpy(outL, abl.b[0].mData, n * sizeof(float));
        if (abl.b[1].mData != outR) memcpy(outR, abl.b[1].mData, n * sizeof(float));
    }

    const int bypass = param(e, RSParamBypass) > .5f, mute = param(e, RSParamMute) > .5f;
    const float bass = param(e, RSParamBass), vol = param(e, RSParamVolume);
    const float lfeK = onepole(120, e->rate), volK = onepole(20, e->rate), relK = onepole(1.6f, e->rate);
    float pl = 0, pr = 0;
    for (int i = 0; i < n; i++) {
        e->lfe1 += lfeK * (e->ch[RS_LFE][i] - e->lfe1);
        e->lfe2 += lfeK * (e->lfe1 - e->lfe2);
        float a, b;
        if (bypass) {
            if (inCh >= RS_CHANNELS) { // plain stereo fold-down
                float c = .707f * e->ch[RS_C][i];
                a = e->ch[RS_FL][i] + c + .707f * (e->ch[RS_SL][i] + e->ch[RS_BL][i]);
                b = e->ch[RS_FR][i] + c + .707f * (e->ch[RS_SR][i] + e->ch[RS_BR][i]);
            } else { a = l[i]; b = r[i]; }
        } else {
            a = outL[i] + bass * e->lfe2;
            b = outR[i] + bass * e->lfe2;
        }
        e->volume += volK * (vol - e->volume);
        a *= e->volume; b *= e->volume;
        // Peak limiter: instant attack, slow release.
        float pk = fmaxf(fabsf(a), fabsf(b));
        float want = pk > .97f ? .97f / pk : 1.f;
        e->limGain = want < e->limGain ? want : e->limGain + relK * (want - e->limGain);
        a *= e->limGain; b *= e->limGain;
        pl = fmaxf(pl, fabsf(a)); pr = fmaxf(pr, fabsf(b));
        outL[i] = mute ? 0 : a;
        outR[i] = mute ? 0 : b;
    }
    bump_peak(&e->peaks[RS_CHANNELS], pl);
    bump_peak(&e->peaks[RS_CHANNELS + 1], pr);
}

void rs_process(RSEngine *e, const float *const *in, int inCh, float *outL, float *outR, int frames) {
    const float *p[MAX_IN];
    if (inCh > MAX_IN) inCh = MAX_IN;
    for (int done = 0; done < frames;) {
        int n = frames - done < BLOCK ? frames - done : BLOCK;
        for (int c = 0; c < inCh; c++) p[c] = in[c] ? in[c] + done : NULL;
        process_block(e, p, inCh, outL + done, outR + done, n);
        done += n;
    }
}

// Find flattened channel `want` in a buffer list. Returns NULL if absent or disabled.
static float *locate(const AudioBufferList *l, int want, int *stride, int *frames) {
    for (UInt32 b = 0; b < l->mNumberBuffers; b++) {
        const AudioBuffer *buf = &l->mBuffers[b];
        int n = (int)buf->mNumberChannels;
        if (want < n) {
            if (!buf->mData || !n) return NULL;
            *stride = n;
            *frames = (int)(buf->mDataByteSize / (sizeof(float) * n));
            return (float *)buf->mData + want;
        }
        want -= n;
    }
    return NULL;
}

OSStatus rs_io_proc(AudioObjectID dev, const AudioTimeStamp *now, const AudioBufferList *in,
                    const AudioTimeStamp *inTime, AudioBufferList *out, const AudioTimeStamp *outTime,
                    void *client) {
    RSEngine *e = client;
    atomic_fetch_add_explicit(&e->callbacks, 1, memory_order_relaxed);
    for (UInt32 b = 0; b < out->mNumberBuffers; b++)
        if (out->mBuffers[b].mData) memset(out->mBuffers[b].mData, 0, out->mBuffers[b].mDataByteSize);

    int sl = 1, sr = 1, frames = 0, fr = 0;
    float *dl = locate(out, e->outOffset, &sl, &frames);
    float *dr = locate(out, e->outOffset + 1, &sr, &fr);
    if (!dl) return noErr;
    if (dr && fr < frames) frames = fr;

    // Anything past the 7.1 channels is unused.
    int inCh = e->inChannels >= RS_CHANNELS ? RS_CHANNELS : e->inChannels;
    const float *src[RS_CHANNELS]; int stride[RS_CHANNELS], avail[RS_CHANNELS];
    for (int c = 0; c < inCh; c++) {
        stride[c] = 1; avail[c] = 0;
        src[c] = in ? locate(in, e->inOffset + c, &stride[c], &avail[c]) : NULL;
    }
    for (int done = 0; done < frames;) {
        int n = frames - done < BLOCK ? frames - done : BLOCK;
        const float *p[RS_CHANNELS];
        for (int c = 0; c < inCh; c++) {
            if (!src[c] || avail[c] < done + n) { p[c] = NULL; continue; }
            for (int i = 0; i < n; i++) e->scratch[c][i] = src[c][(done + i) * stride[c]];
            p[c] = e->scratch[c];
        }
        process_block(e, p, inCh, e->outL, e->outR, n);
        for (int i = 0; i < n; i++) {
            if (dr) { dl[(done + i) * sl] = e->outL[i]; dr[(done + i) * sr] = e->outR[i]; }
            else dl[(done + i) * sl] = .5f * (e->outL[i] + e->outR[i]);
        }
        done += n;
    }
    return noErr;
}
