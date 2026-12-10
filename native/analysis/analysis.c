#define _POSIX_C_SOURCE 200809L

#include "analysis.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

/// Portage de lib/data/chromaprint.dart et de la partie log-mel de
/// lib/data/log_mel.dart. Les constantes et l’ordre des opérations sont
/// ceux du Dart, pour que les gabarits déjà stockés restent valables.

static const double k_pi = 3.141592653589793;

enum {
  k_sample_rate = 11025,
  k_frame = 4096,
  k_hop = 1365,
  k_overlap = 4096 - 1365,
  k_bands = 12,
  k_min_freq = 28,
  k_max_freq = 3520,
  k_chroma_keep = 8,
  k_filter_taps = 5,
  k_integral_keep = 17,
  k_classifiers = 16,
  k_mel_rate = 8000,
  k_mel_frame = 256,
  k_mel_bands = 40,
  k_mel_hop = 80,
  k_mel_bins = 129,
  k_mel_max = 180000 * 8000 / 1000
};

static const double k_filter[k_filter_taps] = {0.25, 0.75, 1.0, 0.75, 0.25};
static const int k_gray[4] = {0, 1, 3, 2};

typedef struct Classifier {
  int type;
  int y;
  int height;
  int width;
  double t0;
  double t1;
  double t2;
} Classifier;

static const Classifier k_classifier[k_classifiers] = {
    {0, 4, 3, 15, 1.98215, 2.35817, 2.63523},
    {4, 4, 6, 15, -1.03809, -0.651211, -0.282167},
    {1, 0, 4, 16, -0.298702, 0.119262, 0.558497},
    {3, 8, 2, 12, -0.105439, 0.0153946, 0.135898},
    {3, 4, 4, 8, -0.142891, 0.0258736, 0.200632},
    {4, 0, 3, 5, -0.826319, -0.590612, -0.368214},
    {1, 2, 2, 9, -0.557409, -0.233035, 0.0534525},
    {2, 7, 3, 4, -0.0646826, 0.00620476, 0.0784847},
    {2, 6, 2, 16, -0.192387, -0.029699, 0.215855},
    {2, 1, 3, 2, -0.0397818, -0.00568076, 0.0292026},
    {5, 10, 1, 15, -0.53823, -0.369934, -0.190235},
    {3, 6, 2, 10, -0.124877, 0.0296483, 0.139239},
    {2, 1, 1, 14, -0.101475, 0.0225617, 0.231971},
    {3, 5, 6, 4, -0.0799915, -0.00729616, 0.063262},
    {1, 9, 2, 12, -0.272556, 0.019424, 0.302559},
    {3, 4, 2, 14, -0.164292, -0.0321188, 0.0846339},
};

typedef struct FftPlan {
  int n;
  int *bitrev;
  double *tw_re;
  double *tw_im;
} FftPlan;

typedef struct RealFft {
  int n;
  int half;
  FftPlan plan;
  double *re;
  double *im;
  double *tw_re;
  double *tw_im;
} RealFft;

typedef struct Resampler {
  double *buffer;
  int max_samples;
  int produced;
  int consumed;
  int has_previous;
  int16_t previous;
} Resampler;

struct PodavioAnalysis {
  int16_t pending[k_frame];
  int pending_count;
  uint32_t *fingerprint;
  int fingerprint_count;
  int fingerprint_cap;
  int64_t fingerprint_us;
  int notes[k_frame / 2];
  double window[k_frame];
  RealFft chroma_fft;
  double chroma[k_chroma_keep][k_bands];
  int chroma_offset;
  int chroma_size;
  double integral[k_integral_keep][k_bands];
  int integral_length;
  double power[k_frame / 2];
  double features[k_bands];
  double filtered[k_bands];
  Resampler mel;
  RealFft mel_fft;
  double mel_window[k_mel_frame];
  double mel_filters[k_mel_bands][k_mel_bins];
  int mel_start[k_mel_bands];
  int mel_end[k_mel_bands];
  int64_t log_mel_us;
};

static int64_t now_us(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (int64_t)ts.tv_sec * 1000000 + ts.tv_nsec / 1000;
}

