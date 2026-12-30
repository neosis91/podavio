import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:podavio/data/local_transcription.dart';
import 'package:podavio/data/pcm_decoder.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('decode of 44.1 kHz stereo writes 16 kHz mono s16le', () async {
    final dir = await Directory.systemTemp.createTemp('podavio-asr-pcm');
    addTearDown(() => dir.delete(recursive: true));
    final wav = '${dir.path}/tone.wav';
    final generated = await Process.run('ffmpeg', [
      '-y',
      '-f',
      'lavfi',
      '-i',
      'sine=frequency=440:sample_rate=44100:duration=1',
      '-ac',
      '2',
      wav,
    ]);
    expect(generated.exitCode, 0, reason: generated.stderr.toString());

    final decoded = await const PlatformPcmDecoder().decode(
      wav,
      sampleRate: asrSampleRate,
    );
    expect(decoded, isNotNull);
    expect(decoded!.sampleRate, asrSampleRate);
    final bytes = await File(decoded.path).length();
    // 1 s à 16 kHz, mono, 2 octets par échantillon.
    expect(bytes, closeTo(asrSampleRate * 2, asrSampleRate));
    expect(bytes.isEven, isTrue);
    addTearDown(() async {
      final file = File(decoded.path);
      if (await file.exists()) await file.delete();
    });
  });
}
