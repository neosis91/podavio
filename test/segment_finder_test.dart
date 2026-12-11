import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:podavio/data/chromaprint.dart';
import 'package:podavio/data/envelope.dart';
import 'package:podavio/data/segment_finder.dart';
import 'package:podavio/data/segment_match.dart';
import 'package:podavio/data/skip_segments.dart';

void main() {
  const hop = chromaprintStoredHopMicros;

  test('repeated segment at different offsets is an ad', () {
    final motif = _motif(100, 1);
    final episodes = [
      _episode(id: 1, length: 2000, seed: 11, at: 80, motif: motif),
      _episode(id: 2, length: 2000, seed: 22, at: 600, motif: motif),
      _episode(id: 3, length: 2000, seed: 33, at: 1200, motif: motif),
    ];
    final found = discoverPatterns(episodes);
    expect(found, hasLength(1));
    expect(found.single.classification.kind, SkipSegmentKind.ad);
    expect(found.single.classification.autoSkip, isTrue);
    expect(found.single.classification.confidence, crossEpisodeConfidence);
    expect(found.single.occurrences, hasLength(3));
    expect(found.single.durationMs, greaterThanOrEqualTo(10000));
    final starts = found.single.occurrences.map((hit) => hit.startMs).toList()
      ..sort();
    expect(starts[0], closeTo(_ms(80), 1500));
    expect(starts[1], closeTo(_ms(600), 1500));
    expect(starts[2], closeTo(_ms(1200), 1500));
  });

  test('a stable opening is an intro and a stable ending is an outro', () {
    final intro = _motif(100, 2);
    final opening = discoverPatterns([
      _episode(
        id: 1,
        length: 2000,
        seed: 1,
        at: 8,
        motif: intro,
        durationMs: 400000,
      ),
      _episode(
        id: 2,
        length: 2000,
        seed: 2,
        at: 8,
        motif: intro,
        durationMs: 400000,
      ),
    ]);
    expect(opening.single.classification.kind, SkipSegmentKind.intro);

    final outro = _motif(100, 3);
    final ending = discoverPatterns([
      _episode(
        id: 1,
        length: 800,
        seed: 4,
        at: 566,
        motif: outro,
        durationMs: 120000,
      ),
      _episode(
        id: 2,
        length: 800,
        seed: 5,
        at: 566,
        motif: outro,
        durationMs: 120000,
      ),
    ]);
    expect(ending.single.classification.kind, SkipSegmentKind.outro);

    final sponsor = _motif(100, 4);
    final middle = discoverPatterns([
      _episode(
        id: 1,
        length: 1900,
        seed: 6,
        at: 1616,
        motif: sponsor,
        durationMs: 400000,
      ),
      _episode(
        id: 2,
        length: 1900,
        seed: 7,
        at: 1616,
        motif: sponsor,
        durationMs: 400000,
      ),
    ]);
    expect(middle.single.classification.kind, SkipSegmentKind.sponsor);
  });

  test(
    'a short jingle is kept only when three episodes share its position',
    () {
      final jingle = _motif(30, 8);
      final kept = discoverPatterns([
        for (var id = 1; id <= 3; id++)
          _episode(id: id, length: 800, seed: id * 9, at: 220, motif: jingle),
      ]);
      expect(kept, hasLength(1));
      expect(kept.single.classification.kind, SkipSegmentKind.intro);
      expect(kept.single.durationMs, inInclusiveRange(3000, 9999));

      final shifted = discoverPatterns([
        _episode(id: 1, length: 1200, seed: 1, at: 20, motif: jingle),
        _episode(id: 2, length: 1200, seed: 2, at: 400, motif: jingle),
        _episode(id: 3, length: 1200, seed: 3, at: 900, motif: jingle),
      ]);
      expect(shifted, isEmpty);

      final pair = discoverPatterns([
        _episode(id: 1, length: 800, seed: 1, at: 220, motif: jingle),
        _episode(id: 2, length: 800, seed: 2, at: 220, motif: jingle),
      ]);
      expect(pair, isEmpty);
    },
  );

  test(
    'two missing points stay one range, three split it below 10 seconds',
    () {
      final motif = _motif(100, 9);
      final broken = List<int>.from(motif)
        ..[40] = 1
        ..[41] = 2;
      final joined = discoverPatterns([
        _episode(id: 1, length: 1500, seed: 1, at: 300, motif: motif),
        _episode(id: 2, length: 1500, seed: 2, at: 700, motif: broken),
      ]);
      expect(joined, hasLength(1));
      expect(joined.single.durationMs, greaterThanOrEqualTo(10000));

      final split = List<int>.from(motif)
        ..[40] = 1
        ..[41] = 2
        ..[42] = 3;
      final pieces = discoverPatterns([
        _episode(id: 1, length: 1500, seed: 3, at: 300, motif: motif),
        _episode(id: 2, length: 1500, seed: 4, at: 700, motif: split),
      ]);
      expect(pieces.where((pattern) => pattern.durationMs >= 10000), isEmpty);
    },
  );

  test('a repeat inside one episode is only a candidate past 20 seconds', () {
    final motif = _motif(100, 12);
    final values = _noise(1200, 3);
    _write(values, 30, motif);
    _write(values, 230, motif);
    final found = discoverPatterns([
      FingerprintEpisode(
        episodeId: 1,
        values: values,
        hopMicros: hop,
        durationMs: 400000,
      ),
    ]);
    expect(found, hasLength(1));
    expect(found.single.classification.autoSkip, isFalse);
    expect(found.single.classification.kind, isNull);
    expect(
      found.single.classification.confidence,
      lessThan(lowConfidenceCutoff),
    );
    expect(found.single.occurrences, hasLength(2));

    final close = _noise(800, 4);
    _write(close, 10, motif);
    _write(close, 50, motif);
    expect(
      discoverPatterns([
        FingerprintEpisode(
          episodeId: 1,
          values: close,
          hopMicros: hop,
          durationMs: 400000,
        ),
      ]),
      isEmpty,
    );
  });

  test('a sting is found at every non-overlapping place, even close', () {
    final motif = _motif(24, 9);
    final values = _noise(800, 3);
    _write(values, 40, motif);
    _write(values, 80, motif);
    _write(values, 400, motif);
    final elsewhere = _noise(800, 8);
    _write(elsewhere, 220, motif);
    final plan = buildAnalysisPlan(
      episodes: [
        FingerprintEpisode(
          episodeId: 1,
          values: values,
          hopMicros: hop,
          durationMs: 400000,
        ),
        FingerprintEpisode(
          episodeId: 2,
          values: elsewhere,
          hopMicros: hop,
          durationMs: 400000,
        ),
      ],
      templates: [
        KnownTemplate(
          id: 4,
          kind: SkipSegmentKind.sting,
          fingerprint: motif,
          durationMs: _ms(24),
        ),
      ],
      discover: false,
    );
    final own =
        plan.patterns.single.segments
            .where((hit) => hit.episodeId == 1)
            .map((hit) => hit.startMs)
            .toList()
          ..sort();
    expect(own, hasLength(3));
    expect(own[0], closeTo(_ms(40), 800));
    expect(own[1], closeTo(_ms(80), 800));
    expect(own[2], closeTo(_ms(400), 800));
    expect(own[1] - own[0], greaterThan(_ms(24) ~/ 2));
    final other = plan.patterns.single.segments
        .where((hit) => hit.episodeId == 2)
        .toList();
    expect(other, hasLength(1));
    expect(other.single.startMs, closeTo(_ms(220), 800));
  });

  test('a nearby second hit of the same template is not a dismissal', () {
    const dismissed = [
      DismissedSpan(episodeId: 1, startMs: 0, endMs: 2000, templateId: 4),
    ];
    expect(
      spanWasDismissed(dismissed, episodeId: 1, startMs: 1500, endMs: 4000),
      isFalse,
    );
  });

  test('a short dismissal does not block a longer different passage', () {
    const dismissed = [
      DismissedSpan(episodeId: 1, startMs: 0, endMs: 2000, templateId: 4),
    ];
    expect(
      spanWasDismissed(dismissed, episodeId: 1, startMs: 0, endMs: 30000),
      isFalse,
    );
    expect(
      spanWasDismissed(
        dismissed,
        episodeId: 1,
        startMs: 200,
        endMs: 1800,
        templateId: 4,
      ),
      isTrue,
    );
  });

  test('a short new passage inside a long dismissal is not blocked', () {
    const dismissed = [
      DismissedSpan(episodeId: 1, startMs: 0, endMs: 30000, templateId: 4),
    ];
    expect(
      spanWasDismissed(
        dismissed,
        episodeId: 1,
        startMs: 1000,
        endMs: 3000,
        templateId: 4,
      ),
      isFalse,
    );
    expect(
      spanWasDismissed(
        dismissed,
        episodeId: 1,
        startMs: 500,
        endMs: 10500,
        templateId: 9,
      ),
      isFalse,
    );
    expect(
      spanWasDismissed(
        dismissed,
        episodeId: 1,
        startMs: 500,
        endMs: 29500,
        templateId: 4,
      ),
      isTrue,
    );
  });

  test('the same content at the same place stays dismissed', () {
    const dismissed = [
      DismissedSpan(
        episodeId: 1,
        startMs: 0,
        endMs: 10000,
        templateId: 4,
        kind: SkipSegmentKind.ad,
      ),
    ];
    expect(
      spanWasDismissed(
        dismissed,
        episodeId: 1,
        startMs: 0,
        endMs: 10000,
        templateId: 9,
        kind: SkipSegmentKind.ad,
      ),
      isTrue,
    );
    expect(
      spanWasDismissed(
        dismissed,
        episodeId: 1,
        startMs: 0,
        endMs: 28000,
        templateId: 9,
        kind: SkipSegmentKind.ad,
      ),
      isTrue,
    );
    expect(
      spanWasDismissed(
        dismissed,
        episodeId: 1,
        startMs: 1000,
        endMs: 3000,
        templateId: 4,
        kind: SkipSegmentKind.ad,
      ),
      isFalse,
    );
    expect(
      spanWasDismissed(
        dismissed,
        episodeId: 1,
        startMs: 0,
        endMs: 30000,
        templateId: 4,
        kind: SkipSegmentKind.sting,
      ),
      isFalse,
    );
  });

  test('a dismissed span is left out, the other hits stay', () {
    final motif = _motif(24, 9);
    final values = _noise(800, 3);
    _write(values, 40, motif);
    _write(values, 400, motif);
    final elsewhere = _noise(800, 8);
    _write(elsewhere, 220, motif);
    final plan = buildAnalysisPlan(
      episodes: [
        FingerprintEpisode(
          episodeId: 1,
          values: values,
          hopMicros: hop,
          durationMs: 400000,
        ),
        FingerprintEpisode(
          episodeId: 2,
          values: elsewhere,
          hopMicros: hop,
          durationMs: 400000,
        ),
      ],
      templates: [
        KnownTemplate(
          id: 4,
          kind: SkipSegmentKind.sting,
          fingerprint: motif,
          durationMs: _ms(24),
        ),
      ],
      discover: false,
      dismissed: [
        DismissedSpan(
          episodeId: 1,
          templateId: 4,
          startMs: _ms(40),
          endMs: _ms(64),
        ),
      ],
    );
    final own =
        plan.patterns.single.segments
            .where((hit) => hit.episodeId == 1)
            .map((hit) => hit.startMs)
            .toList()
          ..sort();
    expect(own, hasLength(1));
    expect(own.single, closeTo(_ms(400), 800));
    expect(
      plan.patterns.single.segments.where((hit) => hit.episodeId == 2),
      hasLength(1),
    );
  });

  test('a later sting is found when it is not an exact copy', () {
    final motif = _motif(16, 11);
    final values = _noise(2000, 3);
    _write(values, 40, motif);
    final close = [
      for (var i = 0; i < motif.length; i++) motif[i] ^ (i < 9 ? 1 : 0x00FF00),
    ];
    _write(values, 800, close);
    _write(values, 1400, [for (final value in motif) value ^ 0x0FFFFFFF]);
    final plan = buildAnalysisPlan(
      episodes: [
        FingerprintEpisode(
          episodeId: 1,
          values: values,
          hopMicros: hop,
          durationMs: 400000,
        ),
      ],
      templates: [
        KnownTemplate(
          id: 3,
          kind: SkipSegmentKind.sting,
          fingerprint: motif,
          durationMs: _ms(16),
        ),
      ],
      discover: false,
    );
    final hits = plan.patterns.single.segments;
    expect(hits, hasLength(2));
    final starts = hits.map((hit) => hit.startMs).toList()..sort();
    expect(starts[0], closeTo(_ms(40), 800));
    expect(starts[1], closeTo(_ms(800), 800));
  });

  test('a short sting is dropped when only its start resembles the print', () {
    final motif = _motif(12, 5);
    final values = _noise(800, 3);
    _write(values, 40, motif);
    _write(values, 400, [
      for (var i = 0; i < motif.length; i++) motif[i] ^ (i < 6 ? 0x3F : 0x03FF),
    ]);
    final plan = buildAnalysisPlan(
      episodes: [
        FingerprintEpisode(
          episodeId: 1,
          values: values,
          hopMicros: hop,
          durationMs: 400000,
        ),
      ],
      templates: [
        KnownTemplate(
          id: 2,
          kind: SkipSegmentKind.sting,
          fingerprint: motif,
          durationMs: _ms(12),
        ),
      ],
      discover: false,
    );
    final hits = plan.patterns.single.segments;
    expect(hits, hasLength(1));
    expect(hits.single.startMs, closeTo(_ms(40), 800));
  });

  test('a later sting is placed on the repeated waveform', () {
    final motif = _motif(12, 5);
    final values = _noise(4000, 3);
    _write(values, 40, motif);
    const durationMs = 400000;
    final envelope = Uint8List(durationMs ~/ envelopeHopMs);
    final shape = Uint8List(80);
    for (var i = 0; i < shape.length; i++) {
      shape[i] = i < 40 ? i : 80 - i;
    }
    void paint(int ms) {
      final at = ms ~/ envelopeHopMs;
      envelope.setRange(at, at + shape.length, shape);
    }

    paint(_ms(40));
    paint(200000);
    final plan = buildAnalysisPlan(
      episodes: [
        FingerprintEpisode(
          episodeId: 1,
          values: values,
          hopMicros: hop,
          durationMs: durationMs,
          envelope: envelope,
        ),
      ],
      templates: [
        KnownTemplate(
          id: 2,
          kind: SkipSegmentKind.sting,
          fingerprint: motif,
          durationMs: _ms(12),
        ),
      ],
      discover: false,
    );
    final starts =
        plan.patterns.single.segments.map((hit) => hit.startMs).toList()
          ..sort();
    expect(starts, hasLength(2));
    expect(starts[0], closeTo(_ms(40), 800));
    expect(starts[1], closeTo(envelopeIndexToMs(200000 ~/ envelopeHopMs), 800));
  });

  test('an intro keeps the shared opening when the rest changes', () {
    final motif = _motif(80, 9);
    final full = _noise(900, 1);
    _write(full, 40, motif);
    final partial = _noise(900, 2);
    _write(partial, 120, motif.sublist(0, 24));
    final outro = _motif(80, 10);
    final outroFull = _noise(900, 3);
    _write(outroFull, 700, outro);
    final outroPartial = _noise(900, 4);
    _write(outroPartial, 200, outro.sublist(outro.length - 24));
    final plan = buildAnalysisPlan(
      episodes: [
        FingerprintEpisode(
          episodeId: 1,
          values: full,
          hopMicros: hop,
          durationMs: 400000,
        ),
        FingerprintEpisode(
          episodeId: 2,
          values: partial,
          hopMicros: hop,
          durationMs: 400000,
        ),
        FingerprintEpisode(
          episodeId: 3,
          values: outroFull,
          hopMicros: hop,
          durationMs: 400000,
        ),
        FingerprintEpisode(
          episodeId: 4,
          values: outroPartial,
          hopMicros: hop,
          durationMs: 400000,
        ),
      ],
      templates: [
        KnownTemplate(
          id: 1,
          kind: SkipSegmentKind.intro,
          fingerprint: motif,
          durationMs: _ms(80),
        ),
        KnownTemplate(
          id: 2,
          kind: SkipSegmentKind.outro,
          fingerprint: outro,
          durationMs: _ms(80),
        ),
      ],
      discover: false,
    );
    final introHits = plan.patterns
        .singleWhere((pattern) => pattern.kind == SkipSegmentKind.intro)
        .segments;
    final introSource = introHits.singleWhere((hit) => hit.episodeId == 1);
    final introOther = introHits.singleWhere((hit) => hit.episodeId == 2);
    expect(introSource.endMs - introSource.startMs, closeTo(_ms(80), 800));
    expect(introOther.startMs, closeTo(_ms(120), 800));
    expect(introOther.endMs - introOther.startMs, closeTo(_ms(24), 800));
    final outroHits = plan.patterns
        .singleWhere((pattern) => pattern.kind == SkipSegmentKind.outro)
        .segments;
    final outroOther = outroHits.singleWhere((hit) => hit.episodeId == 4);
    expect(outroOther.endMs - outroOther.startMs, closeTo(_ms(24), 800));
    expect(outroOther.endMs, closeTo(_ms(224), 800));
  });

  test('a re-encoded tail keeps the template duration', () {
    final motif = _motif(80, 4);
    final source = _noise(900, 1);
    _write(source, 40, motif);
    final copy = _noise(900, 2);
    _write(copy, 300, motif);
    // Quatre points de queue qui ne collent plus : l’ancienne suite
    // s’arrêtait là, environ une demi-seconde avant la fin tracée.
    for (var i = motif.length - 4; i < motif.length; i++) {
      copy[300 + i] = motif[i] ^ 0x00FFFFFF;
    }
    final plan = buildAnalysisPlan(
      episodes: [
        FingerprintEpisode(
          episodeId: 1,
          values: source,
          hopMicros: hop,
          durationMs: 400000,
        ),
        FingerprintEpisode(
          episodeId: 2,
          values: copy,
          hopMicros: hop,
          durationMs: 400000,
        ),
      ],
      templates: [
        KnownTemplate(
          id: 7,
          kind: SkipSegmentKind.ad,
          fingerprint: motif,
          durationMs: _ms(80),
        ),
      ],
      discover: false,
    );
    final hits = plan.patterns.single.segments;
    final other = hits.singleWhere((hit) => hit.episodeId == 2);
    expect(other.startMs, closeTo(_ms(300), 400));
    expect(other.endMs - other.startMs, closeTo(_ms(80), 400));
  });

  test('a template shorter than eight values is not searched', () {
    final motif = _motif(6, 2);
    final values = _noise(400, 1);
    _write(values, 30, motif);
    _write(values, 120, motif);
    final plan = buildAnalysisPlan(
      episodes: [
        FingerprintEpisode(
          episodeId: 1,
          values: values,
          hopMicros: hop,
          durationMs: 200000,
        ),
      ],
      templates: [
        KnownTemplate(
          id: 1,
          kind: SkipSegmentKind.sting,
          fingerprint: motif,
          durationMs: _ms(6),
        ),
      ],
      discover: false,
    );
    expect(plan.patterns, isEmpty);
  });

  test('intro and outro keep a single best match per episode', () {
    for (final kind in [SkipSegmentKind.intro, SkipSegmentKind.outro]) {
      final motif = _motif(24, kind.index + 3);
      final values = _noise(900, 5);
      _write(values, 40, motif);
      for (var i = 0; i < 12; i++) {
        values[40 + i * 2] ^= 0x00FFFFFF;
      }
      _write(values, 500, motif);
      final plan = buildAnalysisPlan(
        episodes: [
          FingerprintEpisode(
            episodeId: 1,
            values: values,
            hopMicros: hop,
            durationMs: 400000,
          ),
        ],
        templates: [
          KnownTemplate(
            id: 8,
            kind: kind,
            fingerprint: motif,
            durationMs: _ms(24),
          ),
        ],
        discover: false,
      );
      expect(plan.patterns, hasLength(1), reason: kind.name);
      expect(plan.patterns.single.segments, hasLength(1));
      expect(
        plan.patterns.single.segments.single.startMs,
        closeTo(_ms(500), 800),
      );
    }
  });

  test('the same ad can occur twice in one episode', () {
    final motif = _motif(100, 15);
    final values = _noise(2000, 3);
    _write(values, 80, motif);
    _write(values, 900, motif);
    final plan = buildAnalysisPlan(
      episodes: [
        FingerprintEpisode(
          episodeId: 1,
          values: values,
          hopMicros: hop,
          durationMs: 400000,
        ),
      ],
      templates: [
        KnownTemplate(
          id: 7,
          kind: SkipSegmentKind.ad,
          fingerprint: motif,
          durationMs: _ms(100),
        ),
      ],
      discover: false,
    );
    final starts =
        plan.patterns.single.segments.map((hit) => hit.startMs).toList()
          ..sort();
    expect(starts, hasLength(2));
    expect(starts[0], closeTo(_ms(80), 1500));
    expect(starts[1], closeTo(_ms(900), 1500));
  });

  test('known templates are matched before a new pattern is created', () {
    final motif = _motif(100, 15);
    final episodes = [
      _episode(id: 1, length: 1500, seed: 1, at: 80, motif: motif),
      _episode(id: 2, length: 1500, seed: 2, at: 500, motif: motif),
    ];
    final plan = buildAnalysisPlan(
      episodes: episodes,
      templates: [
        KnownTemplate(
          id: 7,
          kind: SkipSegmentKind.sponsor,
          fingerprint: motif,
          durationMs: _ms(100),
        ),
      ],
    );
    expect(plan.patterns, hasLength(1));
    expect(plan.patterns.single.templateId, 7);
    expect(plan.patterns.single.kind, SkipSegmentKind.sponsor);
    expect(plan.patterns.single.segments, hasLength(2));
    expect(plan.patterns.single.confidence, crossEpisodeConfidence);
    expect(plan.patterns.single.segments, isNotEmpty);
  });

  test('music inside one episode is dropped, speech is only a candidate', () {
    final motif = _motif(100, 21);
    final musicValues = _placed(1200, 2, 40, motif);
    _write(musicValues, 400, motif);
    // Deux passages de musique, pas une période : le ratio suffit.
    expect(
      discoverPatterns([
        FingerprintEpisode(
          episodeId: 1,
          values: musicValues,
          hopMicros: hop,
          durationMs: 400000,
          speech: _level(60, 0),
        ),
      ]),
      isEmpty,
    );

    final spoken = FingerprintEpisode(
      episodeId: 4,
      values: _placed(1200, 3, 40, motif),
      hopMicros: hop,
      durationMs: 400000,
      speech: _level(60, 255),
    );
    final copy = FingerprintEpisode(
      episodeId: 4,
      values: List<int>.from(spoken.values),
      hopMicros: hop,
      durationMs: 400000,
      speech: _level(60, 255),
    );
    _write(copy.values, 400, motif);
    final kept = discoverPatterns([copy]);
    expect(kept, hasLength(1));
    expect(kept.single.classification.autoSkip, isFalse);
    expect(kept.single.classification.kind, isNull);
    expect(
      kept.single.classification.confidence,
      greaterThanOrEqualTo(lowConfidenceCutoff),
    );
    expect(
      kept.single.classification.confidence,
      lessThan(crossEpisodeConfidence),
    );

    // Refrain toutes les ~21 s, trois fois : rejeté même sans note de parole.
    final loop = _noise(1200, 8);
    _write(loop, 40, motif);
    _write(loop, 210, motif);
    _write(loop, 380, motif);
    expect(
      discoverPatterns([
        FingerprintEpisode(
          episodeId: 9,
          values: loop,
          hopMicros: hop,
          durationMs: 400000,
        ),
      ]),
      isEmpty,
    );
  });

  test('a musical intro shared by episodes is still skipped', () {
    final jingle = _motif(80, 30);
    final found = discoverPatterns([
      _episode(
        id: 1,
        length: 1600,
        seed: 1,
        at: 6,
        motif: jingle,
        speech: _level(30, 0),
      ),
      _episode(
        id: 2,
        length: 1600,
        seed: 2,
        at: 6,
        motif: jingle,
        speech: _level(30, 0),
      ),
      _episode(
        id: 3,
        length: 1600,
        seed: 3,
        at: 6,
        motif: jingle,
        speech: _level(30, 0),
      ),
    ]);
    expect(found, hasLength(1));
    expect(found.single.classification.kind, SkipSegmentKind.intro);
    expect(found.single.classification.autoSkip, isTrue);
    expect(found.single.classification.confidence, crossEpisodeConfidence);
  });

  test('a sparse bridge of one match in three is not an ad', () {
    final motif = _motif(120, 50);
    final noisy = List<int>.from(motif);
    for (var i = 0; i < noisy.length; i++) {
      if (i % 3 != 0) noisy[i] = motif[i] ^ 0x00FFFFFF;
    }
    expect(
      discoverPatterns([
        _episode(id: 1, length: 1500, seed: 1, at: 200, motif: motif),
        _episode(id: 2, length: 1500, seed: 2, at: 800, motif: noisy),
      ]),
      isEmpty,
    );
  });

  test('a dynamic ad stays an ad when the speech score is high', () {
    final ad = _motif(120, 44);
    final found = discoverPatterns([
      _episode(
        id: 1,
        length: 1800,
        seed: 1,
        at: 80,
        motif: ad,
        speech: _level(40, 255),
      ),
      _episode(
        id: 2,
        length: 1800,
        seed: 2,
        at: 700,
        motif: ad,
        speech: _level(40, 255),
      ),
    ]);
    expect(found.single.classification.kind, SkipSegmentKind.ad);
    expect(found.single.classification.autoSkip, isTrue);
  });

  test('split outro pieces join and run to the end of the file', () {
    const gap = 32;
    final first = _motif(40, 21);
    final second = _motif(50, 22);
    final third = _motif(40, 23);
    const start = 719;
    final secondAt = start + first.length + gap;
    final thirdAt = secondAt + second.length + gap;
    final endIndex = thirdAt + third.length;
    final durationMs = _ms(endIndex) + 4000;
    expect(durationMs - _ms(start), lessThanOrEqualTo(60000));

    FingerprintEpisode episode(int id) {
      final values = _noise(endIndex + 80, id * 19);
      _write(values, start, first);
      _write(values, secondAt, second);
      _write(values, thirdAt, third);
      return FingerprintEpisode(
        episodeId: id,
        values: values,
        hopMicros: hop,
        durationMs: durationMs,
      );
    }

    final found = discoverPatterns([episode(1), episode(2)]);
    final outros = found.where(
      (pattern) => pattern.classification.kind == SkipSegmentKind.outro,
    );
    expect(outros, hasLength(1));
    for (final hit in outros.single.occurrences) {
      expect((hit.startMs - _ms(start)).abs(), lessThanOrEqualTo(500));
      expect(hit.endMs, durationMs);
    }
  });

  test('an outro ends at each file, not at one shared clock time', () {
    final motif = _motif(100, 31);
    FingerprintEpisode build(int id, int durationMs) {
      final at =
          ((durationMs - 4000) * 1000) ~/ chromaprintStoredHopMicros -
          motif.length;
      final values = _noise(at + motif.length + 40, id);
      _write(values, at, motif);
      return FingerprintEpisode(
        episodeId: id,
        values: values,
        hopMicros: hop,
        durationMs: durationMs,
      );
    }

    const short = 200000;
    const long = 260000;
    final found = discoverPatterns([build(1, short), build(2, long)]);
    final outros = found.where(
      (pattern) => pattern.classification.kind == SkipSegmentKind.outro,
    );
    expect(outros, hasLength(1));
    final byId = {
      for (final hit in outros.single.occurrences) hit.episodeId: hit,
    };
    expect(byId[1]!.endMs, short);
    expect(byId[2]!.endMs, long);
    expect(short - byId[1]!.startMs, lessThanOrEqualTo(60000));
    expect(long - byId[2]!.startMs, lessThanOrEqualTo(60000));
    expect((byId[2]!.startMs - byId[1]!.startMs).abs(), greaterThan(30000));
  });
  test('an episode that matches a known template is not compared again', () {
    final known = _motif(100, 41);
    final other = _motif(100, 42);
    final first = _noise(2000, 5);
    final second = _noise(2000, 6);
    _write(first, 100, known);
    _write(second, 300, known);
    _write(first, 900, other);
    _write(second, 1300, other);
    FingerprintEpisode episode(int id, List<int> values) => FingerprintEpisode(
      episodeId: id,
      values: values,
      hopMicros: hop,
      durationMs: 400000,
    );
    final plan = buildAnalysisPlan(
      episodes: [episode(1, first), episode(2, second)],
      templates: [
        KnownTemplate(
          id: 7,
          kind: SkipSegmentKind.ad,
          fingerprint: known,
          durationMs: _ms(100),
        ),
      ],
      focusEpisodeId: 2,
      contextLayer: false,
    );
    expect(plan.patterns, hasLength(1));
    expect(plan.patterns.single.templateId, 7);
  });

  test('a shared portion longer than two minutes is not compared', () {
    final long = _motif(1100, 43);
    final found = discoverPatterns([
      _episode(id: 1, length: 3000, seed: 1, at: 100, motif: long),
      _episode(id: 2, length: 3000, seed: 2, at: 600, motif: long),
    ]);
    expect(found, isEmpty);
  });

  test('envelopes that do not follow each other drop the chroma match', () {
    final motif = _motif(160, 44);
    FingerprintEpisode episode(int id, int at, Uint8List envelope) {
      final values = _noise(2000, id * 31);
      _write(values, at, motif);
      return FingerprintEpisode(
        episodeId: id,
        values: values,
        hopMicros: hop,
        durationMs: _ms(2000),
        envelope: envelope,
      );
    }

    Uint8List envelope(int seed) {
      final frames = _ms(2000) ~/ envelopeHopMs + 50;
      final out = Uint8List(frames);
      var state = seed;
      for (var i = 0; i < frames; i++) {
        state = (1664525 * state + 1013904223) & 0x7fffffff;
        out[i] = 20 + state % 200;
      }
      return out;
    }

    final a = envelope(1);
    final b = envelope(2);
    final shift = (_ms(700) - _ms(100)) ~/ envelopeHopMs;
    final copied = Uint8List.fromList(b);
    for (
      var i = _ms(100) ~/ envelopeHopMs;
      i < _ms(260) ~/ envelopeHopMs;
      i++
    ) {
      copied[i + shift] = a[i];
    }
    final unrelated = discoverPatterns([
      episode(1, 100, a),
      episode(2, 700, b),
    ]);
    expect(unrelated, isEmpty);
    final shared = discoverPatterns([
      episode(1, 100, a),
      episode(2, 700, copied),
    ]);
    expect(shared, hasLength(1));
    for (final hit in shared.single.occurrences) {
      final at = hit.episodeId == 1 ? _ms(100) : _ms(700);
      expect(hit.startMs, closeTo(at, 1500));
    }
  });

  test('an Olaf blob is not a Chromaprint print', () {
    final olaf = Uint8List.fromList([
      0x4F,
      0x6C,
      0x61,
      0x66,
      ...List.filled(48, 1),
    ]);
    expect(isChromaprintPrint(olaf), isFalse);
    expect(isChromaprintPrint(encodeFingerprint(_motif(16, 1))), isTrue);
    expect(isChromaprintPrint(Uint8List(0)), isFalse);
  });
}

