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
  });

  final String name;
  final String url;
  final int bytes;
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

/// Catalogue actuel : un seul modèle. D’autres pourront s’ajouter ici.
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

/// Premier modèle téléchargé qui couvre [language].
String? pickAsrModelId({
  required String? language,
  required Iterable<String> downloadedIds,
}) {
  final downloaded = downloadedIds.toSet();
  for (final model in asrCatalog) {
    if (!downloaded.contains(model.id)) continue;
    if (model.coversLanguage(language)) return model.id;
  }
  return null;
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
