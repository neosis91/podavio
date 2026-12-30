import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'analysis_pace.dart';
import 'chromaprint.dart';

/// PCM mono 16 bits little-endian, écrit dans un fichier temporaire.
///
/// L’appelant efface [path] après l’empreinte. Le nom contient
/// `podavio-pcm-` pour ne jamais supprimer le téléchargement d’origine.
class DecodedPcm {
  const DecodedPcm({
    required this.path,
    required this.sampleRate,
    required this.samples,
    required this.durationMs,
    this.fingerprint,
    this.logMel,
    this.fingerprintMs = 0,
    this.logMelMs = 0,
  });

  final String path;
  final int sampleRate;
  final int samples;
  final int durationMs;

  /// uint32 little-endian. Présent quand le plugin a calculé l’empreinte,
  /// même si elle est vide. Absent : Dart la calcule encore.
  final Uint8List? fingerprint;

  /// Float32 little-endian. Absent si le passage est trop court.
  final Uint8List? logMel;
  final int fingerprintMs;
  final int logMelMs;
}

/// Décode un épisode téléchargé, y compris une URI `content:`.
abstract class PcmDecoder {
  const PcmDecoder();

  /// Abandonne le décodage en cours. Sans effet s’il n’y en a pas.
  Future<void> cancel() async {}

  Future<DecodedPcm?> decode(
    String path, {
    int sampleRate = chromaprintSampleRate,
    Duration? budget,
    void Function(int samples, int expected, int sampleRate)? onProgress,
    int? untilBytes,
    void Function()? onPostponed,
    void Function(String path)? onPcmPath,
  });
}

/// Dit au décodeur s’il doit laisser passer la lecture, un téléchargement,
/// ou reprendre les gros cœurs parce que l’écran d’analyse est ouvert.
void publishDecodeLoad({
  required bool playing,
  bool downloading = false,
  bool waiting = false,
}) {
  if (!Platform.isAndroid) return;
  unawaited(
    _channel
        .invokeMethod<void>('setDecodeLoad', {
          'playing': playing,
          'downloading': downloading,
          'waiting': waiting,
        })
        .then((_) {}, onError: (Object _) {}),
  );
}

/// Température actuelle. Hors Android, le téléphone n’est pas concerné.
Future<AnalysisHeat> readAnalysisHeat() async {
  if (!Platform.isAndroid) return AnalysisHeat.cool;
  try {
    final name = await _channel.invokeMethod<String>('thermalStatus');
    return analysisHeatFromName(name);
  } catch (_) {
    return AnalysisHeat.cool;
  }
}

const _channel = MethodChannel('org.podavio.app/audio_decode');
const _progressEvents = EventChannel('org.podavio.app/audio_decode/progress');

void Function(int samples, int expected, int sampleRate)? _decodeProgress;
void Function(String path)? _decodePcmPath;
StreamSubscription<dynamic>? _decodeProgressSub;

int? _asInt(Object? value) {
  if (value is int) return value;
  if (value is double) return value.round();
  return null;
}

void _listenDecodeProgress() {
  if (!Platform.isAndroid) return;
  _decodeProgressSub ??= _progressEvents.receiveBroadcastStream().listen((
    event,
  ) {
    if (event is! Map) return;
    final pcmPath = event['path'];
    if (pcmPath is String && pcmPath.isNotEmpty) {
      _decodePcmPath?.call(pcmPath);
    }
    final notify = _decodeProgress;
    if (notify == null) return;
    final samples = _asInt(event['samples']);
    final rate = _asInt(event['sampleRate']);
    if (samples == null || rate == null || samples <= 0 || rate <= 0) return;
    notify(samples, _asInt(event['expected']) ?? 0, rate);
  }, onError: (_) {});
}

/// Android (MediaCodec), iOS et macOS (AVFoundation). Ailleurs, ffmpeg
/// s’il est installé, sinon un refus journalisé.
class PlatformPcmDecoder extends PcmDecoder {
  const PlatformPcmDecoder();

  @override
  Future<void> cancel() async {
    try {
      await _channel.invokeMethod<void>('cancelDecode');
    } on MissingPluginException {
      debugPrint('Décodage audio: canal natif absent.');
    } on PlatformException catch (error) {
      debugPrint('Décodage audio: ${error.message}');
    }
  }

