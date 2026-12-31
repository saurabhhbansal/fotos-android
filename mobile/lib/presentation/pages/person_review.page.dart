import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/person.model.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/widgets/images/remote_image_provider.dart';
import 'package:immich_mobile/providers/infrastructure/toast.provider.dart';
import 'package:immich_mobile/utils/error_handler.dart';
import 'package:immich_mobile/utils/image_url_builder.dart';

typedef _Match = ({int face, String? person, int photos});

/// Faces and groups that look like somebody. What is tapped joins them, a no is not asked about again.
@RoutePage()
class PersonReviewPage extends ConsumerStatefulWidget {
  final Person person;

  const PersonReviewPage({super.key, required this.person});

  @override
  ConsumerState<PersonReviewPage> createState() => _PersonReviewPageState();
}

class _PersonReviewPageState extends ConsumerState<PersonReviewPage> {
  List<_Match>? _matches;
  bool _hasFailed = false;
  bool _isAdding = false;
  final _chosen = <int>{};

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final matches = await DrimeService.instance.reviewPerson(widget.person.id);
      if (mounted) {
        setState(() => _matches = matches);
      }
    } catch (error, stack) {
      handleError(error, stack: stack, description: 'Failed to look for similar faces');
      if (mounted) {
        setState(() => _hasFailed = true);
      }
    }
  }

  Future<void> _answer(List<_Match> matches, {required bool isThem}) => DrimeService.instance.answerPerson(
    widget.person.id,
    isThem: isThem,
    faces: [
      for (final match in matches)
        if (match.person == null) match.face,
    ],
    people: [for (final match in matches) ?match.person],
  );

  Future<void> _decline(List<_Match> matches) async {
    final gone = {for (final match in matches) match.face};
    try {
      await _answer(matches, isThem: false);
      if (mounted) {
        setState(() {
          _matches = [
            for (final match in _matches!)
              if (!gone.contains(match.face)) match,
          ];
          _chosen.removeAll(gone);
        });
      }
    } catch (error, stack) {
      handleError(error, stack: stack, description: 'Failed to keep who somebody is not');
    }
  }

  Future<void> _add() async {
    final chosen = [
      for (final match in _matches!)
        if (_chosen.contains(match.face)) match,
    ];
    final count = chosen.fold(0, (sum, match) => sum + match.photos);
    final message = context.t.person_photos_added(count: count);
    setState(() => _isAdding = true);
    try {
      await _answer(chosen, isThem: true);
      ref.read(toastServiceProvider).success(message);
      if (mounted) {
        await context.maybePop();
      }
    } catch (error, stack) {
      handleError(error, stack: stack, description: 'Failed to add photos to a person');
    } finally {
      if (mounted) {
        setState(() => _isAdding = false);
      }
    }
  }

  Widget _tile(_Match match) {
    final isChosen = _chosen.contains(match.face);
    return Semantics(
      key: ValueKey(match.face),
      button: true,
      selected: isChosen,
      label: context.t.person_photos(count: match.photos),
      child: GestureDetector(
        onTap: () => setState(() => isChosen ? _chosen.remove(match.face) : _chosen.add(match.face)),
        child: Column(
          children: [
            Expanded(
              child: AspectRatio(
                aspectRatio: 1,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    ClipRRect(
                      borderRadius: const BorderRadius.all(Radius.circular(18)),
                      child: Image(
                        image: RemoteImageProvider(url: getFaceCutUrl(match.face)),
                        fit: BoxFit.cover,
                        errorBuilder: (_, _, _) => ColoredBox(color: context.colorScheme.surfaceContainerHighest),
                      ),
                    ),
                    Positioned(
                      right: 6,
                      bottom: 6,
                      child: Icon(
                        isChosen ? Icons.check_circle_rounded : Icons.circle_outlined,
                        color: isChosen ? context.primaryColor : Colors.white,
                        shadows: const [Shadow(blurRadius: 4, color: Colors.black54)],
                      ),
                    ),
                    Positioned(
                      right: 0,
                      top: 0,
                      child: IconButton(
                        tooltip: context.t.not_this_person,
                        onPressed: () => _decline([match]),
                        icon: const Icon(
                          Icons.close_rounded,
                          color: Colors.white,
                          shadows: [Shadow(blurRadius: 4, color: Colors.black54)],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            SizedBox(
              height: 20,
              child: match.photos > 1
                  ? Text(context.t.person_photos(count: match.photos), style: context.textTheme.bodySmall)
                  : null,
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final matches = _matches;
    final name = widget.person.name;
    return Scaffold(
      appBar: AppBar(
        title: Text(context.t.review_more_photos),
        actions: [TextButton(onPressed: _chosen.isEmpty || _isAdding ? null : _add, child: Text(context.t.add))],
      ),
      body: matches == null || matches.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: _hasFailed
                    ? Text(context.t.scaffold_body_error_occurred)
                    : matches == null
                    ? const CircularProgressIndicator()
                    : Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(context.t.review_nothing, style: context.textTheme.titleMedium),
                          const SizedBox(height: 8),
                          Text(context.t.review_nothing_hint, textAlign: TextAlign.center),
                        ],
                      ),
              ),
            )
          : CustomScrollView(
              slivers: [
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      children: [
                        CircleAvatar(
                          radius: 42,
                          backgroundImage: RemoteImageProvider(
                            url: getFaceThumbnailUrl(widget.person.id, updatedAt: widget.person.updatedAt),
                          ),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          name.isEmpty ? context.t.review_who_unnamed : context.t.review_who(name: name),
                          style: context.textTheme.titleMedium,
                          textAlign: TextAlign.center,
                        ),
                      ],
                    ),
                  ),
                ),
                SliverPadding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  sliver: SliverGrid.builder(
                    gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                      maxCrossAxisExtent: 130,
                      mainAxisExtent: 140,
                      crossAxisSpacing: 12,
                      mainAxisSpacing: 12,
                    ),
                    itemCount: matches.length,
                    itemBuilder: (_, index) => _tile(matches[index]),
                  ),
                ),
                const SliverToBoxAdapter(child: SizedBox(height: 24)),
              ],
            ),
      bottomNavigationBar: matches == null || matches.isEmpty || _chosen.isNotEmpty
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: OutlinedButton(onPressed: () => _decline(matches), child: Text(context.t.review_none)),
              ),
            ),
    );
  }
}
