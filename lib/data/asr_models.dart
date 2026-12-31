/// Durée d’un morceau de transcription locale progressive.
const transcriptChunkMs = 20000;

/// Langues prises en charge par Parakeet TDT 0.6B v3.
const parakeetV3Languages = <String>{
  'bg',
  'hr',
  'cs',
  'da',
  'nl',
  'en',
  'et',
  'fi',
  'fr',
  'de',
  'el',
  'hu',
  'it',
  'lv',
  'lt',
  'mt',
  'pl',
  'pt',
  'ro',
  'sk',
  'sl',
  'es',
  'sv',
  'ru',
  'uk',
};

enum AsrModelKind { parakeet, whisper }

/// Fichier à télécharger pour un modèle.
class AsrModelFile {
  const AsrModelFile({
    required this.name,
    required this.url,
    required this.bytes,
    this.sha256,
  });

  final String name;
  final String url;
  final int bytes;
  final String? sha256;
}

/// Modèle proposé au téléchargement. Rien n’est récupéré sans action.
class AsrModelSpec {
  const AsrModelSpec({
    required this.id,
    required this.kind,
    required this.titleKey,
    required this.license,
    required this.attribution,
    required this.files,
    required this.languages,
  });

  final String id;
  final AsrModelKind kind;
  final String titleKey;
  final String license;
  final String attribution;
  final List<AsrModelFile> files;
  final Set<String>? languages;

  int get bytes => files.fold(0, (sum, file) => sum + file.bytes);

  /// `true` si la langue du flux est absente ou couverte.
  /// Une langue déclarée hors liste n’est pas transcrite localement.
  bool coversLanguage(String? language) {
    final code = languageCode(language);
    if (languages == null) return true;
    if (code.isEmpty) return true;
    return languages!.contains(code);
  }
}

const sileroVadFile = AsrModelFile(
  name: 'silero_vad.onnx',
  url: 'https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/silero_vad.onnx',
  bytes: 643854,
);

const parakeetModelId = 'parakeet-tdt-0.6b-v3-int8';
const whisperModelId = 'whisper-small-int8';
const automaticAsrModelId = 'automatic';

/// Langues du Whisper multilingue (codes Whisper).
const whisperLanguages = <String>{
  'af',
  'am',
  'ar',
  'as',
  'az',
  'ba',
  'be',
  'bg',
  'bn',
  'bo',
  'br',
  'bs',
  'ca',
  'cs',
  'cy',
  'da',
  'de',
  'el',
  'en',
  'es',
  'et',
  'eu',
  'fa',
  'fi',
  'fo',
  'fr',
  'gl',
  'gu',
  'ha',
  'haw',
  'he',
  'hi',
  'hr',
  'ht',
  'hu',
  'hy',
  'id',
  'is',
  'it',
  'ja',
  'jw',
  'ka',
  'kk',
  'km',
  'kn',
  'ko',
  'la',
  'lb',
  'ln',
  'lo',
  'lt',
  'lv',
  'mg',
  'mi',
  'mk',
  'ml',
  'mn',
  'mr',
  'ms',
  'mt',
  'my',
  'ne',
  'nl',
  'nn',
  'no',
  'oc',
  'pa',
  'pl',
  'ps',
  'pt',
  'ro',
  'ru',
  'sa',
  'sd',
  'si',
  'sk',
  'sl',
  'sn',
  'so',
  'sq',
  'sr',
  'su',
  'sv',
  'sw',
  'ta',
  'te',
  'tg',
  'th',
  'tk',
  'tl',
  'tr',
  'tt',
  'uk',
  'ur',
  'uz',
  'vi',
  'yi',
  'yo',
  'zh',
};

/// Catalogue des modèles téléchargeables. Rien n’est récupéré sans action.
const asrCatalog = <AsrModelSpec>[
  AsrModelSpec(
    id: parakeetModelId,
    kind: AsrModelKind.parakeet,
    titleKey: 'Parakeet TDT 0.6B v3 (int8)',
    license: 'CC-BY-4.0',
    attribution: 'NVIDIA Parakeet TDT 0.6B v3, licensed CC-BY-4.0. ONNX conversion by the sherpa-onnx project.',
    languages: parakeetV3Languages,
    files: [
      AsrModelFile(
        name: 'encoder.int8.onnx',
        url: 'https://huggingface.co/csukuangfj/sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8/resolve/main/encoder.int8.onnx',
        bytes: 653312901,
      ),
      AsrModelFile(
        name: 'decoder.int8.onnx',
        url: 'https://huggingface.co/csukuangfj/sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8/resolve/main/decoder.int8.onnx',
        bytes: 11845274,
      ),
      AsrModelFile(
        name: 'joiner.int8.onnx',
        url: 'https://huggingface.co/csukuangfj/sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8/resolve/main/joiner.int8.onnx',
        bytes: 6355277,
      ),
      AsrModelFile(
        name: 'tokens.txt',
        url: 'https://huggingface.co/csukuangfj/sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8/resolve/main/tokens.txt',
        bytes: 93939,
      ),
    ],
  ),
  AsrModelSpec(
    id: whisperModelId,
    kind: AsrModelKind.whisper,
    titleKey: 'Whisper small (int8)',
    license: 'MIT',
    attribution: 'OpenAI Whisper, licensed MIT. ONNX conversion by the sherpa-onnx project.',
    languages: whisperLanguages,
    files: [
      AsrModelFile(
        name: 'small-encoder.int8.onnx',
        url: 'https://huggingface.co/csukuangfj/sherpa-onnx-whisper-small/resolve/main/small-encoder.int8.onnx',
        bytes: 112442483,
        sha256:
            '4cbe7b22fa9026b843b60a68640c747de05bafb1a11b57edc0e66c232d9f33a9',
      ),
      AsrModelFile(
        name: 'small-decoder.int8.onnx',
        url: 'https://huggingface.co/csukuangfj/sherpa-onnx-whisper-small/resolve/main/small-decoder.int8.onnx',
        bytes: 262226114,
        sha256:
            'acad50b5c782696e91b55914cc5ab4f756f1532f76e22aa6fc615f39fb69a8ee',
      ),
      AsrModelFile(
        name: 'small-tokens.txt',
        url: 'https://huggingface.co/csukuangfj/sherpa-onnx-whisper-small/resolve/main/small-tokens.txt',
        bytes: 816730,
        sha256:
            'b34b360dbb493e781e479794586d661700670d65564001f23024971d1f2fa126',
      ),
    ],
  ),
];