  @override
  Future<DecodedPcm?> decode(
    String path, {
    int sampleRate = chromaprintSampleRate,
    Duration? budget,
    void Function(int samples, int expected, int sampleRate)? onProgress,
    int? untilBytes,
    void Function()? onPostponed,
    void Function(String path)? onPcmPath,
  }) async {
    final stored = path.trim();
    if (stored.isEmpty) return null;
    if (stored.startsWith('content:') && !Platform.isAndroid) {
      debugPrint('Décodage audio: URI content non prise en charge ici.');
      return null;
    }
    final limit = budget ?? const Duration(minutes: 6);
    if (Platform.isAndroid || Platform.isIOS || Platform.isMacOS) {
      return _invoke(
        stored,
        sampleRate,
        limit,
        onProgress,
        untilBytes: untilBytes,
        onPostponed: onPostponed,
        onPcmPath: onPcmPath,
      );
    }
    if (Platform.isLinux || Platform.isWindows) {
      return _ffmpeg(stored, sampleRate, limit, onProgress);
    }
    debugPrint('Décodage audio non pris en charge sur cette plateforme.');
    return null;
  }

  Future<DecodedPcm?> _invoke(
    String path,
    int sampleRate,
    Duration budget,
    void Function(int samples, int expected, int sampleRate)? onProgress, {
    int? untilBytes,
    void Function()? onPostponed,
    void Function(String path)? onPcmPath,
  }) async {
    _listenDecodeProgress();
    _decodeProgress = onProgress;
    _decodePcmPath = onPcmPath;
    try {
      final arguments = <String, Object?>{
        'path': path,
        'sampleRate': sampleRate,
        'deadlineMs': budget.inMilliseconds,
      };
      if (untilBytes != null) arguments['untilBytes'] = untilBytes;
      final raw = await _channel
          .invokeMethod<Object?>('decodeToPcm', arguments)
          .timeout(budget + const Duration(seconds: 5));
      if (raw is Map && raw['postponed'] == true) {
        onPostponed?.call();
        return null;
      }
      return _fromMap(raw);
    } on MissingPluginException {
      debugPrint('Décodage audio: canal natif absent.');
    } on PlatformException catch (error) {
      debugPrint('Décodage audio: ${error.message}');
    } on TimeoutException {
      debugPrint('Décodage audio: délai dépassé.');
    } finally {
      if (_decodeProgress == onProgress) _decodeProgress = null;
      if (_decodePcmPath == onPcmPath) _decodePcmPath = null;
    }
    return null;
  }

