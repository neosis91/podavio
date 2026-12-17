import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'download_follow.dart';
import 'download_resume.dart';
import 'http_auth.dart';

/// Le transfert a été arrêté depuis l’interface.
class DownloadTransferCancelled implements Exception {
  const DownloadTransferCancelled();
}

/// Téléchargement en cours dans son propre isolate.
class RunningDownload {
  RunningDownload._({
    required this._port,
    required this._isolate,
    required this._events,
    required this._errors,
    required this.finished,
  });

  final SendPort _port;
  final Isolate _isolate;
  final ReceivePort _events;
  final ReceivePort _errors;

  /// Se termine quand le fichier partiel est dans son état final.
  final Future<void> finished;

  void cancel() {
    try {
      _port.send('cancel');
    } catch (_) {}
  }

  /// Ferme les ports. Le fichier est déjà écrit : l’isolate peut s’arrêter.
  void close() {
    _errors.close();
    _events.close();
    // beforeNextEvent laisse le finally de l’isolate fermer le fichier
    // avant l’arrêt. immediate couperait cette écriture.
    _isolate.kill();
  }
}

/// Reçoit l’épisode hors du fil de l’interface.
///
/// Sur Linux la fenêtre reste animée. Le client HTTP partageait ce fil :
/// chaque image laissait peu de temps aux paquets, et le fichier avançait
/// au ralenti. L’isolate a son propre fil, donc l’animation ne coupe plus
/// le débit.
Future<RunningDownload> startDownloadTransfer({
  required int episodeId,
  required String audioUrl,
  required Map<String, String> headers,
  required String partialPath,
  void Function(double progress)? onProgress,
  void Function(String path, int totalBytes)? onGrowing,
}) async {
  final events = ReceivePort();
  final errors = ReceivePort();
  final isolate = await Isolate.spawn(
    _downloadTransferMain,
    _TransferCommand(
      events: events.sendPort,
      episodeId: episodeId,
      audioUrl: audioUrl,
      headers: Map<String, String>.from(headers),
      partialPath: partialPath,
      follow: onGrowing != null,
    ),
    onError: errors.sendPort,
    debugName: 'episode-download',
  );
  final incoming = StreamIterator(events);
  final done = Completer<void>();

  void fail(Object error, [StackTrace? stack]) {
    if (done.isCompleted) return;
    if (stack == null) {
      done.completeError(error);
    } else {
      done.completeError(error, stack);
    }
  }

  errors.listen((error) {
    final text = error is List && error.isNotEmpty
        ? '${error.first}'
        : '$error';
    fail(Exception(text));
  });
  if (!await incoming.moveNext()) {
    isolate.kill(priority: Isolate.immediate);
    events.close();
    errors.close();
    throw Exception('Téléchargement impossible.');
  }
  final port = incoming.current;
  if (port is! SendPort) {
    isolate.kill(priority: Isolate.immediate);
    events.close();
    errors.close();
    throw Exception('Téléchargement impossible.');
  }
  unawaited(() async {
    try {
      while (await incoming.moveNext()) {
        final message = incoming.current;
        if (message is! List || message.isEmpty) continue;
        switch (message.first) {
          case 'p':
            final value = message[1];
            if (value is num) onProgress?.call(value.toDouble());
          case 'g':
            final path = message[1];
            final total = message[2];
            if (path is String && total is int) onGrowing?.call(path, total);
          case 'ok':
            if (!done.isCompleted) done.complete();
            return;
          case 'cancel':
            fail(const DownloadTransferCancelled());
            return;
          case 'err':
            final text = message.length > 1 && message[1] is String
                ? message[1] as String
                : 'Téléchargement impossible.';
            fail(Exception(text));
            return;
        }
      }
      fail(Exception('Téléchargement interrompu.'));
    } catch (error, stack) {
      fail(error, stack);
    }
  }());
  return RunningDownload._(
    port: port,
    isolate: isolate,
    events: events,
    errors: errors,
    finished: done.future,
  );
}

