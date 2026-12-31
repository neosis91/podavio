import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../core/theme.dart';
import '../data/audio_analysis.dart';
import '../data/database_backup.dart';
import '../data/providers.dart';
import '../sync/sync_controller.dart';
import '../l10n/l10n.dart';
import '../player/player_controller.dart';
import '../player/player_sheet_controller.dart';
import 'activity_notices.dart';
import 'nav_catalog.dart';
import 'router.dart';
import 'widgets/brand.dart';
import 'widgets/messages.dart';
import 'widgets/expandable_player.dart';
import 'widgets/update_prompt.dart';

/// Capsule Accueil / Abonnements / Bibliothèque, loupe à part pour Explorer.
final shellTabs = <NavPage>[
  NavPage(AppRoutes.home, 'Home', _material(Icons.home)),
  NavPage(
    AppRoutes.podcasts,
    'Subscriptions',
    ({required Color color, double size = 24}) => IconTheme(
      data: IconThemeData(color: color, size: size),
      child: SubscriptionsIcon(size: size),
    ),
  ),
  NavPage(AppRoutes.library, 'Library', _material(Icons.library_music)),
];

final _searchTab = NavPage(
  AppRoutes.discover,
  'Explore',
  _material(Icons.search),
);

NavIconBuilder _material(IconData data) {
  return ({required Color color, double size = 24}) =>
      Icon(data, color: color, size: size);
}

const _libraryRoots = <String>[
  AppRoutes.library,
  AppRoutes.episodes,
  AppRoutes.queue,
  AppRoutes.playlists,
  AppRoutes.favorites,
  AppRoutes.downloads,
  AppRoutes.cache,
  AppRoutes.stats,
  AppRoutes.preferences,
  AppRoutes.appearance,
  AppRoutes.languages,
  AppRoutes.playback,
  AppRoutes.downloadSettings,
  AppRoutes.analysisSettings,
  AppRoutes.transcriptionSettings,
  AppRoutes.transcriptionManagement,
  AppRoutes.network,
  AppRoutes.about,
  AppRoutes.nearbyShare,
  AppRoutes.licenses,
  AppRoutes.backupRestore,
];

/// Un hot reload garde un provider déjà en erreur. Un seul nouvel essai
/// après le cadre, pour ne pas boucler si l’échec revient.
var _analysisBootstrapRetried = false;

void _watchAnalysisBootstrap(WidgetRef ref) {
  try {
    ref.watch(audioAnalysisBootstrapProvider);
  } catch (_) {
    if (_analysisBootstrapRetried) return;
    _analysisBootstrapRetried = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.invalidate(audioAnalysisBootstrapProvider);
    });
  }
}

