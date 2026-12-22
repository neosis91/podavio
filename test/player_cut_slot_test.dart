import 'package:flutter_test/flutter_test.dart';
import 'package:podavio/data/analysis_overview.dart';
import 'package:podavio/ui/player/player_cut_slot.dart';

void main() {
  test('a missing file shows the download logo', () {
    expect(
      playerCutChoice(
        downloaded: false,
        analysisEnabled: true,
        fingerprintStatus: null,
        running: false,
        queued: false,
      ),
      isA<PlayerCutDownload>(),
    );
    expect(
      playerCutChoice(
        downloaded: false,
        analysisEnabled: false,
        fingerprintStatus: 'done',
        running: false,
        queued: false,
      ),
      isA<PlayerCutDownload>(),
    );
  });

  test('a saved file stays green while analysis is off', () {
    expect(
      playerCutChoice(
        downloaded: true,
        analysisEnabled: false,
        fingerprintStatus: null,
        running: false,
        queued: false,
      ),
      isA<PlayerCutSaved>(),
    );
  });

  test('an enabled analysis shows its indicator', () {
    expect(
      playerCutChoice(
        downloaded: true,
        analysisEnabled: true,
        fingerprintStatus: null,
        running: false,
        queued: false,
      ),
      isA<PlayerCutAnalysis>().having(
        (choice) => choice.status,
        'status',
        AnalysisOverviewStatus.pending,
      ),
    );
    expect(
      playerCutChoice(
        downloaded: true,
        analysisEnabled: false,
        fingerprintStatus: null,
        running: true,
        queued: false,
      ),
      isA<PlayerCutAnalysis>().having(
        (choice) => choice.status,
        'status',
        AnalysisOverviewStatus.inProgress,
      ),
    );
    expect(
      playerCutChoice(
        downloaded: true,
        analysisEnabled: false,
        fingerprintStatus: 'failed',
        running: false,
        queued: false,
      ),
      isA<PlayerCutAnalysis>().having(
        (choice) => choice.status,
        'status',
        AnalysisOverviewStatus.failed,
      ),
    );
  });

  test('a finished analysis shows episode segmentation', () {
    expect(
      playerCutChoice(
        downloaded: true,
        analysisEnabled: true,
        fingerprintStatus: 'done',
        running: false,
        queued: false,
      ),
      isA<PlayerCutScissors>(),
    );
  });

  test('an analysis still running keeps the indicator', () {
    expect(
      playerCutChoice(
        downloaded: true,
        analysisEnabled: true,
        fingerprintStatus: 'done',
        running: true,
        queued: false,
      ),
      isA<PlayerCutAnalysis>().having(
        (choice) => choice.status,
        'status',
        AnalysisOverviewStatus.inProgress,
      ),
    );
    expect(
      playerCutChoice(
        downloaded: true,
        analysisEnabled: false,
        fingerprintStatus: 'done',
        running: false,
        queued: true,
      ),
      isA<PlayerCutAnalysis>().having(
        (choice) => choice.status,
        'status',
        AnalysisOverviewStatus.pending,
      ),
    );
  });
}
