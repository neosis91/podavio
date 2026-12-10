import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:podavio/data/chromaprint.dart';
import 'package:podavio/data/log_mel.dart';

/// Écrit le PCM et les octets attendus du cœur natif.
///
/// Le signal est celui du test fpcalc, sur quatre secondes : assez long
/// pour une empreinte, assez court pour rester dans le dépôt.
void main() {
  final samples = _signal(chromaprintSampleRate * 4);
  final pcm = Uint8List(samples.length * 2);
  final view = ByteData.sublistView(pcm);
  for (var i = 0; i < samples.length; i++) {
    view.setInt16(i * 2, samples[i], Endian.little);
  }
  final dir = Directory('test/fixtures');
  dir.createSync(recursive: true);
  final file = File('test/fixtures/analysis.pcm');
  file.writeAsBytesSync(pcm);
  final analysis = analyzePcmFileSync(file.path);
  File('test/fixtures/analysis.fp')
      .writeAsBytesSync(_uint32(analysis.fingerprint));
  File('test/fixtures/analysis.mel')
      .writeAsBytesSync(analysis.logMel ?? Uint8List(0));
  stdout.writeln(
    '${analysis.fingerprint.length} valeurs, ${analysis.logMel?.length ?? 0} octets log-mel',
  );
}

Uint8List _uint32(List<int> values) {
  final bytes = Uint8List(values.length * 4);
  final view = ByteData.sublistView(bytes);
  for (var i = 0; i < values.length; i++) {
    view.setUint32(i * 4, values[i], Endian.little);
  }
  return bytes;
}

Int16List _signal(int count, {double base = 180}) {
  final out = Int16List(count);
  for (var i = 0; i < count; i++) {
    final t = i / chromaprintSampleRate;
    final sweep = base + 40 * math.sin(2 * math.pi * 0.7 * t);
    final sample =
        0.45 * math.sin(2 * math.pi * sweep * t) +
        0.2 * math.sin(2 * math.pi * (sweep * 1.5) * t) +
        0.1 * math.sin(2 * math.pi * 90 * t);
    out[i] = (sample * 32767).round().clamp(-32768, 32767);
  }
  return out;
}
