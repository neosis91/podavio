import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:saf_stream/saf_stream.dart';
import 'package:saf_util/saf_util.dart';

import 'download_service.dart';
import 'playback_file.dart';
import 'transcript_parser.dart';

/// Dossier de repli quand le `.vtt` ne peut pas être écrit près de l’audio.
const transcriptFolder = 'transcripts';

/// `episode.mp3` → `episode.vtt`.
String vttFileName(String audioName) {
  final base = p.basename(audioName);
  final dot = base.lastIndexOf('.');
  final stem = dot <= 0 ? base : base.substring(0, dot);
  return '$stem.vtt';
}

/// URI du dossier SAF qui contient [documentUri], ou `null`.
String? safTreeUri(String documentUri) {
  final uri = Uri.tryParse(documentUri);
  if (uri == null) return null;
  final path = uri.path;
  final index = path.indexOf('/document/');
  if (index <= 0) return null;
  return uri
      .replace(path: path.substring(0, index), query: '', fragment: '')
      .toString();
}

Future<Directory> appTranscriptDirectory([Directory? override]) async {
  if (override != null) {
    await override.create(recursive: true);
    return override;
  }
  final root = await getApplicationSupportDirectory();
  final dir = Directory(p.join(root.path, transcriptFolder));
  await dir.create(recursive: true);
  return dir;
}

File fallbackTranscriptFile(Directory directory, int episodeId) {
  return File(p.join(directory.path, 'episode-$episodeId.vtt'));
}

/// Écrit le WebVTT à côté de l’audio téléchargé, sinon dans le dossier de repli.
Future<String?> writeLocalTranscriptVtt({
  required int episodeId,
  required String? downloadPath,
  required List<TranscriptCue> cues,
  Directory? fallbackDirectory,
}) async {
  if (cues.isEmpty) return null;
  final body = writeVtt(cues);
  final bytes = Uint8List.fromList(utf8.encode(body));
  final stored = downloadPath?.trim() ?? '';
  try {
    final beside = await _writeBesideAudio(stored, bytes);
    if (beside != null) return beside;
  } catch (error) {
    debugPrint('Transcript vtt: $error');
  }
  final dir = await appTranscriptDirectory(fallbackDirectory);
  final file = fallbackTranscriptFile(dir, episodeId);
  await file.writeAsBytes(bytes, flush: true);
  return file.path;
}

Future<String?> _writeBesideAudio(String stored, Uint8List bytes) async {
  if (stored.isEmpty) return null;
  if (isContentUri(stored)) {
    if (!Platform.isAndroid) return null;
    return _writeSafSibling(stored, bytes);
  }
  final audio = filesystemPlaybackPath(stored) ?? stored;
  final dest = File(p.join(p.dirname(audio), vttFileName(audio)));
  await dest.parent.create(recursive: true);
  await dest.writeAsBytes(bytes, flush: true);
  return dest.path;
}

Future<String?> _writeSafSibling(String audioUri, Uint8List bytes) async {
  final document = await SafUtil().documentFileFromUri(audioUri, false);
  final name = document?.name;
  final tree = safTreeUri(audioUri);
  if (name == null || name.isEmpty || tree == null) return null;
  final created = await SafStream().writeFileBytes(
    tree,
    vttFileName(name),
    'text/vtt',
    bytes,
    overwrite: true,
  );
  return created.uri.toString();
}

/// Efface le `.vtt` écrit près de l’audio et celui du dossier de repli.
Future<void> deleteEpisodeVtt({
  required int episodeId,
  String? downloadPath,
  Directory? fallbackDirectory,
}) async {
  final stored = downloadPath?.trim() ?? '';
  try {
    if (stored.isNotEmpty && isContentUri(stored) && Platform.isAndroid) {
      await _deleteSafSibling(stored);
    } else if (stored.isNotEmpty) {
      final audio = filesystemPlaybackPath(stored) ?? stored;
      final file = File(p.join(p.dirname(audio), vttFileName(audio)));
      if (await file.exists()) await file.delete();
    }
  } catch (error) {
    debugPrint('Transcript vtt delete: $error');
  }
  try {
    final dir = await appTranscriptDirectory(fallbackDirectory);
    final file = fallbackTranscriptFile(dir, episodeId);
    if (await file.exists()) await file.delete();
  } catch (error) {
    debugPrint('Transcript vtt delete: $error');
  }
}

Future<void> _deleteSafSibling(String audioUri) async {
  final document = await SafUtil().documentFileFromUri(audioUri, false);
  final tree = safTreeUri(audioUri);
  final name = document?.name;
  if (tree == null || name == null || name.isEmpty) return;
  final child = await SafUtil().child(tree, [vttFileName(name)]);
  if (child == null) return;
  await SafUtil().delete(child.uri, false);
}
