import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/asr_models.dart';
import '../../data/model_store.dart';
import '../../data/providers.dart';
import '../../l10n/l10n.dart';
import 'settings_section_title.dart';

class TranscriptionSettingsPage extends ConsumerStatefulWidget {
  const TranscriptionSettingsPage({super.key});

  @override
  ConsumerState<TranscriptionSettingsPage> createState() =>
      _TranscriptionSettingsPageState();
}

class _TranscriptionSettingsPageState
    extends ConsumerState<TranscriptionSettingsPage> {
  final _progress = <String, double>{};
  final _busy = <String>{};
  String? _error;

  @override
  Widget build(BuildContext context) {
    final catalog = ref.watch(asrCatalogProvider);
    final downloaded = ref.watch(downloadedAsrModelsProvider).value ?? const [];
    return Scaffold(
      appBar: AppBar(title: Text(context.tr('Transcription models'))),
      body: ListView(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Text(
              context.tr(
                'Local transcription runs on this device. Download the model once.',
              ),
            ),
          ),
          SettingsSectionTitle(context.tr('Transcription models')),
          for (final model in catalog)
            _ModelTile(
              model: model,
              downloaded: downloaded.contains(model.id),
              progress: _progress[model.id],
              busy: _busy.contains(model.id),
              onDownload: () => _download(model),
              onDelete: () => _delete(model),
            ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _download(AsrModelSpec model) async {
    setState(() {
      _busy.add(model.id);
      _error = null;
      _progress[model.id] = 0;
    });
    try {
      await downloadAsrModel(
        model,
        onProgress: (received, total) {
          if (!mounted || total <= 0) return;
          setState(() => _progress[model.id] = received / total);
        },
      );
      ref.invalidate(downloadedAsrModelsProvider);
    } catch (_) {
      if (mounted) {
        setState(() => _error = context.tr('Model download failed'));
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy.remove(model.id);
          _progress.remove(model.id);
        });
      }
    }
  }

  Future<void> _delete(AsrModelSpec model) async {
    await deleteAsrModel(model);
    ref.invalidate(downloadedAsrModelsProvider);
    if (mounted) setState(() {});
  }
}

class _ModelTile extends StatelessWidget {
  const _ModelTile({
    required this.model,
    required this.downloaded,
    required this.progress,
    required this.busy,
    required this.onDownload,
    required this.onDelete,
  });

  final AsrModelSpec model;
  final bool downloaded;
  final double? progress;
  final bool busy;
  final VoidCallback onDownload;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final size = formatModelSize(model.bytes + sileroVadFile.bytes);
    return ListTile(
      title: Text(context.tr(model.titleKey)),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(context.tr('Size: {size}', {'size': size})),
          Text(context.tr('License: {license}', {'license': model.license})),
          Text(context.tr(model.attribution)),
          if (downloaded) Text(context.tr('Downloaded')),
          if (progress != null) LinearProgressIndicator(value: progress),
        ],
      ),
      isThreeLine: true,
      trailing: busy
          ? const SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : downloaded
          ? TextButton(onPressed: onDelete, child: Text(context.tr('Delete')))
          : FilledButton(
              onPressed: onDownload,
              child: Text(context.tr('Download')),
            ),
    );
  }
}