class AppShell extends ConsumerWidget {
  const AppShell({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(coverPrefetchProvider);
    ref.watch(mojibakeRepairProvider);
    _watchAnalysisBootstrap(ref);
    ref.watch(automaticDatabaseBackupProvider);
    ref.listen(automaticBackupFailureProvider, (previous, next) {
      if (next == 0 || next == previous) return;
      showMessage(context, context.tr('Could not export the database'));
    });
    ref.watch(syncStatusProvider);
    final path = GoRouterState.of(context).uri.path;
    final wide = MediaQuery.sizeOf(context).width >= 600;
    final desktop = wide && _desktopPlatform(Theme.of(context).platform);
    final padding = MediaQuery.paddingOf(context);
    final selected = _selectedTab(path);
    final hasEpisode = ref.watch(
      playerProvider.select((state) => state.hasEpisode),
    );

    void select(int index) {
      ref.read(playerSheetProvider.notifier).collapse();
      final target = index < 0 ? _searchTab.path : shellTabs[index].path;
      context.go(target);
    }

    final navigation = _NavChrome(
      selectedIndex: selected,
      onSelected: select,
      rail: wide,
      reservePlayer: hasEpisode && !wide,
      windowColor: desktop ? _desktopWindow(context) : null,
    );

    final page = child;
    final minimize =
        Theme.of(context).platform == TargetPlatform.android &&
        _shellRoot(path) &&
        ref.watch(playerProvider.select((state) => state.playing));

    final Widget shell;
    if (!wide) {
      shell = Stack(
        clipBehavior: Clip.none,
        children: [
          Scaffold(
            extendBody: true,
            body: page,
            bottomNavigationBar: navigation,
          ),
          ExpandablePlayer(
            bottomInset: padding.bottom + _expandedBody + _playerGap,
          ),
          const UpdatePrompt(),
        ],
      );
    } else {
      final scheme = Theme.of(context).colorScheme;
      final clearance = hasEpisode
          ? _contentClearanceAboveMiniPlayer(
              bottomInset: desktop ? 12 : padding.bottom + 12,
              contentInset: desktop ? _desktopInset : 0,
            )
          : 0.0;
      final content = clearance == 0
          ? page
          : MediaQuery.removePadding(
              context: context,
              removeBottom: true,
              child: Padding(
                padding: EdgeInsets.only(bottom: clearance),
                child: page,
              ),
            );
      shell = Scaffold(
        backgroundColor: desktop ? _desktopWindow(context) : null,
        body: Row(
          children: [
            navigation,
            Expanded(
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Padding(
                    padding: desktop
                        ? const EdgeInsets.all(_desktopInset)
                        : EdgeInsets.zero,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(desktop ? 12 : 0),
                      child: ColoredBox(
                        color: desktop
                            ? scheme.surfaceContainer
                            : scheme.surface,
                        child: content,
                      ),
                    ),
                  ),
                  ExpandablePlayer(
                    bottomInset: desktop ? 12 : padding.bottom + 12,
                    topInset: desktop ? 0 : padding.top,
                  ),
                  const UpdatePrompt(),
                ],
              ),
            ),
          ],
        ),
      );
    }

    return PopScope(
      canPop: !minimize,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || !minimize) return;
        unawaited(_moveAndroidToBackground());
      },
      child: shell,
    );
  }
}

/// Accueil, abonnements, bibliothèque et explorer : le retour système
/// quitte l’application, sauf pendant une lecture.
bool _shellRoot(String path) {
  return path == AppRoutes.home ||
      path == AppRoutes.podcasts ||
      path == AppRoutes.library ||
      path == AppRoutes.discover;
}

const _activityChannel = MethodChannel('org.podavio.app/activity');

Future<void> _moveAndroidToBackground() async {
  try {
    await _activityChannel.invokeMethod<void>('moveToBackground');
  } catch (_) {}
}

bool _desktopPlatform(TargetPlatform platform) {
  return switch (platform) {
    TargetPlatform.linux ||
    TargetPlatform.windows ||
    TargetPlatform.macOS => true,
    _ => false,
  };
}

Color _desktopWindow(BuildContext context) {
  return Theme.of(context).brightness == Brightness.dark
      ? Colors.black
      : Colors.white;
}

const _barHeight = 64.0;
const _barPaddingTop = 4.0;
const _barPaddingBottom = 8.0;
const _expandedBody = _barPaddingTop + _barHeight + _barPaddingBottom;
const _indicatorSize = 56.0;
const _labelInset = 16.0;
const _tabCap = 96.0;
const _capsuleInset = 6.0;
const _searchGap = 12.0;
const _playerGap = 8.0;
const _desktopInset = 8.0;

/// Espace entre le bas du contenu et le haut du mini-lecteur.
double _contentClearanceAboveMiniPlayer({
  required double bottomInset,
  required double contentInset,
}) {
  final raw = bottomInset + miniPlayerHeight - contentInset;
  return raw < 0 ? 0 : raw;
}

int _selectedTab(String path) {
  if (_owns(path, _searchTab.path)) return -1;
  for (var i = 0; i < shellTabs.length; i++) {
    if (_owns(path, shellTabs[i].path)) return i;
  }
  return -2;
}

bool _owns(String path, String tab) {
  if (tab == AppRoutes.home) {
    return path == AppRoutes.home || path == AppRoutes.history;
  }
  if (tab == AppRoutes.podcasts || tab == AppRoutes.discover) {
    return path == tab || path.startsWith('$tab/');
  }
  if (tab == AppRoutes.library) {
    for (final root in _libraryRoots) {
      if (path == root || path.startsWith('$root/')) return true;
    }
  }
  return false;
}

