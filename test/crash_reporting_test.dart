import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:podavio/core/crash_reporting.dart';
import 'package:sentry_flutter/sentry_flutter.dart';

void main() {
  test('une interruption de chargement n’est pas envoyée', () {
    final interrupted = SentryEvent(
      throwable: PlayerInterruptedException('Loading interrupted'),
    );
    expect(ignoreInterruptedPlaybackCrash(interrupted), isTrue);

    final wrapped = SentryEvent(
      throwable: ThrowableMechanism(
        Mechanism(type: 'PlatformDispatcher.onError', handled: false),
        PlayerInterruptedException('Loading interrupted'),
      ),
    );
    expect(ignoreInterruptedPlaybackCrash(wrapped), isTrue);

    expect(
      ignoreInterruptedPlaybackCrash(SentryEvent(throwable: StateError('x'))),
      isFalse,
    );
    expect(ignoreInterruptedPlaybackCrash(SentryEvent()), isFalse);
  });
}