class _TransferCommand {
  const _TransferCommand({
    required this.events,
    required this.episodeId,
    required this.audioUrl,
    required this.headers,
    required this.partialPath,
    required this.follow,
  });

  final SendPort events;
  final int episodeId;
  final String audioUrl;
  final Map<String, String> headers;
  final String partialPath;
  final bool follow;
}

void _downloadTransferMain(_TransferCommand command) {
  final commands = ReceivePort();
  final client = http.Client();
  var cancelled = false;
  commands.listen((message) {
    if (message == 'cancel') {
      cancelled = true;
      client.close();
    }
  });
  command.events.send(commands.sendPort);
  unawaited(() async {
    try {
      await _downloadToPartial(
        client: client,
        episodeId: command.episodeId,
        audioUrl: command.audioUrl,
        headers: command.headers,
        partial: File(command.partialPath),
        isCancelled: () => cancelled,
        onProgress: (value) => command.events.send(['p', value]),
        onGrowing: command.follow
            ? (path, total) => command.events.send(['g', path, total])
            : null,
      );
      command.events.send(const ['ok']);
    } on DownloadTransferCancelled {
      command.events.send(const ['cancel']);
    } catch (error) {
      if (cancelled) {
        command.events.send(const ['cancel']);
      } else {
        command.events.send(['err', _transferErrorText(error)]);
      }
    } finally {
      client.close();
      commands.close();
    }
  }());
}

String _transferErrorText(Object error) {
  final text = error.toString();
  if (text.startsWith('Exception: ')) return text.substring(11);
  if (text.startsWith('FormatException: ')) return text.substring(17);
  return text;
}

Future<http.StreamedResponse> _sendAudio(
  http.Client client,
  String audioUrl,
  Map<String, String> headers,
  int offset,
  String? validator,
) {
  final request = http.Request('GET', Uri.parse(audioUrl));
  request.headers.addAll(headers);
  if (offset > 0) {
    request.headers['Range'] = 'bytes=$offset-';
    if (validator != null && validator.isNotEmpty) {
      request.headers['If-Range'] = validator;
    }
  }
  if (headers.containsKey('Authorization')) {
    request.followRedirects = false;
    return sendKeepingAuthorization(client, request);
  }
  return client.send(request);
}

Future<void> _downloadToPartial({
  required http.Client client,
  required int episodeId,
  required String audioUrl,
  required Map<String, String> headers,
  required File partial,
  required bool Function() isCancelled,
  required void Function(double progress)? onProgress,
  void Function(String path, int totalBytes)? onGrowing,
}) async {
  final opened = await _openPartial(partial, audioUrl);
  var offset = opened.length;
  var validator = opened.validator;
  final resumedFrom = offset;
  var response = await _sendAudio(client, audioUrl, headers, offset, validator);
  var plan = planDownloadBody(
    statusCode: response.statusCode,
    partialBytes: offset,
    contentLength: response.contentLength,
    contentRange: response.headers['content-range'],
  );
  if (plan.mode == DownloadBodyMode.restart) {
    await response.stream.drain<void>();
    response = await _sendAudio(client, audioUrl, headers, 0, null);
    plan = planDownloadBody(
      statusCode: response.statusCode,
      partialBytes: 0,
      contentLength: response.contentLength,
      contentRange: response.headers['content-range'],
    );
    offset = 0;
    validator = null;
  }
  if (plan.mode == DownloadBodyMode.complete) {
    await response.stream.drain<void>();
    if (plan.total > 0) onProgress?.call(1);
    return;
  }
  if (plan.mode == DownloadBodyMode.restart) {
    await response.stream.drain<void>();
    throw Exception('Téléchargement impossible (${response.statusCode}).');
  }
  final nextValidator = downloadValidator(response.headers);
  final changed =
      resumedFrom > 0 &&
      validator != null &&
      nextValidator != null &&
      validator != nextValidator;
  if (changed && plan.mode == DownloadBodyMode.append) {
    await response.stream.drain<void>();
    response = await _sendAudio(client, audioUrl, headers, 0, null);
    plan = planDownloadBody(
      statusCode: response.statusCode,
      partialBytes: 0,
      contentLength: response.contentLength,
      contentRange: response.headers['content-range'],
    );
    offset = 0;
  }
  await _rejectFailed(response);
  await _writePartial(
    episodeId: episodeId,
    partial: partial,
    audioUrl: audioUrl,
    validator: downloadValidator(response.headers) ?? validator,
    preferIncoming: changed,
    response: response,
    plan: plan,
    isCancelled: isCancelled,
    onProgress: onProgress,
    onGrowing: onGrowing,
  );
}

