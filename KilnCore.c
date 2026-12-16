#include "KilnCore.h"
#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

#define FILTERS (KILN_BANDS + 2) // the last two are the bass and treble controls
#define BLOCK 32                 // settings glide once per this many frames
#define CEILING 0.891f           // -1 dBFS
#define MAX_LOOK 1024

// Evenly spaced over what a portable speaker can actually play, instead of the usual 31 Hz to 16 kHz.
static const double HZ[KILN_BANDS] = {60, 110, 200, 380, 700, 1300, 2500, 4700, 8800, 16000};
#define BAND_Q 1.5
// A wide bell at 85 Hz rather than a shelf: it doesn't push the very low notes a small speaker can't play.
#define BASS_HZ 85.0
#define BASS_Q 0.7
#define TREBLE_HZ 9000.0
#define TREBLE_Q 0.7
#define DESIGN_RATE 48000.0

typedef struct { float b0, b1, b2, a1, a2; } Coef;

struct KilnCore {
    double rate;
    _Atomic float target[FILTERS], targetPre;
    _Atomic bool limited, heard;
    // Audio thread only, below.
    float gain[FILTERS], pre, fade;
    float cosw[FILTERS], alpha[FILTERS];
    bool usable[FILTERS];
    Coef c[FILTERS];
    float z1[2][FILTERS], z2[2][FILTERS];
    float glide, fadeStep, release;
    int look, pos;                         // limiter look-ahead, in frames
    float delay[2][MAX_LOOK], box[MAX_LOOK];
    double boxSum;
    float env;
    float qv[MAX_LOOK + 1]; int64_t qi[MAX_LOOK + 1]; int qh, qn; // sliding minimum
    int64_t t;
#ifdef __APPLE__
    AudioObjectID device;
    AudioDeviceIOProcID proc;
#endif
};

double kiln_band_hz(int b) { return HZ[b]; }
static double filterHz(int i) { return i < KILN_BANDS ? HZ[i] : i == KILN_BANDS ? BASS_HZ : TREBLE_HZ; }
static double filterQ(int i) { return i < KILN_BANDS ? BAND_Q : i == KILN_BANDS ? BASS_Q : TREBLE_Q; }

static Coef peaking(float cosw, float alpha, float db) {
    float A = powf(10.f, db / 40.f), n = 1.f / (1.f + alpha / A);
    Coef c = {(1.f + alpha * A) * n, -2.f * cosw * n, (1.f - alpha * A) * n, -2.f * cosw * n, (1.f - alpha / A) * n};
    return c;
}

float kiln_response(const float *bands, float bass, float treble, double hz) {
    double w = 2 * M_PI * hz / DESIGN_RATE, db = 0;
    double c1 = cos(w), s1 = sin(w), c2 = cos(2 * w), s2 = sin(2 * w);
    for (int i = 0; i < FILTERS; i++) {
        float g = i < KILN_BANDS ? bands[i] : i == KILN_BANDS ? bass : treble;
        if (g == 0) continue;
        double w0 = 2 * M_PI * filterHz(i) / DESIGN_RATE;
        Coef c = peaking((float)cos(w0), (float)(sin(w0) / (2 * filterQ(i))), g);
        double nr = c.b0 + c.b1 * c1 + c.b2 * c2, ni = c.b1 * s1 + c.b2 * s2;
        double dr = 1 + c.a1 * c1 + c.a2 * c2, di = c.a1 * s1 + c.a2 * s2;
        db += 10 * log10((nr * nr + ni * ni) / (dr * dr + di * di));
    }
    return (float)db;
}

