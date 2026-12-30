import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/platform.dart';
import '../../data/activity_gate.dart';
import '../../data/activity_messages.dart';
import '../../data/automatic_downloads.dart';
import '../../data/download_controller.dart';
import '../../data/app_database.dart';
import '../../data/models.dart';
import '../../data/providers.dart';
import '../../data/transcript_vtt.dart';
import '../../data/status_notifications.dart';
import '../../player/playback_source.dart';
import '../../player/player_controller.dart';
import '../../l10n/l10n.dart';
import '../../settings/settings_controller.dart';
import '../automatic_downloads_page.dart';
import '../episode_page.dart';
import '../router.dart';
import '../widgets/app_bottom_sheet.dart';
import '../widgets/brand.dart';
import '../widgets/empty_state.dart';
import '../widgets/episode_list.dart';
import '../widgets/frosted_header.dart';
import '../widgets/episode_tile.dart';
import '../widgets/list_metrics.dart';
import '../widgets/marquee_text.dart';
import '../widgets/messages.dart';
import 'cover_palette.dart';
import 'podcast_album_header.dart';
import 'podcast_list_order.dart';

/// Deux colonnes dès que la page a cette largeur : la liste, puis l’épisode.
const podcastSplitWidth = 960.0;

class PodcastPage extends ConsumerStatefulWidget {
  const PodcastPage({super.key, required this.podcastId});

  final int podcastId;

  @override
  ConsumerState<PodcastPage> createState() => _PodcastPageState();
}

class _PodcastPageState extends ConsumerState<PodcastPage> {
  EpisodeWindow? _previousEpisodes;
  var _selecting = false;
  final _selected = <int>{};
  final _scrollController = ScrollController();
  var _pastCover = false;
  bool? _reversedApplied;

  /// Épisode ouvert depuis le menu, à la place de celui en lecture.
  int? _openedId;