Future<void> _rejectFailed(http.StreamedResponse response) async {
  final status = response.statusCode;
  if (status == 401) {
    await response.stream.drain<void>();
    throw Exception(
      'Téléchargement refusé. Vérifiez l’identifiant dans les paramètres du podcast.',
    );
  }
  if (status >= 200 && status < 300) return;
  await response.stream.drain<void>();
  throw Exception('Téléchargement impossible ($status).');
}

Future<void> _writePartial({
  required int episodeId,
  required File partial,
  required String audioUrl,
  required String? validator,
  required bool preferIncoming,
  required http.StreamedResponse response,
  required DownloadBodyPlan plan,
  required bool Function() isCancelled,
  required void Function(double progress)? onProgress,
  void Function(String path, int totalBytes)? onGrowing,
}) async {
  final replacing = plan.mode == DownloadBodyMode.replace;
  final target = replacing ? File('${partial.path}.incoming') : partial;
  if (replacing && await target.exists()) await target.delete();
  final file = await target.open(
    mode: replacing ? FileMode.write : FileMode.append,
  );
  final pending = BytesBuilder(copy: false);
  var received = plan.already;
  var sinceWrite = 0;
  var closed = false;
  var toldGrowing = false;
  var reportedAt = DateTime.fromMillisecondsSinceEpoch(0);

  void report(int bytes, {bool force = false}) {
    if (onProgress == null || plan.total <= 0) return;
    final now = DateTime.now();
    // Une fois par seconde suffit pour l’anneau. Chaque paquet
    // reconstruirait l’interface et ralentirait le téléchargement.
    if (!force &&
        bytes < plan.total &&
        now.difference(reportedAt) < const Duration(seconds: 1)) {
      return;
    }
    reportedAt = now;
    final fraction = bytes / plan.total;
    onProgress(fraction > 1 ? 1 : fraction);
  }

  Future<void> writePending({required bool syncDisk}) async {
    if (pending.isNotEmpty) {
      await file.writeFrom(pending.takeBytes());
    }
    if (syncDisk) await file.flush();
  }

  try {
    if (received > 0) report(received, force: true);
    await for (final chunk in response.stream) {
      if (isCancelled()) throw const DownloadTransferCancelled();
      pending.add(chunk);
      received += chunk.length;
      sinceWrite += chunk.length;
      report(received);
      if (sinceWrite < 1024 * 1024) continue;
      sinceWrite = 0;
      // Sans lecteur du fichier en cours, on n’attend pas le disque :
      // flush() force une synchro et coupe le débit.
      await writePending(syncDisk: onGrowing != null);
      if (!toldGrowing &&
          onGrowing != null &&
          plan.total > received &&
          received >= followDownloadMinBytes) {
        toldGrowing = true;
        onGrowing(target.path, plan.total);
      }
    }
    await writePending(syncDisk: true);
    await file.close();
    closed = true;
    report(received, force: true);
    final length = await _partialLength(target);
    if (plan.total > 0 && length != plan.total) {
      throw Exception('Téléchargement interrompu.');
    }
    if (replacing) {
      await _moveLocalFile(target, partial);
      // Le décodeur suit le chemin `.incoming` avec File.length().
      // Un renommage le ferait voir un fichier disparu ; on laisse
      // donc ce nom en place jusqu’au nettoyage du partiel.
      if (toldGrowing) await _keepGrowingName(target, partial);
    }
    await _writePartialMark(partial, audioUrl, validator);
  } catch (_) {
    if (!closed) {
      try {
        await writePending(syncDisk: false);
      } catch (_) {}
      try {
        await file.close();
      } catch (_) {}
      closed = true;
    }
    if (replacing) {
      final length = await _partialLength(target);
      if (plan.total > 0 && length > plan.total) {
        if (await target.exists()) await target.delete();
      } else if (preferIncoming) {
        await _preferIncoming(target, partial);
        if (await partial.exists()) {
          await _writePartialMark(partial, audioUrl, validator);
        }
      } else {
        await _keepLongerPartial(target, partial);
      }
    } else if (plan.total > 0 && await _partialLength(partial) > plan.total) {
      await _forgetPartial(partial);
    }
    rethrow;
  } finally {
    if (!closed) {
      try {
        await file.close();
      } catch (_) {}
    }
  }
}

