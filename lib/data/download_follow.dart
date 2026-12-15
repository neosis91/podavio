/// Octets déjà sur le disque avant de lancer le décodage.
///
/// En dessous, le décodeur n’a souvent que l’étiquette ID3 et il
/// rattrape tout de suite l’écriture.
const followDownloadMinBytes = 256 * 1024;

/// Un MP3 encore incomplet peut être décodé au fil de l’écriture.
///
/// Un M4A non : l’atome `moov` est souvent à la fin, et le décodeur
/// devrait tout recommencer. Sans taille totale, on ne sait pas quand
/// le fichier est fini, donc on attend le téléchargement.
bool canFollowDownload({
  required String? mimeType,
  required String url,
  required int received,
  required int total,
}) {
  if (total <= followDownloadMinBytes) return false;
  if (received < followDownloadMinBytes || received >= total) return false;
  return _knownMp3(mimeType, url);
}

bool _knownMp3(String? mimeType, String url) {
  final mime = mimeType?.toLowerCase() ?? '';
  if (mime.contains('mp4') ||
      mime.contains('m4a') ||
      mime.contains('aac') ||
      mime.contains('ogg') ||
      mime.contains('opus') ||
      mime.contains('wav') ||
      mime.contains('flac')) {
    return false;
  }
  if (mime.contains('mpeg') || mime.contains('mp3')) return true;
  final path = Uri.tryParse(url)?.path.toLowerCase() ?? url.toLowerCase();
  return path.endsWith('.mp3');
}