KilnCore *kiln_create(double rate) {
    KilnCore *k = calloc(1, sizeof *k);
    if (!k) return NULL;
    k->rate = rate;
    k->pre = 1; k->env = 1;
    atomic_store(&k->targetPre, 1.f);
    k->glide = (float)(1 - exp(-BLOCK / (0.03 * rate)));
    k->fadeStep = (float)(1 / (0.08 * rate));
    k->release = (float)(1 - exp(-1 / (0.12 * rate)));
    k->look = (int)(0.003 * rate);
    if (k->look < 8) k->look = 8;
    if (k->look > MAX_LOOK) k->look = MAX_LOOK;
    for (int i = 0; i < k->look; i++) k->box[i] = 1;
    k->boxSum = k->look;
    for (int i = 0; i < FILTERS; i++) {
        double w0 = 2 * M_PI * filterHz(i) / rate;
        k->usable[i] = filterHz(i) < rate * 0.45;
        k->cosw[i] = (float)cos(w0);
        k->alpha[i] = (float)(sin(w0) / (2 * filterQ(i)));
        k->c[i].b0 = 1;
    }
    return k;
}

void kiln_destroy(KilnCore *k) { free(k); }

void kiln_set(KilnCore *k, const float *bands, float bass, float treble) {
    float peak = 0;
    for (int i = 0; i <= 60; i++) {
        float r = kiln_response(bands, bass, treble, 40 * pow(450, i / 60.0));
        if (r > peak) peak = r;
    }
    for (int i = 0; i < KILN_BANDS; i++) atomic_store(&k->target[i], bands[i]);
    atomic_store(&k->target[KILN_BANDS], bass);
    atomic_store(&k->target[KILN_BANDS + 1], treble);
    // Turn down by part of the biggest boost, so the limiter only has to catch the loudest moments.
    atomic_store(&k->targetPre, powf(10.f, -0.6f * peak / 20.f));
}

bool kiln_take_limiting(KilnCore *k) { return atomic_exchange(&k->limited, false); }
bool kiln_heard_sound(KilnCore *k) { return atomic_load(&k->heard); }

static void glide(KilnCore *k) {
    for (int i = 0; i < FILTERS; i++) {
        float want = atomic_load_explicit(&k->target[i], memory_order_relaxed), d = want - k->gain[i];
        if (d == 0 || !k->usable[i]) continue;
        k->gain[i] = fabsf(d) < 0.01f ? want : k->gain[i] + d * k->glide;
        k->c[i] = peaking(k->cosw[i], k->alpha[i], k->gain[i]);
    }
    k->pre += (atomic_load_explicit(&k->targetPre, memory_order_relaxed) - k->pre) * k->glide;
}

static inline float filter(KilnCore *k, int ch, float x) {
    for (int i = 0; i < FILTERS; i++) {
        const Coef *c = &k->c[i];
        float y = c->b0 * x + k->z1[ch][i];
        k->z1[ch][i] = c->b1 * x - c->a1 * y + k->z2[ch][i];
        k->z2[ch][i] = c->b2 * x - c->a2 * y;
        x = y;
    }
    return x;
}

// Look-ahead limiter: the gain is already down when a peak arrives, so nothing clips.
static inline float limiterGain(KilnCore *k, float peak) {
    float want = peak > CEILING ? CEILING / peak : 1.f;
    int cap = k->look + 1;
    while (k->qn && k->qv[(k->qh + k->qn - 1) % cap] >= want) k->qn--;
    int e = (k->qh + k->qn) % cap;
    k->qv[e] = want; k->qi[e] = k->t; k->qn++;
    while (k->qi[k->qh] <= k->t - k->look) { k->qh = (k->qh + 1) % cap; k->qn--; }
    k->t++;
    float low = k->qv[k->qh];
    k->env += (1 - k->env) * k->release;
    if (k->env > low) k->env = low;
    k->boxSum += k->env - k->box[k->pos];
    k->box[k->pos] = k->env;
    return (float)(k->boxSum / k->look);
}