static int plan_init(FftPlan *plan, int n) {
  plan->n = n;
  plan->bitrev = calloc((size_t)n, sizeof(int));
  plan->tw_re = calloc((size_t)n / 2, sizeof(double));
  plan->tw_im = calloc((size_t)n / 2, sizeof(double));
  if (plan->bitrev == NULL || plan->tw_re == NULL || plan->tw_im == NULL) return 0;
  int j = 0;
  for (int i = 0; i < n; i++) {
    plan->bitrev[i] = j;
    int bit = n >> 1;
    while ((j & bit) != 0) {
      j ^= bit;
      bit >>= 1;
    }
    j ^= bit;
  }
  for (int t = 0; t < n / 2; t++) {
    double theta = -2.0 * k_pi * (double)t / (double)n;
    plan->tw_re[t] = cos(theta);
    plan->tw_im[t] = sin(theta);
  }
  return 1;
}

static void plan_free(FftPlan *plan) {
  free(plan->bitrev);
  free(plan->tw_re);
  free(plan->tw_im);
}

static void fft_apply(const FftPlan *plan, double *re, double *im) {
  const int n = plan->n;
  for (int i = 0; i < n; i++) {
    int j = plan->bitrev[i];
    if (i < j) {
      double swap_re = re[i];
      re[i] = re[j];
      re[j] = swap_re;
      double swap_im = im[i];
      im[i] = im[j];
      im[j] = swap_im;
    }
  }
  for (int length = 2; length <= n; length <<= 1) {
    int half = length >> 1;
    int step = n / length;
    for (int start = 0; start < n; start += length) {
      for (int k = 0; k < half; k++) {
        int t = k * step;
        double wr = plan->tw_re[t];
        double wi = plan->tw_im[t];
        int odd = start + k + half;
        double odd_re = re[odd];
        double odd_im = im[odd];
        double mixed_re = wr * odd_re - wi * odd_im;
        double mixed_im = wr * odd_im + wi * odd_re;
        int even = start + k;
        double even_re = re[even];
        double even_im = im[even];
        re[even] = even_re + mixed_re;
        im[even] = even_im + mixed_im;
        re[odd] = even_re - mixed_re;
        im[odd] = even_im - mixed_im;
      }
    }
  }
}

static int real_init(RealFft *fft, int n) {
  fft->n = n;
  fft->half = n >> 1;
  fft->re = calloc((size_t)fft->half, sizeof(double));
  fft->im = calloc((size_t)fft->half, sizeof(double));
  fft->tw_re = calloc((size_t)fft->half, sizeof(double));
  fft->tw_im = calloc((size_t)fft->half, sizeof(double));
  if (fft->re == NULL || fft->im == NULL || fft->tw_re == NULL || fft->tw_im == NULL) return 0;
  if (!plan_init(&fft->plan, fft->half)) return 0;
  for (int k = 0; k < fft->half; k++) {
    double theta = -2.0 * k_pi * (double)k / (double)n;
    fft->tw_re[k] = cos(theta);
    fft->tw_im[k] = sin(theta);
  }
  return 1;
}

static void real_free(RealFft *fft) {
  plan_free(&fft->plan);
  free(fft->re);
  free(fft->im);
  free(fft->tw_re);
  free(fft->tw_im);
}

static void real_unpack(const RealFft *fft, double *power, int power_len) {
  const int h = fft->half;
  double zr0 = fft->re[0];
  double zi0 = fft->im[0];
  double dc = zr0 + zi0;
  power[0] = dc * dc;
  if (power_len > h) {
    double nyquist = zr0 - zi0;
    power[h] = nyquist * nyquist;
  }
  int limit = power_len < h ? power_len : h;
  for (int k = 1; k < limit; k++) {
    double zr = fft->re[k];
    double zi = fft->im[k];
    int mirror = h - k;
    double zr2 = fft->re[mirror];
    double zi2 = fft->im[mirror];
    double even_r = 0.5 * (zr + zr2);
    double even_i = 0.5 * (zi - zi2);
    double odd_r = 0.5 * (zr - zr2);
    double odd_i = 0.5 * (zi + zi2);
    double wr = fft->tw_re[k];
    double wi = fft->tw_im[k];
    double rot_r = wr * odd_i + wi * odd_r;
    double rot_i = -wr * odd_r + wi * odd_i;
    double xr = even_r + rot_r;
    double xi = even_i + rot_i;
    power[k] = xr * xr + xi * xi;
  }
}

