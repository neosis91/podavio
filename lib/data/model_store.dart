import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'asr_models.dart';

/// Dossier des modèles téléchargés par l’utilisateur.
Future<Directory> asrModelsDirectory() async {
  final root = await getApplicationSupportDirectory();
  final dir = Directory(p.join(root.path, 'asr-models'));
  if (!await dir.exists()) await dir.create(recursive: true);
  return dir;
}

Future<Directory> asrModelDirectory(String modelId) async {
  final root = await asrModelsDirectory();
  return Directory(p.join(root.path, modelId));
}

Future<String> sileroVadPath() async {
  final root = await asrModelsDirectory();
  return p.join(root.path, sileroVadFile.name);
}

Future<bool> isAsrModelReady(AsrModelSpec model) async {
  final dir = await asrModelDirectory(model.id);
  for (final file in model.files) {
    if (!await File(p.join(dir.path, file.name)).exists()) return false;
  }
  return File(await sileroVadPath()).exists();
}

Future<List<String>> downloadedAsrModelIds() async {
  final ready = <String>[];
  for (final model in asrCatalog) {
    if (await isAsrModelReady(model)) ready.add(model.id);
  }
  return ready;
}

Future<void> deleteAsrModel(AsrModelSpec model) async {
  final dir = await asrModelDirectory(model.id);
  if (await dir.exists()) await dir.delete(recursive: true);
}

/// Télécharge un fichier vers [dest], avec progression 0–1.
Future<void> downloadToFile({
  required String url,
  required File dest,
  void Function(int received, int total)? onProgress,
}) async {
  final client = http.Client();
  try {
    final request = http.Request('GET', Uri.parse(url));
    request.headers['User-Agent'] = 'Podavio/0.1 (podcast player)';
    final response = await client.send(request);
    if (response.statusCode != 200) {
      throw Exception('HTTP ${response.statusCode}');
    }
    final total = response.contentLength ?? 0;
    await dest.parent.create(recursive: true);
    final tmp = File('${dest.path}.part');
    final sink = tmp.openWrite();
    var received = 0;
    try {
      await for (final chunk in response.stream) {
        sink.add(chunk);
        received += chunk.length;
        onProgress?.call(received, total);
      }
    } finally {
      await sink.close();
    }
    if (await dest.exists()) await dest.delete();
    await tmp.rename(dest.path);
  } finally {
    client.close();
  }
}

Future<void> downloadAsrModel(
  AsrModelSpec model, {
  void Function(int received, int total)? onProgress,
}) async {
  final dir = await asrModelDirectory(model.id);
  await dir.create(recursive: true);
  final vad = File(await sileroVadPath());
  final files = [...model.files, if (!await vad.exists()) sileroVadFile];
  final total = files.fold<int>(0, (sum, file) => sum + file.bytes);
  var done = 0;
  for (final file in files) {
    final dest = file.name == sileroVadFile.name
        ? vad
        : File(p.join(dir.path, file.name));
    if (await dest.exists() && await dest.length() > 0) {
      done += file.bytes;
      onProgress?.call(done, total);
      continue;
    }
    await downloadToFile(
      url: file.url,
      dest: dest,
      onProgress: (received, _) {
        onProgress?.call(done + received, total);
      },
    );
    final expected = file.sha256;
    if (expected != null) {
      final digest = sha256.convert(await dest.readAsBytes()).toString();
      if (digest != expected) {
        await dest.delete();
        throw StateError('Model checksum mismatch');
      }
    }
    done += file.bytes;
    onProgress?.call(done, total);
  }
}
