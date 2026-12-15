#ifndef PODAVIO_ANALYSIS_H
#define PODAVIO_ANALYSIS_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Empreinte Chromaprint et log-mel, mêmes octets que le portage Dart.
///
/// L’entrée est du PCM mono 16 bits little-endian à 11 025 Hz, le format
/// déjà écrit par les plugins de décodage.
typedef struct PodavioAnalysis PodavioAnalysis;

typedef struct PodavioAnalysisBytes {
  uint8_t *fingerprint;
  int fingerprint_bytes;
  int fingerprint_ms;
  uint8_t *log_mel;
  int log_mel_bytes;
  int log_mel_ms;
} PodavioAnalysisBytes;

PodavioAnalysis *podavio_analysis_create(void);

/// [nbytes] est tronqué au pair. Un pointeur nul ou une longueur nulle
/// ne fait rien.
void podavio_analysis_add_s16le(
    PodavioAnalysis *analysis,
    const void *bytes,
    int nbytes);

void podavio_analysis_finish(PodavioAnalysis *analysis, PodavioAnalysisBytes *out);

void podavio_analysis_bytes_free(PodavioAnalysisBytes *out);

void podavio_analysis_destroy(PodavioAnalysis *analysis);

#ifdef __cplusplus
}
#endif

#endif