class _NavChrome extends StatelessWidget {
  const _NavChrome({
    required this.selectedIndex,
    required this.onSelected,
    required this.rail,
    required this.reservePlayer,
    this.windowColor,
  });

  final int selectedIndex;
  final ValueChanged<int> onSelected;
  final bool rail;
  final bool reservePlayer;
  final Color? windowColor;

  @override
  Widget build(BuildContext context) {
    if (rail) {
      return _AppRail(
        selectedIndex: selectedIndex,
        onSelected: onSelected,
        background: windowColor,
      );
    }
    final slot = reservePlayer ? miniPlayerHeight + _playerGap : 0.0;
    return SafeArea(
      top: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(height: slot),
          _OpenBar(selectedIndex: selectedIndex, onSelected: onSelected),
        ],
      ),
    );
  }
}

class _AppRail extends StatelessWidget {
  const _AppRail({
    required this.selectedIndex,
    required this.onSelected,
    required this.background,
  });

  final int selectedIndex;
  final ValueChanged<int> onSelected;
  final Color? background;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final pages = [...shellTabs, _searchTab];
    final selected = selectedIndex == -1
        ? pages.length - 1
        : (selectedIndex >= 0 && selectedIndex < pages.length
              ? selectedIndex
              : null);
    return NavigationRail(
      backgroundColor: background ?? scheme.surface,
      selectedIndex: selected,
      groupAlignment: 1,
      labelType: NavigationRailLabelType.all,
      onDestinationSelected: (index) {
        onSelected(index == pages.length - 1 ? -1 : index);
      },
      leading: Padding(
        padding: EdgeInsets.only(top: MediaQuery.paddingOf(context).top + 16),
        child: const SizedBox.square(
          dimension: 48,
          child: Center(child: PodavioIcon(size: 32)),
        ),
      ),
      trailing: const Padding(
        padding: EdgeInsets.only(bottom: 16),
        child: ActivityButton(size: 48),
      ),
      destinations: [
        for (final page in pages)
          NavigationRailDestination(
            icon: _RailIcon(page: page),
            selectedIcon: _RailIcon(page: page),
            label: Text(context.tr(page.label)),
          ),
      ],
    );
  }
}

class _RailIcon extends StatelessWidget {
  const _RailIcon({required this.page});

  final NavPage page;

  @override
  Widget build(BuildContext context) {
    final color = IconTheme.of(context).color;
    if (color == null) return page.buildIcon(color: Colors.transparent);
    return page.buildIcon(color: color);
  }
}

class _OpenBar extends StatelessWidget {
  const _OpenBar({required this.selectedIndex, required this.onSelected});

