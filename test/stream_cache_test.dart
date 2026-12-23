import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:podavio/player/stream_cache.dart';

void main() {
  test('reconnaît seulement la fermeture courte du proxy', () {
    final abort = HttpException(
      'Content size below specified contentLength.',
      uri: Uri.parse('/id/0e659abe-19aa-4fd7-a4cb-4c70525538bb'),
    );
    expect(isCacheProxyAbort(abort), isTrue);
    expect(
      isCacheProxyAbort(HttpException('coupé', uri: Uri.parse('/id/abc'))),
      isFalse,
    );
    expect(isCacheProxyAbort(const HttpException('autre')), isFalse);
    expect(
      isCacheProxyAbort(HttpException('x', uri: Uri.parse('/feed'))),
      isFalse,
    );
    expect(isCacheProxyAbort(StateError('x')), isFalse);
  });

  test('capte une coupure asynchrone du proxy', () async {
    final aborts = <HttpException>[];
    final zone = createCacheProxyZone(onAbort: (e, _) => aborts.add(e));
    zone.run(() {
      scheduleMicrotask(() {
        throw HttpException(
          'Content size below specified contentLength.',
          uri: Uri.parse('/id/abc'),
        );
      });
    });
    await Future<void>.delayed(Duration.zero);
    expect(aborts, hasLength(1));
    expect(aborts.single.uri?.path, '/id/abc');
  });

  test('transmet une autre erreur du proxy à la zone parente', () async {
    final forwarded = <Object>[];
    final aborts = <HttpException>[];
    await runZonedGuarded(() async {
      final zone = createCacheProxyZone(onAbort: (e, _) => aborts.add(e));
      zone.run(() {
        scheduleMicrotask(() {
          throw HttpException('coupé', uri: Uri.parse('/id/abc'));
        });
      });
      await Future<void>.delayed(Duration.zero);
    }, (error, _) => forwarded.add(error));
    await Future<void>.delayed(Duration.zero);
    expect(aborts, isEmpty);
    expect(forwarded.single, isA<HttpException>());
  });

  test('une interruption de chargement ne remonte pas', () async {
    expect(
      isPlaybackInterrupted(PlayerInterruptedException('Loading interrupted')),
      isTrue,
    );
    expect(isPlaybackInterrupted(StateError('x')), isFalse);
    final finished = await finishUnlessInterrupted(
      Future<void>.error(PlayerInterruptedException('Loading interrupted')),
    );
    expect(finished, isFalse);
    expect(
      finishUnlessInterrupted(Future<void>.error(StateError('x'))),
      throwsStateError,
    );
    expect(await finishUnlessInterrupted(Future<void>.value()), isTrue);
  });

  test('la zone du cache ignore une interruption de chargement', () async {
    final forwarded = <Object>[];
    await runZonedGuarded(() async {
      final zone = createCacheProxyZone(onAbort: (_, _) {});
      zone.run(() {
        scheduleMicrotask(
          () => throw PlayerInterruptedException('Loading interrupted'),
        );
      });
      await Future<void>.delayed(Duration.zero);
    }, (error, _) => forwarded.add(error));
    await Future<void>.delayed(Duration.zero);
    expect(forwarded, isEmpty);
  });

  test('un échec réseau du proxy ne remonte pas', () async {
    final failures = <Object>[];
    final forwarded = <Object>[];
    final cases = <Object>[
      const SocketException(
        'Connection failed',
        osError: OSError('Network is unreachable', 101),
      ),
      const HandshakeException('Connection terminated during handshake'),
      const OSError('No address associated with hostname', 7),
    ];
    for (final error in cases) {
      expect(isProxyFetchFailure(error), isTrue);
    }
    expect(isProxyFetchFailure(StateError('x')), isFalse);
    await runZonedGuarded(() async {
      final zone = createCacheProxyZone(
        onAbort: (_, _) {},
        onFetchFailure: (error, _) => failures.add(error),
      );
      for (final error in cases) {
        zone.run(() => scheduleMicrotask(() => throw error));
      }
      await Future<void>.delayed(Duration.zero);
    }, (error, _) => forwarded.add(error));
    await Future<void>.delayed(Duration.zero);
    expect(failures, cases);
    expect(forwarded, isEmpty);
  });

  test('transmet les autres erreurs à la zone parente', () async {
    final forwarded = <Object>[];
    final aborts = <HttpException>[];
    await runZonedGuarded(() async {
      final zone = createCacheProxyZone(onAbort: (e, _) => aborts.add(e));
      zone.run(() {
        scheduleMicrotask(() => throw StateError('inattendu'));
      });
      await Future<void>.delayed(Duration.zero);
    }, (error, _) => forwarded.add(error));
    await Future<void>.delayed(Duration.zero);
    expect(aborts, isEmpty);
    expect(forwarded.single, isA<StateError>());
  });
}