Future<void> _preferIncoming(File incoming, File partial) async {
  final incomingLength = await _partialLength(incoming);
  try {
    if (incomingLength > 0) {
      await _moveLocalFile(incoming, partial);
    } else {
      if (await incoming.exists()) await incoming.delete();
      await _forgetPartial(partial);
    }
  } catch (_) {}
}

Future<void> _keepLongerPartial(File incoming, File partial) async {
  final incomingLength = await _partialLength(incoming);
  final kept = await _partialLength(partial);
  try {
    if (incomingLength > kept) {
      await _moveLocalFile(incoming, partial);
    } else if (await incoming.exists()) {
      await incoming.delete();
    }
  } catch (_) {}
}

Future<void> _moveLocalFile(File source, File dest) async {
  if (await dest.exists()) await dest.delete();
  try {
    await source.rename(dest.path);
  } on FileSystemException {
    await source.copy(dest.path);
    await source.delete();
  }
}

Future<void> _keepGrowingName(File name, File current) async {
  try {
    await Link(name.path).create(current.path);
    return;
  } catch (_) {}
  try {
    await current.copy(name.path);
  } catch (_) {}
}

Future<int> _partialLength(File partial) async {
  if (!await partial.exists()) return 0;
  return partial.length();
}

Future<({int length, String? validator})> _openPartial(
  File partial,
  String audioUrl,
) async {
  final marker = File('${partial.path}.url');
  final previous = await _readPartialMark(marker);
  if (previous.url.isNotEmpty &&
      previous.url != audioUrl &&
      await partial.exists()) {
    await partial.delete();
    if (await marker.exists()) await marker.delete();
  }
  if (previous.url != audioUrl) {
    await _writePartialMark(partial, audioUrl, null);
    return (length: await _partialLength(partial), validator: null);
  }
  return (length: await _partialLength(partial), validator: previous.validator);
}

Future<({String url, String? validator})> _readPartialMark(File marker) async {
  if (!await marker.exists()) return (url: '', validator: null);
  final lines = (await marker.readAsString()).split('\n');
  final url = lines.isEmpty ? '' : lines.first;
  final validator = lines.length > 1 && lines[1].isNotEmpty ? lines[1] : null;
  return (url: url, validator: validator);
}

Future<void> _writePartialMark(
  File partial,
  String audioUrl,
  String? validator,
) async {
  final marker = File('${partial.path}.url');
  await marker.parent.create(recursive: true);
  await marker.writeAsString('$audioUrl\n${validator ?? ''}\n');
}

Future<void> _forgetPartial(File partial) async {
  if (await partial.exists()) {
    try {
      await partial.delete();
    } catch (_) {}
  }
  final incoming = File('${partial.path}.incoming');
  final kind = await FileSystemEntity.type(incoming.path, followLinks: false);
  if (kind != FileSystemEntityType.notFound) {
    try {
      await incoming.delete();
    } catch (_) {}
  }
  final marker = File('${partial.path}.url');
  if (await marker.exists()) {
    try {
      await marker.delete();
    } catch (_) {}
  }
}
