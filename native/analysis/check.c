#include "analysis.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/// Compare le cœur C au gabarit produit par Dart.
///
/// Usage : podavio-analysis fichier.pcm empreinte.bin logmel.bin
/// Le log-mel peut être un fichier vide quand le PCM est trop court.
static int read_file(const char *path, uint8_t **out, int *length) {
  FILE *file = fopen(path, "rb");
  if (file == NULL) return 0;
  if (fseek(file, 0, SEEK_END) != 0) {
    fclose(file);
    return 0;
  }
  long size = ftell(file);
  if (size < 0 || size > 64 * 1024 * 1024) {
    fclose(file);
    return 0;
  }
  if (fseek(file, 0, SEEK_SET) != 0) {
    fclose(file);
    return 0;
  }
  uint8_t *bytes = malloc((size_t)size + 1);
  if (bytes == NULL) {
    fclose(file);
    return 0;
  }
  if (size > 0 && fread(bytes, 1, (size_t)size, file) != (size_t)size) {
    free(bytes);
    fclose(file);
    return 0;
  }
  fclose(file);
  *out = bytes;
  *length = (int)size;
  return 1;
}

static int same(const char *label, const uint8_t *got, int got_len, const uint8_t *want, int want_len) {
  if (got_len != want_len || (want_len > 0 && memcmp(got, want, (size_t)want_len) != 0)) {
    int shown = got_len < want_len ? got_len : want_len;
    int index = 0;
    while (index < shown && got[index] == want[index]) index++;
    fprintf(
        stderr,
        "%s : %d octets obtenus, %d attendus, premier écart à %d\n",
        label,
        got_len,
        want_len,
        index);
    return 0;
  }
  return 1;
}

int main(int argc, char **argv) {
  if (argc != 4) {
    fprintf(stderr, "usage: %s pcm empreinte logmel\n", argv[0]);
    return 2;
  }
  uint8_t *pcm = NULL;
  int pcm_len = 0;
  uint8_t *want_fp = NULL;
  int want_fp_len = 0;
  uint8_t *want_mel = NULL;
  int want_mel_len = 0;
  if (!read_file(argv[1], &pcm, &pcm_len) || !read_file(argv[2], &want_fp, &want_fp_len) ||
      !read_file(argv[3], &want_mel, &want_mel_len)) {
    fprintf(stderr, "lecture impossible\n");
    free(pcm);
    free(want_fp);
    free(want_mel);
    return 1;
  }
  PodavioAnalysis *analysis = podavio_analysis_create();
  if (analysis == NULL) {
    fprintf(stderr, "création impossible\n");
    free(pcm);
    free(want_fp);
    free(want_mel);
    return 1;
  }
  int offset = 0;
  while (offset < pcm_len) {
    int chunk = pcm_len - offset;
    if (chunk > 8192 * 2) chunk = 8192 * 2;
    podavio_analysis_add_s16le(analysis, pcm + offset, chunk);
    offset += chunk;
  }
  PodavioAnalysisBytes got;
  memset(&got, 0, sizeof(got));
  podavio_analysis_finish(analysis, &got);
  int ok = same("empreinte", got.fingerprint, got.fingerprint_bytes, want_fp, want_fp_len);
  const uint8_t *mel = got.log_mel;
  int mel_len = got.log_mel_bytes;
  uint8_t empty = 0;
  if (mel == NULL) {
    mel = &empty;
    mel_len = 0;
  }
  if (!same("log-mel", mel, mel_len, want_mel, want_mel_len)) ok = 0;
  podavio_analysis_bytes_free(&got);
  podavio_analysis_destroy(analysis);
  free(pcm);
  free(want_fp);
  free(want_mel);
  return ok ? 0 : 1;
}