static void power_windowed(RealFft *fft, const int16_t *frame, const double *window, double *power, int power_len) {
  const int h = fft->half;
  for (int i = 0; i < h; i++) {
    int even = i * 2;
    fft->re[i] = (double)frame[even] * window[even];
    fft->im[i] = (double)frame[even + 1] * window[even + 1];
  }
  fft_apply(&fft->plan, fft->re, fft->im);
  real_unpack(fft, power, power_len);
}

static void power_real(RealFft *fft, const double *input, double *power, int power_len) {
  const int h = fft->half;
  for (int i = 0; i < h; i++) {
    int even = i * 2;
    fft->re[i] = input[even];
    fft->im[i] = input[even + 1];
  }
  fft_apply(&fft->plan, fft->re, fft->im);
  real_unpack(fft, power, power_len);
}

static int freq_to_index(double freq) {
  return (int)round(4096.0 * freq / 11025.0);
}

static void build_notes(int *notes) {
  for (int i = 0; i < k_frame / 2; i++) notes[i] = -1;
  int min_index = freq_to_index((double)k_min_freq);
  if (min_index < 1) min_index = 1;
  int max_index = freq_to_index((double)k_max_freq);
  if (max_index > k_frame / 2) max_index = k_frame / 2;
  const double base = 440.0 / 16.0;
  for (int bin = min_index; bin < max_index; bin++) {
    double freq = (double)((int64_t)bin * k_sample_rate) / (double)k_frame;
    double octave = log(freq / base) / log(2.0);
    double note = (double)k_bands * (octave - floor(octave));
    int index = (int)floor(note);
    if (index >= k_bands) index = k_bands - 1;
    if (index < 0) index = 0;
    notes[bin] = index;
  }
}

static void build_window(double *window) {
  const double scale = 1.0 / 32767.0;
  const int last = k_frame - 1;
  for (int i = 0; i < k_frame; i++) {
    window[i] = scale * (0.54 - 0.46 * cos((double)i * 2.0 * k_pi / (double)last));
  }
}

static double hz_to_mel(double hz) {
  return 2595.0 * log(1.0 + hz / 700.0) / log(10.0);
}

static double mel_to_hz(double mel) {
  return 700.0 * (pow(10.0, mel / 2595.0) - 1.0);
}

static void build_mel(PodavioAnalysis *analysis) {
  const int last = k_mel_frame - 1;
  for (int i = 0; i < k_mel_frame; i++) {
    analysis->mel_window[i] = 0.5 - 0.5 * cos(2.0 * k_pi * (double)i / (double)last);
  }
  double low = hz_to_mel(0);
  double high = hz_to_mel((double)k_mel_rate / 2.0);
  double points[k_mel_bands + 2];
  double bins[k_mel_bands + 2];
  for (int i = 0; i < k_mel_bands + 2; i++) {
    double mel = low + (high - low) * (double)i / (double)(k_mel_bands + 1);
    points[i] = mel_to_hz(mel);
    bins[i] = (double)(k_mel_frame + 1) * points[i] / (double)k_mel_rate;
  }
  for (int band = 0; band < k_mel_bands; band++) {
    double left = bins[band];
    double center = bins[band + 1];
    double right = bins[band + 2];
    int start = 0;
    int end = 0;
    int seen = 0;
    for (int bin = 0; bin < k_mel_bins; bin++) {
      double weight = 0;
      if (!((double)bin < left || (double)bin > right || center == left || right == center)) {
        weight = (double)bin <= center ? ((double)bin - left) / (center - left)
                                       : (right - (double)bin) / (right - center);
      }
      analysis->mel_filters[band][bin] = weight;
      if (weight != 0) {
        if (!seen) {
          start = bin;
          seen = 1;
        }
        end = bin + 1;
      }
    }
    analysis->mel_start[band] = seen ? start : 0;
    analysis->mel_end[band] = seen ? end : 0;
  }
}

static int push_fingerprint(PodavioAnalysis *analysis, uint32_t value) {
  if (analysis->fingerprint_count == analysis->fingerprint_cap) {
    int cap = analysis->fingerprint_cap == 0 ? 256 : analysis->fingerprint_cap * 2;
    uint32_t *next = realloc(analysis->fingerprint, (size_t)cap * sizeof(uint32_t));
    if (next == NULL) return 0;
    analysis->fingerprint = next;
    analysis->fingerprint_cap = cap;
  }
  analysis->fingerprint[analysis->fingerprint_count++] = value;
  return 1;
}

