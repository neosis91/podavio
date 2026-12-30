import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:podavio/data/local_transcription.dart';
import 'package:podavio/data/pcm_decoder.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('desktop decode asks for 16 kHz mono s16le', () {
    final args = ffmpegPcmDecodeArgs(
      inputPath: 'episode.mp3',
      outputPath: 'episode.pcm',
      sampleRate: asrSampleRate,
    );
    expect(
      args,
      containsAllInOrder(['-ac', '1', '-ar', '$asrSampleRate', '-f', 's16le']),
    );
    expect(args, contains('pcm_s16le'));
  });

  test('decode of 44.1 kHz stereo writes 16 kHz mono s16le', () async {
    final ffmpeg = await Process.run('which', ['ffmpeg']);
    if (ffmpeg.exitCode != 0) {
      markTestSkipped('ffmpeg is not installed');
      return;
    }
    final dir = await Directory.systemTemp.createTemp('podavio-asr-pcm');
    addTearDown(() => dir.delete(recursive: true));
    final wav = File('${dir.path}/tone.wav');
    await wav.writeAsBytes(_stereoWav(sampleRate: 44100, frames: 44100));

    final decoded = await const PlatformPcmDecoder().decode(
      wav.path,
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

/// WAV PCM 16 bits, deux canaux, une seconde de silence utile au décodeur.
Uint8List _stereoWav({required int sampleRate, required int frames}) {
  const channels = 2;
  const bits = 16;
  final dataBytes = frames * channels * (bits ~/ 8);
  final bytes = ByteData(44 + dataBytes);
  void ascii(int offset, String text) {
    for (var i = 0; i < text.length; i++) {
      bytes.setUint8(offset + i, text.codeUnitAt(i));
    }
  }

  ascii(0, 'RIFF');
  bytes.setUint32(4, 36 + dataBytes, Endian.little);
  ascii(8, 'WAVE');
  ascii(12, 'fmt ');
  bytes.setUint32(16, 16, Endian.little);
  bytes.setUint16(20, 1, Endian.little);
  bytes.setUint16(22, channels, Endian.little);
  bytes.setUint32(24, sampleRate, Endian.little);
  bytes.setUint32(28, sampleRate * channels * (bits ~/ 8), Endian.little);
  bytes.setUint16(32, channels * (bits ~/ 8), Endian.little);
  bytes.setUint16(34, bits, Endian.little);
  ascii(36, 'data');
  bytes.setUint32(40, dataBytes, Endian.little);
  for (var i = 0; i < frames; i++) {
    final sample = ((i % 64) - 32) * 400;
    bytes.setInt16(44 + i * 4, sample, Endian.little);
    bytes.setInt16(46 + i * 4, sample, Endian.little);
  }
  return bytes.buffer.asUint8List();
}