int _ms(int index) => index * chromaprintStoredHopMicros ~/ 1000;

List<int> _motif(int length, int salt) {
  return [for (var i = 0; i < length; i++) 0xC0000000 + salt * 1000 + i];
}

List<int> _noise(int length, int seed) {
  var state = seed;
  return List<int>.generate(length, (_) {
    state = (1664525 * state + 1013904223) & 0x7fffffff;
    return state;
  });
}

void _write(List<int> values, int at, List<int> motif) {
  for (var i = 0; i < motif.length; i++) {
    values[at + i] = motif[i];
  }
}

FingerprintEpisode _episode({
  required int id,
  required int length,
  required int seed,
  required int at,
  required List<int> motif,
  int durationMs = 400000,
  Uint8List? speech,
}) {
  final values = _noise(length, seed + id * 17);
  _write(values, at, motif);
  return FingerprintEpisode(
    episodeId: id,
    values: values,
    hopMicros: chromaprintStoredHopMicros,
    durationMs: durationMs,
    speech: speech,
  );
}

Uint8List _level(int seconds, int value) {
  return Uint8List(seconds)..fillRange(0, seconds, value);
}

List<int> _placed(int length, int seed, int at, List<int> motif) {
  final values = _noise(length, seed);
  _write(values, at, motif);
  return values;
}
