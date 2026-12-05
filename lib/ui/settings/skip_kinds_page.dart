import 'package:flutter/material.dart';

import '../../data/skip_segments.dart';
import '../../l10n/l10n.dart';
import '../skip_kind_mark.dart';

/// Types sautés dans tous les podcasts.
class SkipKindsPage extends StatelessWidget {
  const SkipKindsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final detail = Theme.of(context).textTheme.bodyMedium
        ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant);
    return Scaffold(
      appBar: AppBar(title: Text(context.tr('Kinds to skip'))),
      body: ListView(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Text(
              context.tr('Skips the chosen kinds in downloaded episodes'),
              style: detail,
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text(context.tr('Applies to every podcast.'), style: detail),
          ),
          for (final kind in SkipSegmentKind.values)
            if (kind != SkipSegmentKind.sponsor) SkipKindSwitch(kind),
        ],
      ),
    );
  }
}