  final int selectedIndex;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        16,
        _barPaddingTop,
        16,
        _barPaddingBottom,
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final side = _indicatorSize + _searchGap;
          final available = constraints.maxWidth - side * 2;
          return Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const ActivityButton(size: _indicatorSize),
              const SizedBox(width: _searchGap),
              _TabCapsule(
                selectedIndex: selectedIndex,
                availableWidth: available,
                onSelected: onSelected,
              ),
              const SizedBox(width: _searchGap),
              _SearchButton(
                selected: selectedIndex == -1,
                onPressed: () => onSelected(-1),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _TabCapsule extends StatefulWidget {
  const _TabCapsule({
    required this.selectedIndex,
    required this.onSelected,
    this.availableWidth,
  });

  final int selectedIndex;
  final ValueChanged<int> onSelected;
  final double? availableWidth;

  @override
  State<_TabCapsule> createState() => _TabCapsuleState();
}

class _TabCapsuleState extends State<_TabCapsule> {
  double? _drag;

  double _tabExtent(int count) {
    final available = widget.availableWidth ?? _tabCap * count;
    final raw = (available - _capsuleInset * 2) / count;
    return raw.clamp(56.0, _tabCap);
  }

  void _dragTo(double local, double extent, int count) {
    final fromStart = (local - _capsuleInset).clamp(0.0, extent * count);
    setState(() {
      _drag = (fromStart / extent - 0.5).clamp(0.0, count - 1.0);
    });
  }

  void _drop(int count) {
    final drag = _drag;
    setState(() => _drag = null);
    if (drag == null) return;
    final index = drag.round().clamp(0, count - 1);
    if (index != widget.selectedIndex) widget.onSelected(index);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final count = shellTabs.length;
    final extent = _tabExtent(count);
    final selected = widget.selectedIndex;
    final active = _drag ?? (selected < 0 ? null : selected.toDouble());
    final along = extent * (active ?? 0);
    final length = extent * count + _capsuleInset * 2;
    final indicator = active == null
        ? null
        : AnimatedPositioned(
            duration: _drag == null
                ? const Duration(milliseconds: 320)
                : Duration.zero,
            curve: Curves.easeOutCubic,
            left: along,
            top: (_barHeight - _indicatorSize) / 2,
            width: extent,
            height: _indicatorSize,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(_indicatorSize / 2),
              ),
            ),
          );

    final labelScaler = _navLabelScaler(context, extent);
    final tabs = [
      for (var i = 0; i < count; i++)
        SizedBox(
          width: extent,
          height: _barHeight,
          child: _NavButton(
            page: shellTabs[i],
            selected: (_drag?.round() ?? selected) == i,
            labelScaler: labelScaler,
            onPressed: () => widget.onSelected(i),
          ),
        ),
    ];

    return Material(
      color: scheme.surfaceContainer,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(_barHeight / 2),
        side: pureBlackOutline(scheme),
      ),
      clipBehavior: Clip.antiAlias,
      child: GestureDetector(
        onHorizontalDragStart: (details) =>
            _dragTo(details.localPosition.dx, extent, count),
        onHorizontalDragUpdate: (details) =>
            _dragTo(details.localPosition.dx, extent, count),
        onHorizontalDragEnd: (_) => _drop(count),
        onHorizontalDragCancel: () => setState(() => _drag = null),
        child: SizedBox(
          width: length,
          height: _barHeight,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: _capsuleInset),
            child: Stack(
              children: [
                ?indicator,
                Row(children: tabs),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SearchButton extends StatelessWidget {
  const _SearchButton({required this.selected, required this.onPressed});

  final bool selected;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = selected ? scheme.primary : scheme.onSurfaceVariant;
    return Material(
      color: selected
          ? scheme.surfaceContainerHighest
          : scheme.surfaceContainer,
      shape: CircleBorder(side: pureBlackOutline(scheme)),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onPressed,
        customBorder: const CircleBorder(),
        child: SizedBox.square(
          dimension: _indicatorSize,
          child: Tooltip(
            message: context.tr(_searchTab.label),
            child: Center(
              child: _searchTab.buildIcon(color: color, selected: selected),
            ),
          ),
        ),
      ),
    );
  }
}

/// Même corps de texte pour les trois onglets, calé sur le libellé le plus long.
TextScaler _navLabelScaler(BuildContext context, double extent) {
  final style = Theme.of(context).textTheme.bodySmall;
  final fontSize = style?.fontSize ?? 12;
  final scaler = MediaQuery.textScalerOf(context);
  final maxWidth = extent - _labelInset * 2;
  var longest = 0.0;
  for (final page in shellTabs) {
    final painter = TextPainter(
      text: TextSpan(text: context.tr(page.label), style: style),
      textDirection: Directionality.of(context),
      textScaler: scaler,
      maxLines: 1,
    )..layout();
    if (painter.width > longest) longest = painter.width;
    painter.dispose();
  }
  if (longest <= maxWidth || longest == 0) return scaler;
  return TextScaler.linear(
    scaler.scale(fontSize) / fontSize * maxWidth / longest,
  );
}

class _NavButton extends StatelessWidget {
  const _NavButton({
    required this.page,
    required this.selected,
    required this.labelScaler,
    required this.onPressed,
  });

  final NavPage page;
  final bool selected;
  final TextScaler labelScaler;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final foreground = selected ? scheme.primary : scheme.onSurfaceVariant;
    return InkWell(
      onTap: onPressed,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          page.buildIcon(color: foreground, selected: selected),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: _labelInset),
            child: MediaQuery(
              data: MediaQuery.of(context).copyWith(textScaler: labelScaler),
              child: Text(
                context.tr(page.label),
                maxLines: 1,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall
                    ?.copyWith(color: foreground),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
