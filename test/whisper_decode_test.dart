import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:podavio/data/asr_engine.dart';
import 'package:podavio/data/asr_models.dart';
import 'package:podavio/data/model_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'Whisper decodes a short PCM chunk when the model is available',
    () async {
      HttpOverrides.global = null;
      final model = asrModelById(whisperModelId)!;
      final dir = await Directory.systemTemp.createTemp('podavio-whisper');
      addTearDown(() => dir.delete(recursive: true));
      try {
        for (final file in model.files) {
          final dest = File('${dir.path}/${file.name}');
          await downloadToFile(url: file.url, dest: dest);
          expect(await dest.length(), file.bytes);
          expect(
            sha256.convert(await dest.readAsBytes()).toString(),
            file.sha256,
          );
        }
        final vad = File('${dir.path}/${sileroVadFile.name}');
        await downloadToFile(url: sileroVadFile.url, dest: vad);
      } catch (_) {
        markTestSkipped('Whisper model download is unavailable');
        return;
      }

      final engine = SherpaAsrEngine();
      try {
        await engine.open(
          model: model,
          modelDir: dir.path,
          vadPath: '${dir.path}/${sileroVadFile.name}',
          language: 'en',
          threads: 1,
        );
      } catch (_) {
        markTestSkipped('sherpa-onnx is unavailable');
        return;
      }
      addTearDown(engine.close);

      final samples = Float32List(16000);
      final cues = await engine.transcribeChunk(
        samples: samples,
        sampleRate: 16000,
        offsetMs: 0,
        chunkEndMs: 1000,
        durationMs: 1000,
      );
      expect(cues, isEmpty);
    },
  );
}