AsrModelSpec? asrModelById(String id) {
  for (final model in asrCatalog) {
    if (model.id == id) return model;
  }
  return null;
}

String languageCode(String? raw) {
  final value = (raw ?? '').trim().toLowerCase();
  if (value.isEmpty) return '';
  final dash = value.indexOf('-');
  return dash < 0 ? value : value.substring(0, dash);
}

String normalizeAsrModelId(String? id) {
  if (id == automaticAsrModelId) return automaticAsrModelId;
  if (id != null && asrModelById(id) != null) return id;
  return automaticAsrModelId;
}

/// Choix pour un épisode : modèle à utiliser, et modèle à télécharger s’il manque.
class AsrChoice {
  const AsrChoice({this.modelId, this.downloadId, this.switchId});

  final String? modelId;
  final String? downloadId;
  final String? switchId;
}

String? bestAsrModelId(String? language) {
  final code = languageCode(language);
  if (code.isEmpty) return whisperModelId;
  if (parakeetV3Languages.contains(code)) return parakeetModelId;
  return whisperModelId;
}

/// Automatique : le meilleur modèle installé pour la langue.
/// Manuel : le modèle forcé, sans bascule automatique.
AsrChoice resolveAsrChoice({
  required String? language,
  required String preferredId,
  required Iterable<String> downloadedIds,
}) {
  final downloaded = downloadedIds.toSet();
  final preference = normalizeAsrModelId(preferredId);
  if (preference != automaticAsrModelId) {
    final chosen = pickAsrModelId(
      language: language,
      downloadedIds: downloaded,
      preferredId: preference,
    );
    return AsrChoice(
      modelId: chosen,
      switchId: chosen == null
          ? suggestedAsrModelId(
              language: language,
              preferredId: preference,
              downloadedIds: downloaded,
            )
          : null,
    );
  }

  final best = bestAsrModelId(language)!;
  if (downloaded.contains(best) &&
      (asrModelById(best)?.coversLanguage(language) ?? false)) {
    return AsrChoice(modelId: best);
  }
  final fallback = best == parakeetModelId ? whisperModelId : parakeetModelId;
  if (downloaded.contains(fallback) &&
      (asrModelById(fallback)?.coversLanguage(language) ?? false)) {
    return AsrChoice(modelId: fallback, downloadId: best);
  }
  return const AsrChoice();
}

/// Modèle choisi, seulement s’il est téléchargé et couvre [language].
String? pickAsrModelId({
  required String? language,
  required Iterable<String> downloadedIds,
  String? preferredId,
}) {
  final downloaded = downloadedIds.toSet();
  final preference = normalizeAsrModelId(preferredId);
  if (preference == automaticAsrModelId) {
    return resolveAsrChoice(
      language: language,
      preferredId: preference,
      downloadedIds: downloaded,
    ).modelId;
  }
  final model = asrModelById(preference);
  if (model == null || !downloaded.contains(model.id)) return null;
  if (!model.coversLanguage(language)) return null;
  return model.id;
}

/// Autre modèle déjà téléchargé qui couvre [language].
String? suggestedAsrModelId({
  required String? language,
  required String preferredId,
  required Iterable<String> downloadedIds,
}) {
  final preference = normalizeAsrModelId(preferredId);
  if (preference == automaticAsrModelId) return null;
  final preferred = asrModelById(preference);
  if (preferred != null && preferred.coversLanguage(language)) return null;
  for (final id in downloadedIds) {
    if (id == preferred?.id) continue;
    final model = asrModelById(id);
    if (model != null && model.coversLanguage(language)) return model.id;
  }
  return null;
}

bool installedAsrModelCovers({
  required String? language,
  required Iterable<String> downloadedIds,
}) {
  for (final id in downloadedIds) {
    final model = asrModelById(id);
    if (model != null && model.coversLanguage(language)) return true;
  }
  return false;
}

bool localTranscriptionSupportsLanguage(String? language) {
  return asrCatalog.any((model) => model.coversLanguage(language));
}

String formatModelSize(int bytes) {
  if (bytes >= 1000 * 1000 * 1000) {
    return '${(bytes / (1000 * 1000 * 1000)).toStringAsFixed(1)} GB';
  }
  if (bytes >= 10 * 1000 * 1000) {
    return '${(bytes / (1000 * 1000)).round()} MB';
  }
  if (bytes >= 1000 * 1000) {
    return '${(bytes / (1000 * 1000)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / 1000).round()} KB';
}