  Future<DecodedPcm?> _ffmpeg(
    String path,
    int sampleRate,
    Duration budget,
    void Function(int samples, int expected, int sampleRate)? onProgress,
  ) async {
    if (path.startsWith('content:')) return null;
    final file = File(path);
    if (!await file.exists()) {
      debugPrint('Décodage audio: fichier introuvable.');
      return null;
    }
    final binary = await _executable(Platform.isWindows ? 'where' : 'which', [
      'ffmpeg',
    ]);
    if (binary == null) {
      debugPrint(
        'Décodage audio: ffmpeg est absent, empreinte ignorée sur cette plateforme.',
      );
      return null;
    }
    final out = File(
      '${Directory.systemTemp.path}${Platform.pathSeparator}podavio-pcm-${DateTime.now().microsecondsSinceEpoch}.pcm',
    );
    // Le PCM va dans le fichier. La progression passe par la sortie
    // standard (`-progress pipe:1`), l’en-tête (durée) par l’erreur
    // standard. Rien de tout ça ne passe dans le flux PCM.
    // Sur Linux, nice laisse le processeur au téléchargement. Sans ça,
    // ffmpeg prend tous les cœurs et l’épisode suivant avance au ralenti.
    final process = await _startFfmpeg(
      binary,
      ffmpegPcmDecodeArgs(
        inputPath: path,
        outputPath: out.path,
        sampleRate: sampleRate,
      ),
    );
    final reader = FfmpegProgressReader();
    final stderrText = StringBuffer();
    int? durationUs;
    var lastReport = DateTime.fromMillisecondsSinceEpoch(0);
    final malformed = const Utf8Decoder(allowMalformed: true);

    void report(int outTimeUs) {
      if (onProgress == null || outTimeUs <= 0) return;
      final samples = outTimeUs * sampleRate ~/ 1000000;
      if (samples <= 0) return;
      final now = DateTime.now();
      if (now.difference(lastReport) < ffmpegProgressGap) return;
      lastReport = now;
      final known = durationUs;
      final expected = known == null || known <= 0
          ? 0
          : known * sampleRate ~/ 1000000;
      try {
        onProgress(samples, expected, sampleRate);
      } catch (error, stack) {
        debugPrint('Décodage audio: $error\n$stack');
      }
    }

    final stdoutDone = Completer<void>();
    final stderrDone = Completer<void>();
    void finish(Completer<void> done) {
      if (!done.isCompleted) done.complete();
    }

    final stdoutRaw = process.stdout
        .transform(malformed)
        .listen(
          (chunk) {
            for (final us in reader.add(chunk)) {
              report(us);
            }
          },
          onError: (Object error) {
            debugPrint('Décodage audio: $error');
            finish(stdoutDone);
          },
          onDone: () {
            for (final us in reader.flush()) {
              report(us);
            }
            finish(stdoutDone);
          },
          cancelOnError: false,
        );
    final stderrRaw = process.stderr
        .transform(malformed)
        .listen(
          (chunk) {
            stderrText.write(chunk);
            durationUs ??= ffmpegHeaderDurationUs(stderrText.toString());
          },
          onError: (Object error) {
            debugPrint('Décodage audio: $error');
            finish(stderrDone);
          },
          onDone: () => finish(stderrDone),
          cancelOnError: false,
        );
    final timer = Timer(budget, () => process.kill(ProcessSignal.sigkill));
    late final int exitCode;
    try {
      exitCode = await process.exitCode;
      timer.cancel();
      await stdoutDone.future.timeout(
        const Duration(seconds: 2),
        onTimeout: () {},
      );
      await stderrDone.future.timeout(
        const Duration(seconds: 2),
        onTimeout: () {},
      );
    } finally {
      timer.cancel();
      await stdoutRaw.cancel();
      await stderrRaw.cancel();
    }
    for (final us in reader.flush()) {
      report(us);
    }
    final message = stderrText.toString().trim();
    if (exitCode != 0 || !await out.exists()) {
      if (await out.exists()) await out.delete();
      final shown = message.length > 500
          ? message.substring(message.length - 500)
          : message;
      debugPrint(
        'Décodage audio: ffmpeg a échoué${shown.isEmpty ? '' : ' ($shown)'}.',
      );
      return null;
    }
    final bytes = await out.length();
    final samples = bytes ~/ 2;
    if (samples <= 0) {
      await out.delete();
      return null;
    }
    return DecodedPcm(
      path: out.path,
      sampleRate: sampleRate,
      samples: samples,
      durationMs: samples * 1000 ~/ sampleRate,
    );
  }
}

/// Décode vers du PCM mono 16 bits little-endian, à [sampleRate].
List<String> ffmpegPcmDecodeArgs({
  required String inputPath,
  required String outputPath,
  required int sampleRate,
}) {
  return [
    '-y',
    '-nostdin',
    '-hide_banner',
    '-nostats',
    '-v',
    'info',
    '-progress',
    'pipe:1',
    '-i',
    inputPath,
    '-ac',
    '1',
    '-ar',
    '$sampleRate',
    '-f',
    's16le',
    '-acodec',
    'pcm_s16le',
    outputPath,
  ];
}

/// Démarre ffmpeg. Sur Linux il passe après le téléchargement si le
/// processeur est pris. Au repos, l’ordonnanceur le laisse quand même
/// aller à fond.
Future<Process> _startFfmpeg(String binary, List<String> args) async {
  if (Platform.isLinux) {
    try {
      return await Process.start('/usr/bin/nice', [
        '-n',
        '15',
        binary,
        ...args,
      ]);
    } catch (_) {}
  }
  return Process.start(binary, args);
}

DecodedPcm? _fromMap(Object? raw) {
  if (raw is! Map) return null;
  final path = raw['path'];
  final rate = raw['sampleRate'];
  final samples = raw['samples'];
  final duration = raw['durationMs'];
  if (path is! String || path.isEmpty) return null;
  if (rate is! num || samples is! num || duration is! num) return null;
  if (samples <= 0) return null;
  final fingerprint = raw['fingerprint'];
  final logMel = raw['logMel'];
  return DecodedPcm(
    path: path,
    sampleRate: rate.toInt(),
    samples: samples.toInt(),
    durationMs: duration.toInt(),
    fingerprint: fingerprint is Uint8List && fingerprint.lengthInBytes % 4 == 0
        ? fingerprint
        : null,
    logMel: logMel is Uint8List && logMel.isNotEmpty ? logMel : null,
    fingerprintMs: _asInt(raw['fingerprintMs']) ?? 0,
    logMelMs: _asInt(raw['logMelMs']) ?? 0,
  );
}

/// Même écart que le décodage Android, pour ne pas réveiller l’interface
/// à chaque ligne de ffmpeg.
const ffmpegProgressGap = Duration(milliseconds: 400);

