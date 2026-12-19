import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/providers.dart';
import '../../l10n/l10n.dart';
import '../../player/player_controller.dart';
import '../widgets/app_bottom_sheet.dart';
import '../widgets/brand.dart';

Future<void> chooseSleepTimer(BuildContext context, WidgetRef ref) {
  return showAppModalBottomSheet<void>(
    context: context,
    theme: themeAboveCover(context),
    isScrollControlled: true,
    showDragHandle: true,
    builder: (context) => const _SleepSheet(),
  );
}

enum _SleepUnit { minutes, hours }

class _SleepSheet extends ConsumerStatefulWidget {
  const _SleepSheet();

  @override
  ConsumerState<_SleepSheet> createState() => _SleepSheetState();
}

class _SleepSheetState extends ConsumerState<_SleepSheet> {
  static const _presets = [5, 15, 30, 45];

  final _amount = TextEditingController(text: '30');
  var _unit = _SleepUnit.minutes;
  var _atEnd = false;
  var _atChapter = false;

  @override
  void initState() {
    super.initState();
    final state = ref.read(playerProvider);
    final remaining = state.sleepRemaining;
    if (remaining != null && remaining > Duration.zero) {
      final minutes = remaining.inMinutes.clamp(1, 24 * 60);
      _amount.text = '$minutes';
    }
    _atEnd = state.sleepAtEnd;
  }

  @override
  void dispose() {
    _amount.dispose();
    super.dispose();
  }

  int? get _value => int.tryParse(_amount.text.trim());

  void _pickPreset(int minutes) {
    setState(() {
      _unit = _SleepUnit.minutes;
      _amount.text = '$minutes';
      _amount.selection = TextSelection.collapsed(offset: _amount.text.length);
    });
  }

  void _start(bool chaptersAvailable) {
    final value = _value;
    if (value == null || value <= 0) return;
    final duration = _unit == _SleepUnit.hours
        ? Duration(hours: value.clamp(1, 24))
        : Duration(minutes: value.clamp(1, 24 * 60));
    ref
        .read(playerProvider.notifier)
        .setSleep(
          duration,
          atEnd: _atEnd,
          atChapter: _atChapter && chaptersAvailable,
        );
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final accent = scheme.primary;
    final episodeId = ref.watch(
      playerProvider.select((state) => state.episodeId),
    );
    final chapterCount = episodeId == null
        ? 0
        : ref.watch(displayChaptersProvider(episodeId)).value?.length ?? 0;
    final chaptersAvailable = chapterCount >= 2;
    final preset = _unit == _SleepUnit.minutes ? _value : null;
    final field = OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: BorderSide(color: scheme.outline),
    );

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          20,
          4,
          20,
          12 + MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                IconTheme(
                  data: IconThemeData(color: scheme.onSurface, size: 22),
                  child: const BedtimeIcon(size: 22),
                ),
                const SizedBox(width: 8),
                Text(
                  context.tr('Sleep timer'),
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Text(
              context.tr('Enter the timer duration'),
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _amount,
                    onChanged: (_) => setState(() {}),
                    keyboardType: TextInputType.number,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    style: TextStyle(color: scheme.onSurface),
                    decoration: InputDecoration(
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 14,
                      ),
                      border: field,
                      enabledBorder: field,
                      focusedBorder: field.copyWith(
                        borderSide: BorderSide(color: accent, width: 1.5),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: InputDecorator(
                    decoration: InputDecoration(
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 4,
                      ),
                      border: field,
                      enabledBorder: field,
                      focusedBorder: field.copyWith(
                        borderSide: BorderSide(color: accent, width: 1.5),
                      ),
                    ),
                    child: DropdownButtonHideUnderline(
                      child: DropdownButton<_SleepUnit>(
                        value: _unit,
                        isExpanded: true,
                        items: [
                          DropdownMenuItem(
                            value: _SleepUnit.minutes,
                            child: Text(context.tr('Minutes')),
                          ),
                          DropdownMenuItem(
                            value: _SleepUnit.hours,
                            child: Text(context.tr('Hours')),
                          ),
                        ],
                        onChanged: (unit) {
                          if (unit == null) return;
                          setState(() => _unit = unit);
                        },
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                for (final minutes in _presets) ...[
                  Expanded(
                    child: _PresetChip(
                      label: '$minutes min',
                      selected: preset == minutes,
                      onTap: () => _pickPreset(minutes),
                    ),
                  ),
                  if (minutes != _presets.last) const SizedBox(width: 8),
                ],
              ],
            ),
            const SizedBox(height: 16),
            DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: scheme.outlineVariant),
              ),
              child: Column(
                children: [
                  _StopSwitch(
                    label: context.tr('Stop at the end of the episode'),
                    value: _atEnd,
                    onChanged: (value) => setState(() => _atEnd = value),
                  ),
                  Divider(height: 1, color: scheme.outlineVariant),
                  _StopSwitch(
                    label: context.tr(
                      'Stop at the end of the chapter (if available)',
                    ),
                    value: chaptersAvailable && _atChapter,
                    onChanged: chaptersAvailable
                        ? (value) => setState(() => _atChapter = value)
                        : null,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 18),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(
                    context.tr('Cancel'),
                    style: TextStyle(
                      color: accent,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: accent,
                    foregroundColor: scheme.onPrimary,
                    elevation: 0,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 10,
                    ),
                    shape: const StadiumBorder(),
                  ),
                  onPressed: _value == null || _value! <= 0
                      ? null
                      : () => _start(chaptersAvailable),
                  child: Text(
                    context.tr('Start the timer'),
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _PresetChip extends StatelessWidget {
  const _PresetChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: selected ? scheme.primaryContainer : Colors.transparent,
      shape: StadiumBorder(
        side: BorderSide(color: selected ? scheme.primary : scheme.outline),
      ),
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: selected ? scheme.primary : scheme.onSurface,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}

class _StopSwitch extends StatelessWidget {
  const _StopSwitch({
    required this.label,
    required this.value,
    required this.onChanged,
  });

  final String label;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 4, 8, 4),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                color: onChanged == null
                    ? scheme.onSurfaceVariant
                    : scheme.onSurface,
              ),
            ),
          ),
          Switch(
            value: value,
            activeThumbColor: scheme.onPrimary,
            activeTrackColor: scheme.primary,
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }
}