void kiln_process(KilnCore *k, const float *inL, const float *inR, int is,
                  float *outL, float *outR, int os, int frames) {
    bool limited = false, heard = false;
    for (int n = 0; n < frames; n++) {
        if (n % BLOCK == 0) glide(k);
        float l = inL[n * is], r = inR[n * is];
        if (!isfinite(l)) l = 0;
        if (!isfinite(r)) r = 0;
        if (l != 0 || r != 0) heard = true;
        if (k->fade < 1) { k->fade += k->fadeStep; if (k->fade > 1) k->fade = 1; }
        float g = k->pre * k->fade;
        // The tiny offset keeps the filters out of denormal numbers, which are slow.
        l = filter(k, 0, l * g + 1e-20f);
        r = filter(k, 1, r * g + 1e-20f);
        float lg = limiterGain(k, fmaxf(fabsf(l), fabsf(r)));
        if (lg < 0.94f) limited = true;
        k->delay[0][k->pos] = l; k->delay[1][k->pos] = r;
        k->pos = (k->pos + 1) % k->look;
        outL[n * os] = k->delay[0][k->pos] * lg;
        outR[n * os] = k->delay[1][k->pos] * lg;
    }
    if (limited) atomic_store_explicit(&k->limited, true, memory_order_relaxed);
    if (heard) atomic_store_explicit(&k->heard, true, memory_order_relaxed);
}

#if defined(__APPLE__) || defined(KILN_TEST_IO)
// Finds channel ch across a buffer list, whether channels are interleaved or in separate buffers.
static float *channel(const AudioBufferList *list, UInt32 firstBuffer, int ch, int *stride, int *frames) {
    for (UInt32 b = firstBuffer; b < list->mNumberBuffers; b++) {
        const AudioBuffer *buf = &list->mBuffers[b];
        int n = (int)buf->mNumberChannels;
        if (n <= 0 || !buf->mData) continue;
        if (ch < n) {
            *stride = n;
            *frames = (int)(buf->mDataByteSize / (sizeof(float) * n));
            return (float *)buf->mData + ch;
        }
        ch -= n;
    }
    return NULL;
}

static OSStatus ioproc(AudioObjectID dev, const AudioTimeStamp *now, const AudioBufferList *in, const AudioTimeStamp *inT,
                       AudioBufferList *out, const AudioTimeStamp *outT, void *ctx) {
    (void)dev; (void)now; (void)inT; (void)outT;
    KilnCore *k = ctx;
    for (UInt32 b = 0; b < out->mNumberBuffers; b++)
        if (out->mBuffers[b].mData) memset(out->mBuffers[b].mData, 0, out->mBuffers[b].mDataByteSize);
    if (!in || in->mNumberBuffers == 0) return 0;
    // The tap comes last: a speaker with its own microphone puts that first.
    UInt32 first = in->mNumberBuffers - 1;
    if (in->mBuffers[first].mNumberChannels == 1 && first > 0) first--;
    int is, os, isR, osR, inF, outF, f2;
    const float *il = channel(in, first, 0, &is, &inF), *ir = channel(in, first, 1, &isR, &f2);
    float *ol = channel(out, 0, 0, &os, &outF), *or = channel(out, 0, 1, &osR, &f2);
    if (!il || !ol) return 0;
    if (!ir) { ir = il; isR = is; }
    float spare[8192];
    if (!or) { or = spare; osR = os; }
    int frames = inF < outF ? inF : outF;
    if (or == spare && frames * os > 8192) frames = 8192 / os;
    if (is != isR || os != osR) return 0;
    kiln_process(k, il, ir, is, ol, or, os, frames);
    return 0;
}
#endif

#ifdef __APPLE__
OSStatus kiln_start(KilnCore *k, AudioObjectID device) {
    OSStatus s = AudioDeviceCreateIOProcID(device, ioproc, k, &k->proc);
    if (s != noErr) return s;
    k->device = device;
    s = AudioDeviceStart(device, k->proc);
    if (s != noErr) kiln_stop(k);
    return s;
}

void kiln_stop(KilnCore *k) {
    if (!k->proc) return;
    AudioDeviceStop(k->device, k->proc);
    AudioDeviceDestroyIOProcID(k->device, k->proc);
    k->proc = NULL;
}
#endif