/// Temps de sortie, en microsecondes, lu dans un bloc `-progress`.
///
/// `out_time_us` est en microsecondes. `out_time_ms` l’est aussi :
/// le nom est trompeur, y compris quand `out_time_us` est présent.
/// On préfère `out_time_us`, puis l’horloge `out_time`, puis `out_time_ms`.
class FfmpegProgressReader {
  String _rest = '';
  int? _us;
  int? _ms;
  int? _clock;

  /// Consomme [chunk], éventuellement coupé au milieu d’une ligne,
  /// avec des fins `\n` ou `\r\n`. Un temps par bloc `progress=`.
  List<int> add(String chunk) {
    if (chunk.isEmpty) return const [];
    final text = _rest + chunk;
    final lines = text.split('\n');
    _rest = lines.removeLast();
    return _times(lines);
  }

  /// Traite la dernière ligne si ffmpeg l’a écrite sans saut de ligne.
  List<int> flush() {
    if (_rest.isEmpty) return const [];
    final pending = _rest;
    _rest = '';
    return _times([pending]);
  }

  List<int> _times(List<String> lines) {
    final times = <int>[];
    for (final raw in lines) {
      final line = raw.endsWith('\r') ? raw.substring(0, raw.length - 1) : raw;
      final time = _take(line);
      if (time != null) times.add(time);
    }
    return times;
  }

  int? _take(String line) {
    if (line.isEmpty) return null;
    final split = line.indexOf('=');
    if (split <= 0) return null;
    final key = line.substring(0, split);
    final value = line.substring(split + 1).trim();
    switch (key) {
      case 'out_time_us':
        _us = int.tryParse(value);
      case 'out_time_ms':
        _ms = int.tryParse(value);
      case 'out_time':
        _clock = ffmpegClockUs(value);
      case 'progress':
        final time = _resolved();
        _us = null;
        _ms = null;
        _clock = null;
        return time;
    }
    return null;
  }

  int? _resolved() {
    final us = _us;
    if (us != null && us >= 0) return us;
    final clock = _clock;
    if (clock != null && clock >= 0) return clock;
    final ms = _ms;
    if (ms == null || ms < 0) return null;
    return ms;
  }
}

/// `HH:MM:SS` ou `HH:MM:SS.fraction`, en microsecondes. `N/A` donne null.
int? ffmpegClockUs(String value) {
  final match = RegExp(r'^(\d+):(\d+):(\d+)(?:\.(\d+))?$')
      .firstMatch(value.trim());
  if (match == null) return null;
  final hours = int.parse(match.group(1)!);
  final minutes = int.parse(match.group(2)!);
  final seconds = int.parse(match.group(3)!);
  var micros = ((hours * 60 + minutes) * 60 + seconds) * 1000000;
  final fraction = match.group(4);
  if (fraction != null && fraction.isNotEmpty) {
    final digits = fraction.length >= 6
        ? fraction.substring(0, 6)
        : fraction.padRight(6, '0');
    micros += int.parse(digits);
  }
  return micros;
}

final _headerDuration = RegExp(
  r'Duration:\s*(?:N/A|(\d+):(\d+):(\d+(?:\.\d+)?))',
);

/// Durée de l’en-tête ffmpeg, en microsecondes. `Duration: N/A` ou
/// un texte sans durée donne null.
int? ffmpegHeaderDurationUs(String text) {
  final match = _headerDuration.firstMatch(text);
  if (match == null || match.group(1) == null) return null;
  final hours = int.parse(match.group(1)!);
  final minutes = int.parse(match.group(2)!);
  final seconds = match.group(3)!;
  final dot = seconds.indexOf('.');
  final whole = int.parse(dot < 0 ? seconds : seconds.substring(0, dot));
  var micros = ((hours * 60 + minutes) * 60 + whole) * 1000000;
  if (dot >= 0) {
    final fraction = seconds.substring(dot + 1);
    if (fraction.isNotEmpty) {
      final digits = fraction.length >= 6
          ? fraction.substring(0, 6)
          : fraction.padRight(6, '0');
      micros += int.parse(digits);
    }
  }
  return micros;
}

Future<String?> _executable(String command, List<String> args) async {
  try {
    final result = await Process.run(command, args);
    if (result.exitCode != 0) return null;
    final path = '${result.stdout}'.trim().split(RegExp(r'\r?\n')).first.trim();
    if (path.isEmpty) return null;
    return path;
  } catch (error) {
    debugPrint('Décodage audio: $error');
    return null;
  }
}
