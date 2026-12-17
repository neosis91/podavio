import 'package:flutter_test/flutter_test.dart';
import 'package:podavio/data/analysis_overview.dart';
import 'package:podavio/data/audio_analysis.dart';
import 'package:podavio/data/episode_analysis.dart';

void main() {
  EpisodeAnalysisSnapshot episode({String? status, bool chromaprint = false}) {
    return EpisodeAnalysisSnapshot(
      episodeId: 1,
      title: 'Un',
      fingerprintStatus: status,
      chromaprint: chromaprint,
    );
  }

  test('an episode never analysed waits on every step', () {
    final view = describeEpisodeAnalysis(
      episode(),
      running: false,
      queued: false,
    );
    expect(view.status, AnalysisOverviewStatus.pending);
    expect(
      view.steps.map((step) => step.status),
      everyElement(AnalysisOverviewStatus.pending),
    );
  });

  test('a finished episode checks every step', () {
    final view = describeEpisodeAnalysis(
      episode(status: 'done', chromaprint: true),
      running: false,
      queued: false,
    );
    expect(view.status, AnalysisOverviewStatus.analysed);
    expect(
      view.steps.map((step) => step.status),
      everyElement(AnalysisOverviewStatus.analysed),
    );
  });

  test('a failed decode marks decoding and leaves the rest waiting', () {
    final view = describeEpisodeAnalysis(
      episode(status: 'failed'),
      running: false,
      queued: true,
    );
    expect(view.status, AnalysisOverviewStatus.failed);
    expect(view.steps[0].status, AnalysisOverviewStatus.analysed);
    expect(view.steps[1].phase, EpisodeAnalysisPhase.decoding);
    expect(view.steps[1].status, AnalysisOverviewStatus.failed);
    expect(view.steps[2].status, AnalysisOverviewStatus.pending);
    expect(view.steps[3].status, AnalysisOverviewStatus.pending);
  });

  test('the header percent groups the nine steps', () {
    final waiting = describeEpisodeAnalysis(
      episode(),
      running: false,
      queued: true,
    );
    expect(groupedStepPercent(waiting.steps), 0);

    final decoding = describeEpisodeAnalysis(
      episode(),
      running: true,
      runningPhase: 1,
      queued: false,
    );
    expect(groupedStepPercent(decoding.steps), 11);
    expect(groupedStepPercent(decoding.steps, decodeFraction: 0.5), 17);
    expect(groupedStepPercent(decoding.steps, decodeFraction: 1), 22);

    final done = describeEpisodeAnalysis(
      episode(status: 'done', chromaprint: true),
      running: false,
      queued: false,
    );
    expect(groupedStepPercent(done.steps), 100);
  });

  test('decode progress gives the time left from samples already written', () {
    final started = DateTime.utc(2026, 1, 1, 0, 0, 0);
    final left = remainingFromDecode(
      DecodePace(
        samples: 1000,
        expected: 4000,
        sampleRate: 11025,
        started: started,
      ),
      started.add(const Duration(seconds: 10)),
    );
    expect(left, const Duration(seconds: 30));
    final later = remainingFromDecode(
      DecodePace(
        samples: 1000,
        expected: 4000,
        sampleRate: 11025,
        started: started,
        reportedAt: started.add(const Duration(seconds: 10)),
      ),
      started.add(const Duration(seconds: 12)),
    );
    expect(later, const Duration(seconds: 28));
  });

  test('a decode burst does not collapse the remaining time', () {
    final started = DateTime.utc(2026, 1, 1, 0, 0, 0);
    final now = started.add(const Duration(seconds: 4));
    final left = steadyDecodeRemaining(
      now: now,
      audioSeconds: 8910,
      runningSince: started,
      pace: DecodePace(
        samples: 11025 * 80,
        expected: 11025 * 8910,
        sampleRate: 11025,
        started: started,
        reportedAt: now,
      ),
    );
    expect(left, const Duration(milliseconds: 8910 * 150 - 4000));
  });

  test('a steady decode uses the measured pace', () {
    final started = DateTime.utc(2026, 1, 1, 0, 0, 0);
    final now = started.add(const Duration(seconds: 10));
    final left = steadyDecodeRemaining(
      now: now,
      audioSeconds: 600,
      runningSince: started,
      pace: DecodePace(
        samples: 11025 * 70,
        expected: 11025 * 600,
        sampleRate: 11025,
        started: started,
        reportedAt: now,
      ),
    );
    expect(left, const Duration(milliseconds: 530 * 10000 ~/ 70));
  });

  test('a queued episode waits for the one being decoded', () {
    final started = DateTime.utc(2026, 1, 1, 0, 0, 0);
    final now = started.add(const Duration(seconds: 10));
    final left = episodeRemaining(
      episodeId: 2,
      runningEpisodeId: 1,
      runningDurationSeconds: 40,
      runningSince: started,
      decoding: true,
      pending: [(episodeId: 2, durationSeconds: 40)],
      now: now,
      pace: DecodePace(
        samples: 11025 * 10,
        expected: 11025 * 40,
        sampleRate: 11025,
        started: started,
      ),
    );
    // 30 s still on the current file, then 40 s at the same speed.
    expect(left, const Duration(seconds: 70));
  });

  test('the running episode shows the current step', () {
    final view = describeEpisodeAnalysis(
      episode(),
      running: true,
      runningPhase: 1,
      queued: true,
    );
    expect(view.status, AnalysisOverviewStatus.inProgress);
    expect(view.steps[0].status, AnalysisOverviewStatus.analysed);
    expect(view.steps[1].status, AnalysisOverviewStatus.inProgress);
    expect(view.steps[2].status, AnalysisOverviewStatus.pending);
    expect(view.steps[3].status, AnalysisOverviewStatus.pending);
  });

  test('displayed phases stay aligned with the analysis steps', () {
    expect(
      EpisodeAnalysisPhase.values.map((phase) => phase.name),
      AnalysisStep.values.map((step) => step.name),
    );
  });

  test('a finished step keeps its exact milliseconds', () {
    final fast = analysisDurationText(850, running: false);
    expect(fast.key, '{milliseconds} ms');
    expect(fast.params['milliseconds'], '850');

    final clock = analysisDurationText(850, running: true);
    expect(clock.key, '{seconds} s');
    expect(clock.params['seconds'], '0');

    final measured = analysisDurationText(206400, running: false);
    expect(measured.key, '{minutes} min {seconds} s');
    expect(measured.params['minutes'], '3');
    expect(measured.params['seconds'], '26.400');

    final whole = analysisDurationText(180000, running: false);
    expect(whole.params['minutes'], '3');
    expect(whole.params['seconds'], '00');

    final measuredHour = analysisDurationText(3661500, running: false);
    expect(measuredHour.key, '{hours} h {minutes} min {seconds} s');
    expect(measuredHour.params['hours'], '1');
    expect(measuredHour.params['minutes'], '1');
    expect(measuredHour.params['seconds'], '01.500');

    final runningHour = analysisDurationText(3661500, running: true);
    expect(runningHour.params['seconds'], '01');

    final negative = analysisDurationText(-40, running: false);
    expect(negative.key, '{milliseconds} ms');
    expect(negative.params['milliseconds'], '0');
  });

  test('a failed save keeps the fingerprint steps and stops at saving', () {
    final view = describeEpisodeAnalysis(
      episode(status: 'failed', chromaprint: true),
      running: false,
      queued: false,
    );
    expect(view.status, AnalysisOverviewStatus.failed);
    expect(
      view.steps[EpisodeAnalysisPhase.spectrogram.index].status,
      AnalysisOverviewStatus.analysed,
    );
    expect(
      view.steps[EpisodeAnalysisPhase.saving.index].status,
      AnalysisOverviewStatus.failed,
    );
    expect(
      view.steps[EpisodeAnalysisPhase.savingWaveform.index].status,
      AnalysisOverviewStatus.pending,
    );
  });

  test('a stored running mark resumes at decode or at save', () {
    final decoding = describeEpisodeAnalysis(
      episode(status: 'running'),
      running: false,
      queued: false,
    );
    expect(decoding.status, AnalysisOverviewStatus.inProgress);
    expect(
      decoding.steps[EpisodeAnalysisPhase.decoding.index].status,
      AnalysisOverviewStatus.inProgress,
    );

    final saving = describeEpisodeAnalysis(
      episode(status: 'running', chromaprint: true),
      running: false,
      queued: false,
    );
    expect(
      saving.steps[EpisodeAnalysisPhase.fingerprint.index].status,
      AnalysisOverviewStatus.analysed,
    );
    expect(
      saving.steps[EpisodeAnalysisPhase.saving.index].status,
      AnalysisOverviewStatus.inProgress,
    );
    expect(
      saving.steps[EpisodeAnalysisPhase.matching.index].status,
      AnalysisOverviewStatus.pending,
    );
  });

  test('an out of range phase stays on the first or last step', () {
    final early = describeEpisodeAnalysis(
      episode(),
      running: true,
      runningPhase: -3,
      queued: false,
    );
    expect(early.steps.first.status, AnalysisOverviewStatus.inProgress);
    expect(early.steps[1].status, AnalysisOverviewStatus.pending);

    final late = describeEpisodeAnalysis(
      episode(),
      running: true,
      runningPhase: 99,
      queued: true,
    );
    expect(late.status, AnalysisOverviewStatus.inProgress);
    expect(
      late.steps[EpisodeAnalysisPhase.matching.index].status,
      AnalysisOverviewStatus.analysed,
    );
    expect(late.steps.last.status, AnalysisOverviewStatus.inProgress);
  });

  test('the header percent is hidden once the episode is analysed', () {
    final done = describeEpisodeAnalysis(
      episode(status: 'done', chromaprint: true),
      running: false,
      queued: false,
    );
    expect(analysisPercentText(done), isNull);

    final failed = describeEpisodeAnalysis(
      episode(status: 'failed'),
      running: false,
      queued: false,
    );
    expect(groupedStepPercent(failed.steps), 11);
    final text = analysisPercentText(failed);
    expect(text?.key, '{percent} %');
    expect(text?.params['percent'], '11');

    expect(groupedStepPercent(const []), 0);
    final decoding = describeEpisodeAnalysis(
      episode(),
      running: true,
      runningPhase: 1,
      queued: false,
    );
    expect(groupedStepPercent(decoding.steps, decodeFraction: 2), 22);
    expect(groupedStepPercent(decoding.steps, decodeFraction: -1), 11);
  });

  test('decode progress stays quiet without a usable measurement', () {
    expect(
      runningDecodeFraction(decoding: false, samples: 10, expected: 40),
      isNull,
    );
    expect(
      runningDecodeFraction(decoding: true, samples: 0, expected: 40),
      isNull,
    );
    expect(
      runningDecodeFraction(decoding: true, samples: 10, expected: 0),
      isNull,
    );
    expect(
      runningDecodeFraction(decoding: true, samples: 10, expected: 40),
      0.25,
    );

    final started = DateTime.utc(2026, 1, 1);
    expect(
      remainingFromDecode(
        DecodePace(samples: 0, expected: 10, sampleRate: 1, started: started),
        started.add(const Duration(seconds: 1)),
      ),
      isNull,
    );
    expect(
      remainingFromDecode(
        DecodePace(
          samples: 10,
          expected: 10,
          sampleRate: 1,
          started: started,
        ),
        started.add(const Duration(seconds: 1)),
      ),
      Duration.zero,
    );
    expect(
      remainingFromDecode(
        DecodePace(
          samples: 10,
          expected: 20,
          sampleRate: 1,
          started: started,
          reportedAt: started.add(const Duration(seconds: 1)),
        ),
        started.add(const Duration(seconds: 5)),
      ),
      Duration.zero,
    );
  });

  test('the first seconds of a decode keep the phone pace', () {
    final started = DateTime.utc(2026, 1, 1);
    final now = started.add(const Duration(seconds: 2));
    expect(
      steadyDecodeRemaining(
        now: now,
        audioSeconds: 100,
        runningSince: started,
        pace: DecodePace(
          samples: 11025 * 10,
          expected: 11025 * 100,
          sampleRate: 11025,
          started: started,
          reportedAt: now,
        ),
      ),
      const Duration(milliseconds: 100 * 150 - 2000),
    );
    expect(
      steadyDecodeRemaining(
        now: started.add(const Duration(seconds: 20)),
        audioSeconds: null,
        runningSince: started,
        pace: null,
      ),
      Duration.zero,
    );
  });

  test('an episode that is not decoding yet has no remaining time', () {
    final now = DateTime.utc(2026, 1, 1, 0, 0, 10);
    expect(
      episodeRemaining(
        episodeId: 1,
        runningEpisodeId: 1,
        runningDurationSeconds: 40,
        runningSince: now,
        decoding: false,
        pending: const [],
        now: now,
      ),
      isNull,
    );
    expect(
      episodeRemaining(
        episodeId: 9,
        runningEpisodeId: 1,
        runningDurationSeconds: 40,
        runningSince: now,
        decoding: true,
        pending: const [(episodeId: 2, durationSeconds: 10)],
        now: now,
      ),
      isNull,
    );
    expect(
      episodeRemaining(
        episodeId: 2,
        runningEpisodeId: 1,
        runningDurationSeconds: null,
        runningSince: null,
        decoding: false,
        pending: const [(episodeId: 2, durationSeconds: 10)],
        now: now,
      ),
      const Duration(milliseconds: 10 * 150),
    );
  });
}
