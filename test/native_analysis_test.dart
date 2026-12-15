import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:podavio/data/chromaprint.dart';
import 'package:podavio/data/log_mel.dart';

void main() {
  // Gabarit régénéré par tool/write_analysis_fixture.dart.
  test('the native fixture matches the Dart fingerprint and log-mel', () {
    final pcm = File('test/fixtures/analysis.pcm');
    final analysis = analyzePcmFileSync(pcm.path);
    final fingerprint = File('test/fixtures/analysis.fp').readAsBytesSync();
    final logMel = File('test/fixtures/analysis.mel').readAsBytesSync();
    expect(fingerprintBytes(analysis.fingerprint), fingerprint);
    expect(analysis.logMel ?? Uint8List(0), logMel);
    expect(fingerprintFromBytes(fingerprint), analysis.fingerprint);
    final rest = analyzePcmRemainderSync(pcm.path);
    expect(rest.envelope, analysis.envelope);
    expect(rest.speech, analysis.speech);
  });
}