static const double *integral_at(const PodavioAnalysis *analysis, int index) {
  return analysis->integral[index % k_integral_keep];
}

static double area(const PodavioAnalysis *analysis, int r1, int c1, int r2, int c2) {
  if (r1 == r2 || c1 == c2) return 0;
  if (r1 == 0) {
    const double *row = integral_at(analysis, r2 - 1);
    if (c1 == 0) return row[c2 - 1];
    return row[c2 - 1] - row[c1 - 1];
  }
  const double *top = integral_at(analysis, r1 - 1);
  const double *bottom = integral_at(analysis, r2 - 1);
  if (c1 == 0) return bottom[c2 - 1] - top[c2 - 1];
  return bottom[c2 - 1] - top[c2 - 1] - bottom[c1 - 1] + top[c1 - 1];
}

static double subtract_log(double a, double b) {
  return log((1.0 + a) / (1.0 + b));
}

static double apply_filter(const PodavioAnalysis *analysis, const Classifier *classifier, int x) {
  int y = classifier->y;
  int width = classifier->width;
  int height = classifier->height;
  switch (classifier->type) {
    case 0:
      return subtract_log(area(analysis, x, y, x + width, y + height), 0);
    case 1: {
      int half = height / 2;
      return subtract_log(
          area(analysis, x, y + half, x + width, y + height),
          area(analysis, x, y, x + width, y + half));
    }
    case 2: {
      int half = width / 2;
      return subtract_log(
          area(analysis, x + half, y, x + width, y + height),
          area(analysis, x, y, x + half, y + height));
    }
    case 3: {
      int half_w = width / 2;
      int half_h = height / 2;
      double a = area(analysis, x, y + half_h, x + half_w, y + height) +
                 area(analysis, x + half_w, y, x + width, y + half_h);
      double b = area(analysis, x, y, x + half_w, y + half_h) +
                 area(analysis, x + half_w, y + half_h, x + width, y + height);
      return subtract_log(a, b);
    }
    case 4: {
      int third = height / 3;
      return subtract_log(
          area(analysis, x, y + third, x + width, y + 2 * third),
          area(analysis, x, y, x + width, y + third) +
              area(analysis, x, y + 2 * third, x + width, y + height));
    }
    case 5: {
      int third = width / 3;
      return subtract_log(
          area(analysis, x + third, y, x + 2 * third, y + height),
          area(analysis, x, y, x + third, y + height) +
              area(analysis, x + 2 * third, y, x + width, y + height));
    }
    default:
      return 0;
  }
}

static int quantize(double value, const Classifier *classifier) {
  if (value < classifier->t1) {
    if (value < classifier->t0) return 0;
    return 1;
  }
  if (value < classifier->t2) return 2;
  return 3;
}

static uint32_t subfingerprint(const PodavioAnalysis *analysis, int offset) {
  uint32_t bits = 0;
  for (int i = 0; i < k_classifiers; i++) {
    double value = apply_filter(analysis, &k_classifier[i], offset);
    bits = (bits << 2) | (uint32_t)k_gray[quantize(value, &k_classifier[i])];
  }
  return bits;
}

static void add_integral(PodavioAnalysis *analysis) {
  double *row = analysis->integral[analysis->integral_length % k_integral_keep];
  double sum = 0;
  for (int band = 0; band < k_bands; band++) {
    sum += analysis->filtered[band];
    row[band] = sum;
  }
  if (analysis->integral_length > 0) {
    const double *previous = analysis->integral[(analysis->integral_length - 1) % k_integral_keep];
    for (int band = 0; band < k_bands; band++) row[band] += previous[band];
  }
  analysis->integral_length++;
}

static void push_chroma(PodavioAnalysis *analysis) {
  memcpy(analysis->chroma[analysis->chroma_offset], analysis->features, sizeof(analysis->features));
  analysis->chroma_offset = (analysis->chroma_offset + 1) % k_chroma_keep;
  if (analysis->chroma_size < k_filter_taps) {
    analysis->chroma_size++;
    return;
  }
  int start = (analysis->chroma_offset + k_chroma_keep - k_filter_taps) % k_chroma_keep;
  for (int band = 0; band < k_bands; band++) {
    double sum = 0;
    for (int tap = 0; tap < k_filter_taps; tap++) {
      sum += analysis->chroma[(start + tap) % k_chroma_keep][band] * k_filter[tap];
    }
    analysis->filtered[band] = sum;
  }
  double squares = 0;
  for (int band = 0; band < k_bands; band++) {
    squares += analysis->filtered[band] * analysis->filtered[band];
  }
  double norm = squares > 0 ? sqrt(squares) : 0;
  if (norm < 0.01) {
    for (int band = 0; band < k_bands; band++) analysis->filtered[band] = 0;
  } else {
    for (int band = 0; band < k_bands; band++) analysis->filtered[band] /= norm;
  }
  add_integral(analysis);
  if (analysis->integral_length >= 16) {
    push_fingerprint(analysis, subfingerprint(analysis, analysis->integral_length - 16));
  }
}

