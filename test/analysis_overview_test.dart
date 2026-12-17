import 'package:flutter_test/flutter_test.dart';
import 'package:podavio/data/analysis_overview.dart';
import 'package:podavio/data/hosting_source.dart';
import 'package:podavio/data/skip_segments.dart';

void main() {
  test('a podcast with no download is hidden and one download is shown', () {
    final rows = buildAnalysisOverview(
      catalog: const [
        AnalysisCatalogPodcast(id: 1, title: 'Suivi sans fichier'),
        AnalysisCatalogPodcast(
          id: 2,
          title: 'Un seul fichier',
          feedUrl: 'https://feeds.audiomeans.fr/show.xml',
        ),
      ],
      downloads: const [
        AnalysisDownloadFact(
          podcastId: 2,
          audioUrl: 'https://audio.audiomeans.fr/un.mp3',
          fingerprintStatus: '',
        ),
      ],
      segments: const [
        AnalysisSegmentFact(podcastId: 2, kind: SkipSegmentKind.ad, count: 2),
        AnalysisSegmentFact(
          podcastId: 2,
          kind: SkipSegmentKind.intro,
          count: 1,
        ),
        AnalysisSegmentFact(
          podcastId: 2,
          kind: SkipSegmentKind.selfPromo,
          count: 3,
        ),
        AnalysisSegmentFact(
          podcastId: 2,
          kind: SkipSegmentKind.other,
          count: 4,
        ),
        AnalysisSegmentFact(podcastId: 1, kind: SkipSegmentKind.ad, count: 4),
      ],
    );

    expect(showsOnAnalysisPage(0), isFalse);
    expect(showsOnAnalysisPage(1), isTrue);
    expect(rows.map((row) => row.title), ['Un seul fichier']);
    expect(rows.single.downloadedEpisodes, 1);
    expect(rows.single.hostingSource, 'audiomeans');
    expect(rows.single.status, AnalysisOverviewStatus.pending);
    expect(rows.single.countOf(SkipSegmentKind.ad), 2);
    expect(rows.single.countOf(SkipSegmentKind.intro), 1);
    expect(rows.single.countOf(SkipSegmentKind.selfPromo), 3);
    expect(rows.single.countOf(SkipSegmentKind.other), 4);
    expect(rows.single.countOf(SkipSegmentKind.jingle), 0);
  });

  test('fingerprints group by hosting source', () {
    const hosts = <HostingDownload>[
      (
        podcastId: 1,
        audioUrl: 'https://audio.audiomeans.fr/a.mp3',
        feedUrl: 'https://feeds.audiomeans.fr/a.xml',
      ),
      (
        podcastId: 1,
        audioUrl: 'https://podcasts.audiomeans.fr/b.mp3',
        feedUrl: 'https://feeds.audiomeans.fr/a.xml',
      ),
      (
        podcastId: 2,
        audioUrl: 'https://files.audiomeans.fr/c.mp3',
        feedUrl: 'https://example.com/b.xml',
      ),
      (
        podcastId: 3,
        audioUrl: 'https://mcdn.podbean.com/d.mp3',
        feedUrl: 'https://feed.podbean.com/c.xml',
      ),
    ];

    expect(
      comparisonPodcastIds(
        focusPodcastId: 1,
        focusDownloadCount: 1,
        hosts: hosts,
      ),
      [1],
    );
    expect(
      comparisonPodcastIds(
        focusPodcastId: 1,
        focusDownloadCount: 2,
        hosts: hosts,
      ),
      [1, 2],
    );
    expect(hostingSourceKey('https://audio.audiomeans.fr/a.mp3'), 'audiomeans');
    expect(hostingSourceKey('https://www.audiomeans.fr/a'), 'audiomeans');

    final grouped = groupByHostingSource(
      hosts,
      (row) => hostingSourceKey(hostingUrlOf(row)),
    );
    expect(grouped['audiomeans']!.map((row) => row.podcastId), [1, 1, 2]);
    expect(grouped['podbean']!.single.podcastId, 3);

    final rows = buildAnalysisOverview(
      catalog: const [
        AnalysisCatalogPodcast(id: 1, title: 'Alpha'),
        AnalysisCatalogPodcast(id: 2, title: 'Bravo'),
        AnalysisCatalogPodcast(id: 3, title: 'Charlie'),
      ],
      downloads: const [
        AnalysisDownloadFact(
          podcastId: 1,
          audioUrl: 'https://audio.audiomeans.fr/a.mp3',
          fingerprintStatus: 'done',
        ),
        AnalysisDownloadFact(
          podcastId: 2,
          audioUrl: 'https://files.audiomeans.fr/c.mp3',
          fingerprintStatus: 'failed',
        ),
        AnalysisDownloadFact(
          podcastId: 3,
          audioUrl: 'https://mcdn.podbean.com/d.mp3',
          fingerprintStatus: 'done',
        ),
      ],
      segments: const [],
    );
    final groups = groupAnalysisRows(rows);
    expect(groups.map((group) => group.hostingSource), [
      'audiomeans',
      'podbean',
    ]);
    expect(groups.first.podcasts.map((row) => row.title), ['Alpha', 'Bravo']);
    expect(groups.first.podcasts.last.status, AnalysisOverviewStatus.failed);
    expect(groups.last.podcasts.single.status, AnalysisOverviewStatus.analysed);
  });

  test(
    'a running episode is in progress and a missing fingerprint is pending',
    () {
      expect(
        analysisStatus(
          fingerprintStatuses: const ['done', 'running'],
          running: false,
          queued: false,
        ),
        AnalysisOverviewStatus.inProgress,
      );
      expect(
        analysisStatus(
          fingerprintStatuses: const ['done', ''],
          running: false,
          queued: false,
        ),
        AnalysisOverviewStatus.pending,
      );
      expect(
        analysisStatus(
          fingerprintStatuses: const ['done'],
          running: true,
          queued: false,
        ),
        AnalysisOverviewStatus.inProgress,
      );
      expect(
        analysisStatus(
          fingerprintStatuses: const ['done', 'failed'],
          running: false,
          queued: true,
        ),
        AnalysisOverviewStatus.pending,
      );
      expect(
        analysisStatus(
          fingerprintStatuses: const ['done', 'failed'],
          running: true,
          queued: true,
        ),
        AnalysisOverviewStatus.inProgress,
      );
      expect(
        analysisStatus(
          fingerprintStatuses: const ['done', 'failed', ''],
          running: false,
          queued: false,
        ),
        AnalysisOverviewStatus.failed,
      );
      expect(
        analysisStatus(
          fingerprintStatuses: const ['done', 'done'],
          running: false,
          queued: false,
        ),
        AnalysisOverviewStatus.analysed,
      );
    },
  );

  test('rows keep sponsor counts and put an unknown host last', () {
    final rows = buildAnalysisOverview(
      catalog: const [
        AnalysisCatalogPodcast(
          id: 2,
          title: 'beta',
          imageUrl: '  ',
          imagePath: '',
        ),
        AnalysisCatalogPodcast(id: 1, title: 'Alpha'),
        AnalysisCatalogPodcast(id: 3, title: 'Alpha'),
        AnalysisCatalogPodcast(id: 4, title: 'Sans fichier'),
      ],
      downloads: const [
        AnalysisDownloadFact(
          podcastId: 2,
          audioUrl: '   ',
          fingerprintStatus: 'done',
        ),
        AnalysisDownloadFact(
          podcastId: 1,
          audioUrl: 'https://a.podbean.com/a.mp3',
          fingerprintStatus: 'done',
        ),
        AnalysisDownloadFact(
          podcastId: 1,
          audioUrl: 'https://a.podbean.com/c.mp3',
          fingerprintStatus: 'done',
        ),
        AnalysisDownloadFact(
          podcastId: 3,
          audioUrl: 'https://b.podbean.com/b.mp3',
          fingerprintStatus: 'failed',
        ),
        AnalysisDownloadFact(
          podcastId: 9,
          audioUrl: 'https://cdn.example.co.uk/a.mp3',
          fingerprintStatus: 'done',
        ),
      ],
      segments: const [
        AnalysisSegmentFact(
          podcastId: 1,
          kind: SkipSegmentKind.sponsor,
          count: 2,
        ),
        AnalysisSegmentFact(podcastId: 1, kind: SkipSegmentKind.ad, count: 1),
        AnalysisSegmentFact(podcastId: 1, kind: SkipSegmentKind.ad, count: 0),
        AnalysisSegmentFact(
          podcastId: 1,
          kind: SkipSegmentKind.jingle,
          count: -1,
        ),
      ],
      manualSegments: const {1: 4},
    );

    expect(rows.map((row) => row.id), [9, 1, 3, 2]);
    expect(rows[1].title, 'Alpha');
    expect(rows[1].downloadedEpisodes, 2);
    expect(rows[1].countOf(SkipSegmentKind.ad), 1);
    expect(rows[1].countOf(SkipSegmentKind.sponsor), 2);
    expect(rows[1].countOf(SkipSegmentKind.jingle), 0);
    expect(rows[1].manualSegments, 4);
    expect(rows[1].status, AnalysisOverviewStatus.analysed);
    expect(rows[2].status, AnalysisOverviewStatus.failed);
    expect(rows[3].imageUrl, isNull);
    expect(rows[3].imagePath, isNull);
    expect(rows[3].hostingSource, isEmpty);
    expect(rows.first.title, isEmpty);
    expect(rows.first.hostingSource, 'example');

    final groups = groupAnalysisRows(rows);
    expect(groups.map((group) => group.hostingSource), [
      'example',
      'podbean',
      '',
    ]);
    expect(groups[1].podcasts.map((row) => row.id), [1, 3]);
    expect(hostingSourceLabel(''), 'Other');
    expect(hostingSourceLabel('a'), 'A');
    expect(hostingSourceLabel('podbean'), 'Podbean');

    expect(hostingSourceKey('https://cdn.example.co.uk/a.mp3'), 'example');
    expect(hostingSourceKey('https://example.co.uk/a'), 'example');
    expect(hostingSourceKey(''), isEmpty);
    expect(hostingSourceKey(null), isEmpty);
    expect(
      dominantHostingSource(const [
        'https://a.podbean.com/a.mp3',
        'https://audio.audiomeans.fr/a.mp3',
      ]),
      'audiomeans',
    );
    expect(stingSharesNetwork('', 'audiomeans'), isFalse);
    expect(stingSharesNetwork('audiomeans', 'audiomeans'), isTrue);
    expect(
      comparisonPodcastIds(
        focusPodcastId: 1,
        focusDownloadCount: 2,
        hosts: const [
          (
            podcastId: 1,
            audioUrl: 'pas une url',
            feedUrl: '',
          ),
        ],
      ),
      [1],
    );
  });
}