  /// Lecture dont on a fermé le volet, jusqu’au prochain épisode lancé.
  int? _hiddenPlayingId;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onCoverScroll);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    WidgetsBinding.instance.addPostFrameCallback((_) => _onCoverScroll());
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _onCoverScroll() {
    if (!mounted || !_scrollController.hasClients) return;
    final size = MediaQuery.sizeOf(context);
    final landscape = size.width > size.height;
    final bar = MediaQuery.paddingOf(context).top + kToolbarHeight;
    final past = !landscape && _scrollController.offset > size.width - bar;
    if (past != _pastCover) setState(() => _pastCover = past);
  }

  bool _reversed() => ref.read(podcastListReversedProvider(widget.podcastId));

  /// La file du lecteur reste chronologique : plus ancien en précédent,
  /// plus récent dans À suivre. La page peut afficher l’inverse.
  PlaybackSource _playbackSource() {
    return PlaybackSource.podcast(widget.podcastId, oldestFirst: true);
  }

  EpisodeQuery _showQuery({bool paginated = true}) {
    return EpisodeQuery(
      podcastId: widget.podcastId,
      paginated: paginated,
      oldestFirst: _reversed(),
    );
  }

  void _loadMore() {
    ref.read(episodesProvider(_showQuery()).notifier).loadMore();
  }

  void _leave() {
    if (_selecting) {
      _exitSelection();
      return;
    }
    if (context.canPop()) {
      context.pop();
      return;
    }
    context.go(AppRoutes.library);
  }

  Future<void> _toggleReverse() async {
    await ref
        .read(podcastListReversedProvider(widget.podcastId).notifier)
        .toggle();
    if (!mounted) return;
    final source = ref.read(playerProvider).playbackSource;
    if (!_isThisShow(source)) return;
    ref.read(playerProvider.notifier).setPlaybackSource(_playbackSource());
  }

  bool _isThisShow(PlaybackSource source) {
    final query = source.query;
    return query.podcastId == widget.podcastId &&
        !query.unreadOnly &&
        !query.favoritesOnly &&
        !query.downloadsOnly &&
        !query.cacheOnly &&
        !query.queuedOnly &&
        !query.historyOnly &&
        !query.inProgressOnly &&
        query.playlistId == null &&
        query.search.isEmpty;
  }

  void _withScrollPinned(VoidCallback update) {
    final offset = _scrollController.hasClients
        ? _scrollController.offset
        : null;
    update();
    if (offset == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final max = _scrollController.position.maxScrollExtent;
      _scrollController.jumpTo(offset.clamp(0.0, max));
    });
  }

  void _enterSelection(int id) {
    _withScrollPinned(() {
      setState(() {
        _selecting = true;
        _selected
          ..clear()
          ..add(id);
      });
    });
  }

  void _exitSelection() {
    _withScrollPinned(() {
      setState(() {
        _selecting = false;
        _selected.clear();
      });
    });
  }

  void _toggle(int id) {
    _withScrollPinned(() {
      setState(() {
        if (!_selected.remove(id)) _selected.add(id);
        if (_selected.isEmpty) _selecting = false;
      });
    });
  }

  void _selectAll(List<EpisodeEntry> entries) {
    _withScrollPinned(() {
      setState(() {
        _selecting = true;
        _selected
          ..clear()
          ..addAll(entries.map((entry) => entry.episode.id));
      });
    });
  }

  void _deselectAll() {
    setState(() => _selected.clear());
  }

  EpisodeSelectionSession? _selectionSession(EpisodeWindow? window) {
    if (!_selecting) return null;
    final entries = window?.entries ?? const <EpisodeEntry>[];
    final chosen = [
      for (final entry in entries)
        if (_selected.contains(entry.episode.id)) entry,
    ];
    return EpisodeSelectionSession(
      selectedCount: _selected.length,
      totalCount: entries.length,
      selected: chosen,
      onClose: _exitSelection,
      onSelectAll: () => _selectAll(entries),
      onDeselectAll: _deselectAll,
      bulkActions: const EpisodeBulkActions(favorite: true, download: true),
    );
  }

  int? _detailEpisodeId(int? playingEpisodeId) {
    if (_openedId != null) return _openedId;
    if (playingEpisodeId != null && playingEpisodeId != _hiddenPlayingId) {
      return playingEpisodeId;
    }
    return null;
  }

  void _openBeside(EpisodeEntry entry) {
    setState(() {
      _openedId = entry.episode.id;
      _hiddenPlayingId = null;
    });
  }

  void _closeDetail(int? playingEpisodeId) {
    setState(() {
      _openedId = null;
      _hiddenPlayingId = playingEpisodeId;
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(
      playerProvider.select((state) => (state.podcastId, state.episodeId)),
      (previous, next) {
        if (next.$1 != widget.podcastId || next.$2 == null) return;
        if (previous?.$1 == next.$1 && previous?.$2 == next.$2) return;
        if (_openedId == null && _hiddenPlayingId == null) return;
        setState(() {
          _openedId = null;
          _hiddenPlayingId = null;
        });
      },
    );
    final podcast = ref.watch(podcastProvider(widget.podcastId));
    final episodes = ref.watch(episodesProvider(_showQuery()));
    final reversed = ref.watch(podcastListReversedProvider(widget.podcastId));
    if (_reversedApplied != reversed) {
      _reversedApplied = reversed;
      _previousEpisodes = null;
    }
    final loaded = episodes.asData?.value;
    if (loaded != null) _previousEpisodes = loaded;
    final window = loaded ?? _previousEpisodes;
    return podcast.when(
      loading: () =>
          const Scaffold(body: Center(child: CircularProgressIndicator())),
      error: (error, _) => FrostedScaffold(
        appBar: FrostedAppBar(),
        body: EmptyState(
          title: context.tr('Podcast not found'),
          message: error.toString(),
        ),
      ),
      data: (item) {
        if (item == null) {
          return FrostedScaffold(
            appBar: FrostedAppBar(),
            body: EmptyState(
              title: context.tr('Podcast not found'),
              message: context.tr(
                'This subscription is no longer in the library.',
              ),
            ),
          );
        }
        final eco = ref.watch(
          settingsProvider.select((settings) => settings.ecoMode),
        );
        final background = eco
            ? Colors.black
            : ref
                      .watch(
                        podcastCoverColorProvider(
                          coverColorToken(
                            path: item.imagePath,
                            url: item.imageUrl,
                          ),
                        ),
                      )
                      .asData
                      ?.value ??
                  Colors.black;
        final playingHere = ref.watch(
          playerProvider.select(
            (state) =>
                state.podcastId == item.id && state.hasEpisode && state.playing,
          ),
        );
        final loadedHere = ref.watch(
          playerProvider.select(
            (state) => state.podcastId == item.id && state.hasEpisode,
          ),
        );
        final playingEpisodeId = ref.watch(
          playerProvider.select(
            (state) => state.podcastId == item.id ? state.episodeId : null,
          ),
        );
        final first = window?.entries.firstOrNull;
        final selection = _selectionSession(window);
        // Toujours la même structure Theme → Scaffold → body pour ne pas
        // démonter le CustomScrollView (sinon retour en haut de liste).
        // L’en-tête garde la teinte de la pochette. La liste est assombrie
        // pour le texte blanc, y compris quand l’application est en mode clair.
        final baseTheme = Theme.of(context);
        final pageColor = background;
        final listBackground = immersiveBackground(background);
        final immersiveScheme = ColorScheme.dark(
          primary: Colors.white,
          onPrimary: Colors.black,
          secondary: Colors.white70,
          surface: pageColor,
          onSurface: Colors.white,
          onSurfaceVariant: Colors.white.withValues(alpha: 0.74),
          secondaryContainer: Colors.white.withValues(alpha: 0.18),
          onSecondaryContainer: Colors.white,
          primaryContainer: Colors.white.withValues(alpha: 0.16),
          onPrimaryContainer: Colors.white,
        );
        const appBarTheme = AppBarTheme(
          foregroundColor: Colors.white,
          iconTheme: IconThemeData(color: Colors.white),
          actionsIconTheme: IconThemeData(color: Colors.white),
        );
        final lightOnPage = baseTheme.textTheme.apply(
          bodyColor: Colors.white,
          displayColor: Colors.white,
        );
        final pageTheme = baseTheme.copyWith(
          brightness: Brightness.dark,
          colorScheme: immersiveScheme,
          textTheme: lightOnPage,
          primaryTextTheme: baseTheme.primaryTextTheme.apply(
            bodyColor: Colors.white,
            displayColor: Colors.white,
          ),
          iconTheme: const IconThemeData(color: Colors.white),
          scaffoldBackgroundColor: pageColor,
          appBarTheme: appBarTheme,
          progressIndicatorTheme: const ProgressIndicatorThemeData(
            color: Colors.white,
          ),
          dividerColor: Colors.white24,
          listTileTheme: const ListTileThemeData(
            iconColor: Colors.white,
            textColor: Colors.white,
          ),
        );
        final size = MediaQuery.sizeOf(context);
        final landscape = size.width > size.height;
        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: SystemUiOverlayStyle.light,
          child: Theme(
            data: pageTheme,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final wide = constraints.maxWidth >= podcastSplitWidth;
                final paneId = wide ? _detailEpisodeId(playingEpisodeId) : null;
                final beside = paneId != null;
                final columns = landscape || beside;
                final page = TweenAnimationBuilder<Color?>(
                  tween: ColorTween(end: background),
                  duration: const Duration(milliseconds: 500),
                  builder: (context, color, child) {
                    return FrostedScaffold(
                      scrolled: columns || _pastCover,
                      appBar: selection != null
                          ? EpisodeSelectionAppBar(session: selection)
                          : FrostedAppBar(
                              revealOnScroll: !columns,
                              automaticallyImplyLeading: false,
                              leading: BackButton(onPressed: _leave),
                              title: MarqueeText(
                                text: item.title,
                                style: Theme.of(context).textTheme.titleLarge
                                    ?.copyWith(color: Colors.white),
                              ),
                              actions: _appBarActions(item),
                            ),
                      body: ColoredBox(
                        color: color ?? Colors.black,
                        child: child,
                      ),
                    );
                  },
                  child: PopScope(
                    canPop: !_selecting,
                    onPopInvokedWithResult: (didPop, _) {
                      if (!didPop && _selecting) _exitSelection();
                    },
                    child: supportsPullToRefresh
                        ? FrostedRefreshIndicator(
                            color: Colors.white,
                            backgroundColor: background,
                            onRefresh: () =>
                                _refresh(context, ref, item.feedUrl),
                            child: _podcastScrollView(
                              item: item,
                              window: window,
                              episodes: episodes,
                              pullToRefresh: true,
                              background: listBackground,
                              headerColor: background,
                              showPause: playingHere,
                              onPlay: first == null
                                  ? null
                                  : () => _play(ref, item, first, loadedHere),
                              openInPlace: wide ? _openBeside : null,
                              equalColumns: beside,
                            ),
                          )
                        : _podcastScrollView(
                            item: item,
                            window: window,
                            episodes: episodes,
                            pullToRefresh: false,
                            background: listBackground,
                            headerColor: background,
                            showPause: playingHere,
                            onPlay: first == null
                                ? null
                                : () => _play(ref, item, first, loadedHere),
                            openInPlace: wide ? _openBeside : null,
                            equalColumns: beside,
                          ),
                  ),
                );
                // La liste reste le premier enfant : ouvrir le volet ne la
                // remonte pas, donc le défilement ne revient pas en haut.
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(flex: beside ? 2 : 1, child: page),
                    if (paneId != null) ...[
                      const VerticalDivider(width: 1, thickness: 1),
                      Expanded(
                        child: ClipRect(
                          child: EpisodePage(
                            key: ValueKey(paneId),
                            episodeId: paneId,
                            onClose: () => _closeDetail(playingEpisodeId),
                          ),
                        ),
                      ),
                    ],
                  ],
                );
              },
            ),
          ),
        );
      },
    );
  }

  List<Widget> _appBarActions(Podcast item) {
    return [
      if (item.subscribed)
        IconButton(
          tooltip: item.preferred
              ? context.tr('Remove from preferred shows')
              : context.tr('Mark as a preferred show'),
          onPressed: () => ref
              .read(databaseProvider)
              .setPodcastPreferred(item.id, preferred: !item.preferred),
          icon: PreferredStarIcon(
            selected: item.preferred,
            color: item.preferred ? preferredStarColor : Colors.white,
          ),
        ),
      IconButton(
        tooltip: context.tr('More'),
        onPressed: () => _showPodcastActions(item),
        icon: const Icon(Icons.more_vert, color: Colors.white),
      ),
    ];
  }

  void _showPodcastActions(Podcast item) {
    showAppModalBottomSheet<void>(
      context: context,
      useRootNavigator: true,
      showDragHandle: true,
      builder: (sheetContext) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.refresh),
                title: Text(sheetContext.tr('Refresh this feed')),
                onTap: () {
                  Navigator.pop(sheetContext);
                  _refresh(context, ref, item.feedUrl);
                },
              ),
              ListTile(
                leading: const Icon(Icons.bar_chart_outlined),
                title: Text(sheetContext.tr('Information')),
                onTap: () {
                  Navigator.pop(sheetContext);
                  context.push(AppRoutes.podcastAbout(item.id));
                },
              ),
              if (item.subscribed)
                ListTile(
                  leading: const Icon(Icons.settings_outlined),
                  title: Text(sheetContext.tr('Settings')),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    context.push(AppRoutes.podcastSettings(item.id));
                  },
                ),
              if (item.subscribed)
                ListTile(
                  leading: Icon(
                    item.keepUpdated ? Icons.sync_disabled : Icons.sync,
                  ),
                  title: Text(
                    item.keepUpdated
                        ? sheetContext.tr('Stop keeping this show updated')
                        : sheetContext.tr('Keep this show updated'),
                  ),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    ref
                        .read(databaseProvider)
                        .setPodcastKeepUpdated(
                          item.id,
                          keepUpdated: !item.keepUpdated,
                        );
                  },
                ),
              if (item.subscribed)
                ListTile(
                  leading: const Icon(Icons.downloading),
                  title: Text(context.tr('Automatic download')),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    _showAutoDownload(item);
                  },
                ),
              ListTile(
                leading: Icon(
                  item.subscribed
                      ? Icons.person_remove_outlined
                      : Icons.delete_outline,
                ),
                title: Text(
                  item.subscribed
                      ? sheetContext.tr('Unsubscribe')
                      : sheetContext.tr('Remove the preview'),
                ),
                onTap: () {
                  Navigator.pop(sheetContext);
                  _unsubscribe(context, ref, item);
                },
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _showAutoDownload(Podcast item) async {
    await showAutomaticDownloadSheet(
      context,
      enabled: item.autoDownload,
      selected: podcastAutoDownloadLimit(item.autoDownloadLimit) ?? 0,
      onEnabled: (enabled) async {
        if (!mounted) return false;
        if (!enabled) {
          await ref
              .read(databaseProvider)
              .setPodcastAutoDownload(item.id, autoDownload: false);
          return false;
        }
        final choice = await confirmAutomaticDownloads(context, ref);
        if (!mounted || !choice.proceed) return false;
        await ref
            .read(databaseProvider)
            .setPodcastAutoDownload(item.id, autoDownload: true);
        launchAutomaticDownloads(ref, allowMobileOnce: choice.allowMobileOnce);
        return true;
      },
      onLimit: (limit) async {
        if (!mounted) return;
        final choice = await confirmAutomaticDownloads(context, ref);
        if (!mounted) return;
        await ref.read(databaseProvider).setPodcastsAutoDownloadLimit([
          item.id,
        ], limit == 0 ? null : limit);
        if (!mounted || !choice.proceed) return;
        launchAutomaticDownloads(ref, allowMobileOnce: choice.allowMobileOnce);
      },
    );
  }

  void _play(WidgetRef ref, Podcast item, EpisodeEntry first, bool loadedHere) {
    if (loadedHere) {
      ref.read(playerProvider.notifier).toggle();
      return;
    }
    ref
        .read(playerProvider.notifier)
        .playOrPauseEntry(first, source: _playbackSource());
  }

  Widget _podcastScrollView({
    required Podcast item,
    required EpisodeWindow? window,
    required AsyncValue<EpisodeWindow> episodes,
    required bool pullToRefresh,
    required Color background,
    required Color headerColor,
    required bool showPause,
    required VoidCallback? onPlay,
    void Function(EpisodeEntry entry)? openInPlace,
    bool equalColumns = false,
  }) {
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (notification.metrics.axis != Axis.vertical) return false;
        if (notification is! ScrollUpdateNotification &&
            notification is! ScrollEndNotification) {
          return false;
        }
        if (notification.metrics.extentAfter < 800) _loadMore();
        return false;
      },
      child: _podcastScroll(
        item: item,
        window: window,
        episodes: episodes,
        pullToRefresh: pullToRefresh,
        background: background,
        headerColor: headerColor,
        showPause: showPause,
        onPlay: onPlay,
        openInPlace: openInPlace,
        equalColumns: equalColumns,
      ),
    );
  }

  Widget _podcastScroll({
    required Podcast item,
    required EpisodeWindow? window,
    required AsyncValue<EpisodeWindow> episodes,
    required bool pullToRefresh,
    required Color background,
    required Color headerColor,
    required bool showPause,
    required VoidCallback? onPlay,
    void Function(EpisodeEntry entry)? openInPlace,
    bool equalColumns = false,
  }) {
    final size = MediaQuery.sizeOf(context);
    final landscape = size.width > size.height || equalColumns;
    final scroll = CustomScrollView(
      key: PageStorageKey<String>('podcast-scroll-${widget.podcastId}'),
      controller: _scrollController,
      physics: pullToRefresh ? const AlwaysScrollableScrollPhysics() : null,
      slivers: [
        if (!landscape)
          SliverToBoxAdapter(
            child: PodcastAlbumHeader(
              podcast: item,
              showPause: showPause,
              onPlay: onPlay,
              onBack: _leave,
              onMore: () => _showPodcastActions(item),
              onReverse: _toggleReverse,
              reversed: ref.watch(
                podcastListReversedProvider(widget.podcastId),
              ),
              onAutomaticDownload: () => _showAutoDownload(item),
              surface: headerColor,
            ),
          ),
        if (landscape)
          SliverToBoxAdapter(
            child: PodcastDescription(
              html: item.description,
              surface: background,
            ),
          ),
        ..._episodeSlivers(
          window: window,
          episodes: episodes,
          background: background,
          openInPlace: openInPlace,
        ),
      ],
    );
    if (!landscape) return scroll;
    return PodcastLandscapeFrame(
      podcast: item,
      showPause: showPause,
      onPlay: onPlay,
      onReverse: _toggleReverse,
      reversed: ref.watch(podcastListReversedProvider(widget.podcastId)),
      onAutomaticDownload: () => _showAutoDownload(item),
      listColor: background,
      surface: headerColor,
      episodes: scroll,
      equalColumns: equalColumns,
    );
  }

  List<Widget> _episodeSlivers({
    required EpisodeWindow? window,
    required AsyncValue<EpisodeWindow> episodes,
    required Color background,
    void Function(EpisodeEntry entry)? openInPlace,
  }) {
    if (window == null) {
      return episodes.when(
        loading: () => [
          DecoratedSliver(
            decoration: BoxDecoration(color: background),
            sliver: const SliverFillRemaining(
              hasScrollBody: false,
              child: Center(
                child: CircularProgressIndicator(color: Colors.white),
              ),
            ),
          ),
        ],
        error: (error, _) => [
          DecoratedSliver(
            decoration: BoxDecoration(color: background),
            sliver: SliverFillRemaining(
              hasScrollBody: false,
              child: EmptyState(
                title: context.tr('Episodes unavailable'),
                message: error.toString(),
              ),
            ),
          ),
        ],
        data: (_) => const [],
      );
    }
    if (window.entries.isEmpty) {
      return [
        DecoratedSliver(
          decoration: BoxDecoration(color: background),
          sliver: SliverFillRemaining(
            hasScrollBody: false,
            child: EmptyState(
              title: context.tr('No episodes'),
              message: context.tr(
                'This feed does not contain an audio episode yet.',
              ),
            ),
          ),
        ),
      ];
    }
    return _episodeListSlivers(window, background, openInPlace);
  }

  List<Widget> _episodeListSlivers(
    EpisodeWindow window,
    Color background,
    void Function(EpisodeEntry entry)? openInPlace,
  ) {
    final source = _playbackSource();
    return [
      DecoratedSliver(
        decoration: BoxDecoration(color: background),
        sliver: SliverPadding(
          padding: underChrome(
            context,
            const EdgeInsets.only(top: 4, bottom: 24),
          ),
          sliver: SliverList.builder(
            addAutomaticKeepAlives: false,
            itemCount: window.entries.length + (window.hasMore ? 1 : 0),
            itemBuilder: (context, index) {
              if (index >= window.entries.length) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (!mounted) return;
                  _loadMore();
                });
                return const Padding(
                  padding: EdgeInsets.symmetric(vertical: 16),
                  child: Center(
                    child: CircularProgressIndicator(color: Colors.white),
                  ),
                );
              }
              final entry = window.entries[index];
              final id = entry.episode.id;
              return EpisodeTile(
                key: ValueKey(id),
                entry: entry,
                queueStyle: true,
                showPodcast: false,
                ecoFromShow: true,
                playbackSource: source,
                selecting: _selecting,
                selected: _selected.contains(id),
                onLongPress: () => _enterSelection(id),
                onToggleSelect: () => _toggle(id),
                openInPlace: openInPlace,
              );
            },
          ),
        ),
      ),
      DecoratedSliver(
        decoration: BoxDecoration(color: background),
        sliver: const SliverFillRemaining(
          hasScrollBody: false,
          child: SizedBox.shrink(),
        ),
      ),
    ];
  }

  Future<void> _refresh(
    BuildContext context,
    WidgetRef ref,
    String feedUrl,
  ) async {
    try {
      await waitUntilDownloadsIdle(
        busy: () => downloadsAreBusy(
          running: ref.read(downloadProgressProvider).length,
          waiting: ref.read(downloadWaitingCountProvider),
        ),
        alive: () => context.mounted,
      );
      if (!context.mounted) return;
      final saved = await ref.read(feedServiceProvider).refresh(feedUrl);
      final podcast = await ref
          .read(databaseProvider)
          .getPodcast(saved.podcastId);
      if (podcast != null &&
          shouldNotifyNewEpisodes(
            notifyNewEpisodes: ref.read(settingsProvider).notifyNewEpisodes,
            keepUpdated: podcast.keepUpdated,
            episodeNotification: podcast.episodeNotification,
            newCount: saved.newEpisodeIds.length,
          )) {
        await announceNewEpisodes(
          ref.read(statusNotificationsProvider),
          ref.read(settingsProvider),
          [
            NewEpisodeArrival(
              podcastId: podcast.id,
              title: podcast.title,
              count: saved.newEpisodeIds.length,
            ),
          ],
          ref.read(activityMessagesProvider.notifier),
        );
      }
      if (context.mounted) showMessage(context, 'Flux actualisé');
      unawaited(ref.read(automaticDownloadRunProvider.notifier).run());
    } catch (error) {
      if (context.mounted) showMessage(context, errorText(error));
    }
  }

  Future<void> _unsubscribe(
    BuildContext context,
    WidgetRef ref,
    Podcast item,
  ) async {
    final isPreview = !item.subscribed;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          isPreview
              ? context.tr('Remove this preview?')
              : context.tr('Unsubscribe?'),
        ),
        content: Text(
          isPreview
              ? context.tr(
                  '“{title}” and its episodes will be removed. Downloaded files will be deleted too.',
                  {'title': item.title},
                )
              : context.tr(
                  '“{title}” and its episodes will be removed from Podavio. Downloaded files will be deleted too.',
                  {'title': item.title},
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.tr('Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(
              isPreview ? context.tr('Remove') : context.tr('Unsubscribe'),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    final database = ref.read(databaseProvider);
    final episodes = await database.episodesForPodcast(item.id);
    final episodeIds = [for (final episode in episodes) episode.id];
    for (final episode in episodes) {
      await deleteEpisodeVtt(
        episodeId: episode.id,
        downloadPath: episode.downloadPath,
      );
    }
    final paths = await database.deletePodcast(item.id);
    final downloads = ref.read(downloadServiceProvider);
    await downloads.deleteFiles(paths);
    await downloads.forgetPartials(episodeIds);
    if (context.mounted) Navigator.pop(context);
  }
}