static void consume_frame(PodavioAnalysis *analysis, const int16_t *frame) {
  power_windowed(&analysis->chroma_fft, frame, analysis->window, analysis->power, k_frame / 2);
  for (int band = 0; band < k_bands; band++) analysis->features[band] = 0;
  for (int bin = 0; bin < k_frame / 2; bin++) {
    int note = analysis->notes[bin];
    if (note < 0) continue;
    analysis->features[note] += analysis->power[bin];
  }
  push_chroma(analysis);
}

static void add_samples(PodavioAnalysis *analysis, const int16_t *samples, int count) {
  int64_t started = now_us();
  int offset = 0;
  while (offset < count) {
    int need = k_frame - analysis->pending_count;
    int take = count - offset;
    if (take > need) take = need;
    memcpy(analysis->pending + analysis->pending_count, samples + offset, (size_t)take * sizeof(int16_t));
    analysis->pending_count += take;
    offset += take;
    if (analysis->pending_count == k_frame) {
      consume_frame(analysis, analysis->pending);
      memmove(analysis->pending, analysis->pending + k_hop, (size_t)k_overlap * sizeof(int16_t));
      analysis->pending_count = k_overlap;
    }
  }
  analysis->fingerprint_us += now_us() - started;
}

static void resample_chunk(Resampler *mel, const int16_t *chunk, int count) {
  if (count <= 0 || mel->produced >= mel->max_samples) return;
  while (mel->produced < mel->max_samples) {
    double position = (double)((int64_t)mel->produced * k_sample_rate) / (double)k_mel_rate;
    int index = (int)floor(position);
    int local = index - mel->consumed;
    int next = local + 1;
    if (next >= count) break;
    double left = local >= 0 ? (double)chunk[local] : (double)(mel->has_previous ? mel->previous : chunk[0]);
    double right = (double)chunk[next];
    double frac = position - (double)index;
    mel->buffer[mel->produced] = left + (right - left) * frac;
    mel->produced++;
  }
  mel->previous = chunk[count - 1];
  mel->has_previous = 1;
  mel->consumed += count;
}

static void resample_finish(Resampler *mel) {
  if (!mel->has_previous) return;
  while (mel->produced < mel->max_samples) {
    double position = (double)((int64_t)mel->produced * k_sample_rate) / (double)k_mel_rate;
    int index = (int)floor(position);
    if (index + 1 < mel->consumed) break;
    if (index >= mel->consumed) break;
    mel->buffer[mel->produced] = (double)mel->previous;
    mel->produced++;
  }
}

static void normalize(double *frame, int length) {
  double squares = 0;
  for (int i = 0; i < length; i++) squares += frame[i] * frame[i];
  if (squares < 1e-12) return;
  double inverse = 1.0 / sqrt(squares);
  for (int i = 0; i < length; i++) frame[i] *= inverse;
}

