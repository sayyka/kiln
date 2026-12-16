// The sound engine: 10-band EQ, bass and treble controls, automatic headroom and a peak limiter.
// Plain C with no allocation or locks while audio is running.
#ifndef KILN_CORE_H
#define KILN_CORE_H
#include <stdbool.h>
#include <stdint.h>

#define KILN_BANDS 10

typedef struct KilnCore KilnCore;

KilnCore *kiln_create(double sampleRate);
void kiln_destroy(KilnCore *k);

// Settings: call from the main thread at any time, including while audio is running.
void kiln_set(KilnCore *k, const float *bandsDB, float bassDB, float trebleDB);
// Loudness change at one frequency for these settings, in dB. Used to draw the curve.
float kiln_response(const float *bandsDB, float bassDB, float trebleDB, double hz);
double kiln_band_hz(int band);

// Interleaved-agnostic stereo processing. stride is the distance between samples of one channel.
void kiln_process(KilnCore *k, const float *inL, const float *inR, int inStride,
                  float *outL, float *outR, int outStride, int frames);

bool kiln_take_limiting(KilnCore *k); // true if the limiter worked since the last call
bool kiln_heard_sound(KilnCore *k);   // true once any non-silent input has arrived

#ifdef __APPLE__
#include <CoreAudio/CoreAudio.h>
OSStatus kiln_start(KilnCore *k, AudioObjectID device);
void kiln_stop(KilnCore *k);
#endif
#endif
