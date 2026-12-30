import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/drime_server.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/actions/remove_from_phone.dart';
import 'package:immich_mobile/presentation/widgets/images/thumbnail.widget.dart';
import 'package:immich_mobile/providers/infrastructure/album.provider.dart';
import 'package:immich_mobile/providers/infrastructure/asset.provider.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/settings.provider.dart';
import 'package:immich_mobile/providers/phone_trash.provider.dart';
import 'package:immich_mobile/widgets/common/confirm_dialog.dart';
import 'package:immich_mobile/widgets/settings/agent_activity.dart';

/// Something an assistant would like to remove. The person sees what it is about and decides; what is done then goes the
/// same way as everything else that is removed.
class AgentRequestPage extends ConsumerStatefulWidget {
  final Map<String, dynamic> request;

  const AgentRequestPage({required this.request, super.key});

  @override
  ConsumerState<AgentRequestPage> createState() => _AgentRequestPageState();
}

class _AgentRequestPageState extends ConsumerState<AgentRequestPage> {
  late final List<String> _items = (widget.request['items'] as List).cast<String>();
  final Set<String> _kept = {};
  bool _isBusy = false;

  /// Freeing up space needs a phone with a trash (#63).
  bool _hasTrash = true;

  String get _kind => widget.request['kind'] as String;
  bool get _isAlbum => _kind == 'delete_album';

  /// The app's ID of an item the assistants know as `p<entry>`
  static String assetOf(String item) => DrimeServer.assetId(int.parse(item.substring(1)));

  Future<List<RemoteAsset>> _assets(List<String> items) async {
    final assets = ref.read(driftProvider).remoteAssetRepository;
    return [for (final item in items) ?await assets.get(assetOf(item))];
  }

  /// Returns to how many items it was done.
  Future<int> _run(List<String> items) async {
    if (_isAlbum) {
      final album = '${widget.request['album']}'.replaceFirst('album-', '');
      await ref.read(remoteAlbumProvider.notifier).deleteAlbum(album);
      return 1;
    }
    final assets = await _assets(items);
    final local = [for (final asset in assets) ?asset.localId];
    var removed = 0;
    if (local.isNotEmpty && mounted) {
      // only what Drime has just confirmed
      removed = (await removeFromPhone(
        context,
        ref,
        local,
        smallCopies: _kind == 'free_up' && ref.read(settingsProvider).appConfig.cleanup.smallCopies,
      )).deleted;
    }
    if (_kind == 'free_up') {
      return removed;
    }
    // One that is still on this phone stays in Drime as well: Drime did not confirm it, or the person said no.
    final gone = [
      for (final asset in await _assets(items))
        if (asset.localId == null && !asset.isTrashed) asset.id,
    ];
    await ref.read(assetServiceProvider).trash(gone);
    return gone.length;
  }

  Future<void> _confirm() async {
    final t = context.t;
    final items = _items.where((item) => !_kept.contains(item)).toList();
    final title = AgentWords.request(t, {...widget.request, 'items': items});
    final isSure = await showDialog<bool>(
      context: context,
      builder: (_) => ConfirmDialog(title: title, content: _about(t), ok: t.confirm),
    );
    if (isSure != true || !mounted) {
      return;
    }
    setState(() => _isBusy = true);
    try {
      final done = await _run(items);
      if (done == 0) {
        // nothing happened, so the proposal stays
        _say(t.agents_kept(count: items.length));
        return;
      }
      final kept = _isAlbum ? 0 : _items.length - done;
      await DrimeService.instance.agents('resolve', {'id': widget.request['id'], 'applied': done, 'kept': kept});
      if (kept > _kept.length) {
        _say(t.agents_kept(count: kept - _kept.length));
      }
      if (mounted) {
        Navigator.of(context).pop();
      }
    } on DrimeException catch (error) {
      _say(error.message);
    } catch (_) {
      _say(t.scaffold_body_error_occurred);
    } finally {
      if (mounted) {
        setState(() => _isBusy = false);
      }
    }
  }

  Future<void> _decline() async {
    final failed = context.t.scaffold_body_error_occurred;
    setState(() => _isBusy = true);
    try {
      await DrimeService.instance.agents('resolve', {'id': widget.request['id'], 'isDeclined': true});
      if (mounted) {
        Navigator.of(context).pop();
      }
    } on Exception catch (error) {
      _say(error is DrimeException ? error.message : failed);
      if (mounted) {
        setState(() => _isBusy = false);
      }
    }
  }

  void _say(String text) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
    }
  }

  String _about(Translations t) => switch (_kind) {
    'free_up' when !_hasTrash => t.free_up_space_no_trash,
    'free_up' => t.agents_free_up_about,
    'delete_album' => t.agents_delete_album_about,
    _ => t.agents_delete_items_about,
  };

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    _hasTrash = ref.watch(phoneTrashProvider).valueOrNull ?? true;
    final isPossible = _hasTrash || _kind != 'free_up';
    final left = _items.where((item) => !_kept.contains(item)).toList();
    return Scaffold(
      appBar: AppBar(centerTitle: false, title: Text(t.agents_proposal)),
      body: CustomScrollView(
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.all(16),
            sliver: SliverList.list(
              children: [
                Text(AgentWords.origin(widget.request), style: context.textTheme.labelMedium),
                if (widget.request['note'] case final String note) ...[
                  const SizedBox(height: 8),
                  Text('“$note”', style: context.textTheme.bodyLarge),
                ],
                const SizedBox(height: 8),
                Text(_about(t)),
              ],
            ),
          ),
          SliverGrid.builder(
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 130,
              mainAxisSpacing: 2,
              crossAxisSpacing: 2,
            ),
            itemCount: _items.length,
            itemBuilder: (context, index) {
              final item = _items[index];
              final isKept = _kept.contains(item);
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                key: ValueKey(item),
                // (an album goes as a whole, and its photos stay)
                onTap: _isBusy || _isAlbum ? null : () => setState(() => isKept ? _kept.remove(item) : _kept.add(item)),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Opacity(
                      opacity: isKept ? 0.35 : 1,
                      child: Thumbnail.remote(remoteId: assetOf(item), thumbhash: ''),
                    ),
                    if (!_isAlbum)
                      Align(
                        alignment: Alignment.bottomRight,
                        child: Padding(
                          padding: const EdgeInsets.all(6),
                          child: Icon(
                            isKept ? Icons.circle_outlined : Icons.check_circle,
                            color: Colors.white,
                            shadows: const [Shadow(blurRadius: 4)],
                          ),
                        ),
                      ),
                  ],
                ),
              );
            },
          ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              FilledButton(
                onPressed: _isBusy || !isPossible || !_isAlbum && left.isEmpty ? null : _confirm,
                child: _isBusy
                    ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
                    : Text(AgentWords.request(t, {...widget.request, 'items': left})),
              ),
              TextButton(onPressed: _isBusy ? null : _decline, child: Text(t.agents_proposal_decline)),
            ],
          ),
        ),
      ),
    );
  }
}