static uint8_t *encode_log_mel(PodavioAnalysis *analysis, int *bytes_out) {
  resample_finish(&analysis->mel);
  int produced = analysis->mel.produced;
  if (produced < k_mel_frame) {
    *bytes_out = 0;
    return NULL;
  }
  int frame_count = 1 + (produced - k_mel_frame) / k_mel_hop;
  uint8_t *bytes = malloc((size_t)frame_count * k_mel_bands * 4);
  if (bytes == NULL) {
    *bytes_out = 0;
    return NULL;
  }
  double frame[k_mel_frame];
  double powers[k_mel_bins];
  double bands[k_mel_bands];
  int64_t started = now_us();
  for (int index = 0; index < frame_count; index++) {
    int offset = index * k_mel_hop;
    for (int i = 0; i < k_mel_frame; i++) {
      frame[i] = analysis->mel.buffer[offset + i] * analysis->mel_window[i];
    }
    power_real(&analysis->mel_fft, frame, powers, k_mel_bins);
    double total = 0;
    for (int bin = 0; bin < k_mel_bins; bin++) total += powers[bin];
    memset(bands, 0, sizeof(bands));
    if (total > 1e-8) {
      for (int band = 0; band < k_mel_bands; band++) {
        double energy = 0;
        int end = analysis->mel_end[band];
        for (int bin = analysis->mel_start[band]; bin < end; bin++) {
          energy += analysis->mel_filters[band][bin] * powers[bin];
        }
        bands[band] = log(energy + 1e-10);
      }
      normalize(bands, k_mel_bands);
    }
    float *out = (float *)(bytes + (size_t)index * k_mel_bands * 4);
    for (int band = 0; band < k_mel_bands; band++) out[band] = (float)bands[band];
  }
  analysis->log_mel_us = now_us() - started;
  *bytes_out = frame_count * k_mel_bands * 4;
  return bytes;
}

PodavioAnalysis *podavio_analysis_create(void) {
  PodavioAnalysis *analysis = calloc(1, sizeof(*analysis));
  if (analysis == NULL) return NULL;
  analysis->chroma_size = 1;
  analysis->mel.max_samples = k_mel_max;
  analysis->mel.buffer = calloc((size_t)k_mel_max, sizeof(double));
  if (analysis->mel.buffer == NULL || !real_init(&analysis->chroma_fft, k_frame) ||
      !real_init(&analysis->mel_fft, k_mel_frame)) {
    podavio_analysis_destroy(analysis);
    return NULL;
  }
  build_notes(analysis->notes);
  build_window(analysis->window);
  build_mel(analysis);
  return analysis;
}

void podavio_analysis_add_s16le(PodavioAnalysis *analysis, const void *bytes, int nbytes) {
  if (analysis == NULL || bytes == NULL || nbytes < 2) return;
  int count = nbytes / 2;
  const uint8_t *raw = bytes;
  if (((uintptr_t)raw & 1) == 0) {
    add_samples(analysis, (const int16_t *)raw, count);
    resample_chunk(&analysis->mel, (const int16_t *)raw, count);
    return;
  }
  int16_t stack[2048];
  int offset = 0;
  while (offset < count) {
    int take = count - offset;
    if (take > 2048) take = 2048;
    memcpy(stack, raw + (size_t)offset * 2, (size_t)take * 2);
    add_samples(analysis, stack, take);
    resample_chunk(&analysis->mel, stack, take);
    offset += take;
  }
}

void podavio_analysis_finish(PodavioAnalysis *analysis, PodavioAnalysisBytes *out) {
  memset(out, 0, sizeof(*out));
  if (analysis == NULL) return;
  int count = analysis->fingerprint_count;
  if (count > 0) {
    uint8_t *bytes = malloc((size_t)count * 4);
    if (bytes != NULL) {
      for (int i = 0; i < count; i++) {
        uint32_t value = analysis->fingerprint[i];
        bytes[i * 4] = (uint8_t)(value & 0xff);
        bytes[i * 4 + 1] = (uint8_t)((value >> 8) & 0xff);
        bytes[i * 4 + 2] = (uint8_t)((value >> 16) & 0xff);
        bytes[i * 4 + 3] = (uint8_t)((value >> 24) & 0xff);
      }
      out->fingerprint = bytes;
      out->fingerprint_bytes = count * 4;
    }
  }
  out->fingerprint_ms = (int)(analysis->fingerprint_us / 1000);
  int mel_bytes = 0;
  out->log_mel = encode_log_mel(analysis, &mel_bytes);
  out->log_mel_bytes = mel_bytes;
  out->log_mel_ms = (int)(analysis->log_mel_us / 1000);
}

void podavio_analysis_bytes_free(PodavioAnalysisBytes *out) {
  if (out == NULL) return;
  free(out->fingerprint);
  free(out->log_mel);
  out->fingerprint = NULL;
  out->log_mel = NULL;
}

void podavio_analysis_destroy(PodavioAnalysis *analysis) {
  if (analysis == NULL) return;
  free(analysis->fingerprint);
  free(analysis->mel.buffer);
  real_free(&analysis->chroma_fft);
  real_free(&analysis->mel_fft);
  free(analysis);
}
