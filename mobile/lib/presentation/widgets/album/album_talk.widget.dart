import 'dart:async';

import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/extensions/datetime_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/providers/album_talk.provider.dart';
import 'package:immich_mobile/utils/error_handler.dart';
import 'package:immich_mobile/widgets/sharing/shared_report.dart';

/// Initials in a circle
class AlbumMateAvatar extends StatelessWidget {
  final AlbumMate who;
  final double size;

  const AlbumMateAvatar({super.key, required this.who, this.size = 36});

  @override
  Widget build(BuildContext context) {
    final words = who.name.split(RegExp(r'[\s@._-]+')).where((word) => word.isNotEmpty).take(2);
    final initials = words.map((word) => String.fromCharCode(word.runes.first).toUpperCase()).join();
    return ExcludeSemantics(
      child: CircleAvatar(
        radius: size / 2,
        backgroundColor: context.colorScheme.secondaryContainer,
        foregroundColor: context.colorScheme.onSecondaryContainer,
        child: initials.isEmpty
            ? Icon(Icons.person, size: size * 0.6)
            : Text(
                initials,
                textScaler: TextScaler.noScaling,
                style: TextStyle(fontSize: size * 0.38, fontWeight: FontWeight.w600),
              ),
      ),
    );
  }
}

String mateName(BuildContext context, AlbumMate who) => who.isMe
    ? context.t.activity_you
    : who.name.isEmpty
    ? context.t.activity_someone
    : who.name;

class _Counted extends StatelessWidget {
  final IconData icon;
  final int count;
  final String label;
  final VoidCallback? onPressed;

  const _Counted({required this.icon, required this.count, required this.label, required this.onPressed});

  @override
  Widget build(BuildContext context) {
    final color = IconTheme.of(context).color;
    return Semantics(
      label: label,
      value: '$count',
      button: true,
      excludeSemantics: true,
      child: Tooltip(
        message: label,
        child: InkResponse(
          onTap: onPressed,
          radius: 24,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, color: color),
                if (count > 0) ...[
                  const SizedBox(width: 5),
                  Text('$count', style: context.textTheme.labelLarge?.copyWith(color: color)),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The thumb with how many people like it. What Drime refuses is taken back and said.
class AlbumLikeButton extends ConsumerWidget {
  final String album;
  final List<String> photos;

  const AlbumLikeButton({super.key, required this.album, required this.photos});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final comments = ref.watch(albumTalkProvider(album)).valueOrNull ?? const [];
    final isLiked = comments.isLiked(photos);

    Future<void> like() async {
      try {
        await ref.read(albumTalkProvider(album).notifier).like(photos, isOn: !isLiked);
      } catch (error, stack) {
        handleError(error, stack: stack, description: 'Could not like');
      }
    }

    return _Counted(
      icon: isLiked ? Icons.thumb_up : Icons.thumb_up_off_alt,
      count: comments.likes(photos),
      label: isLiked ? context.t.unlike : context.t.like,
      onPressed: () => unawaited(like()),
    );
  }
}

class AlbumCommentsButton extends ConsumerWidget {
  final String album;
  final String photo;

  const AlbumCommentsButton({super.key, required this.album, required this.photo});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final comments = ref.watch(albumTalkProvider(album)).valueOrNull ?? const [];
    return _Counted(
      icon: Icons.chat_bubble_outline,
      count: comments.written(photo).length,
      label: context.t.comments,
      onPressed: () => unawaited(showAlbumComments(context, album: album, photo: photo)),
    );
  }
}

Future<void> showAlbumComments(BuildContext context, {required String album, required String photo}) =>
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => _Comments(album: album, photo: photo),
    );

/// The comments of one photo, with a field to write below them
class _Comments extends ConsumerStatefulWidget {
  final String album;
  final String photo;

  const _Comments({required this.album, required this.photo});

  @override
  ConsumerState<_Comments> createState() => _CommentsState();
}

class _CommentsState extends ConsumerState<_Comments> {
  final _text = TextEditingController();
  bool _isLoading = true;
  bool _isSending = false;
  String? _problem;

  AlbumTalkNotifier get _talk => ref.read(albumTalkProvider(widget.album).notifier);

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<bool> _try(Future<String?> Function() work) async {
    String? problem;
    try {
      problem = await work();
    } catch (error) {
      problem = serverErrorMessage(error) ?? '$error';
    }
    if (mounted) {
      setState(() => _problem = problem);
    }
    return problem == null;
  }

  Future<void> _load() async {
    await _try(() => _talk.refresh(photo: widget.photo));
    if (mounted) {
      setState(() => _isLoading = false);
    }
  }

  Future<void> _send() async {
    final text = _text.text;
    if (_isSending || text.trim().isEmpty) {
      return;
    }
    setState(() => _isSending = true);
    final isSent = await _try(() async {
      await _talk.write(widget.photo, text);
      return null;
    });
    if (mounted) {
      setState(() => _isSending = false);
      if (isSent) {
        _text.clear();
      }
    }
  }

  Widget _buildComment(AlbumComment comment) => Padding(
    padding: const EdgeInsets.only(left: 16, right: 4, bottom: 12),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AlbumMateAvatar(who: comment.who, size: 32),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text.rich(
                TextSpan(
                  text: mateName(context, comment.who),
                  style: context.textTheme.labelLarge,
                  children: [
                    if (comment.at case final at?)
                      TextSpan(text: '  ${at.toLocal().timeAgo()}', style: context.textTheme.bodySmall),
                  ],
                ),
              ),
              SelectableText(comment.text!, style: context.textTheme.bodyLarge),
            ],
          ),
        ),
        if (comment.who.isMe)
          PopupMenuButton<void>(
            itemBuilder: (_) => [
              PopupMenuItem(
                onTap: () => unawaited(
                  _try(() async {
                    await _talk.delete(comment);
                    return null;
                  }),
                ),
                child: Text(context.t.comment_delete),
              ),
            ],
          )
        else
          PopupMenuButton<void>(
            itemBuilder: (_) => [
              PopupMenuItem(onTap: () => unawaited(_report(comment)), child: Text(context.t.shared_report_ask)),
            ],
          ),
      ],
    ),
  );

  Future<void> _report(AlbumComment comment) async {
    final isDone = await SharedReportPage.ofPhoto(
      context,
      widget.album,
      widget.photo,
      comment: (id: comment.id, text: comment.text ?? ''),
    );
    if (isDone && mounted) {
      await _try(() => _talk.refresh(photo: widget.photo));
    }
  }

  @override
  Widget build(BuildContext context) {
    final comments = (ref.watch(albumTalkProvider(widget.album)).valueOrNull ?? const []).written(widget.photo);
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: context.height * 0.7),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(context.t.comments, style: context.textTheme.titleMedium),
            const SizedBox(height: 12),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  if (comments.isEmpty)
                    Padding(
                      padding: const EdgeInsets.all(24),
                      child: Center(
                        child: _isLoading
                            ? const CircularProgressIndicator()
                            : Text(context.t.comments_empty, textAlign: TextAlign.center),
                      ),
                    ),
                  for (final comment in comments) _buildComment(comment),
                ],
              ),
            ),
            if (_problem case final problem?)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                child: Text(problem, style: TextStyle(color: context.colorScheme.error)),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 8, 12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: TextField(
                      controller: _text,
                      minLines: 1,
                      maxLines: 5,
                      textCapitalization: TextCapitalization.sentences,
                      decoration: InputDecoration(
                        hintText: context.t.comment_add,
                        border: const OutlineInputBorder(borderRadius: BorderRadius.all(Radius.circular(24))),
                        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                      ),
                    ),
                  ),
                  ListenableBuilder(
                    listenable: _text,
                    builder: (context, _) => IconButton(
                      tooltip: context.t.send_message,
                      onPressed: _isSending || _text.text.trim().isEmpty ? null : () => unawaited(_send()),
                      color: context.primaryColor,
                      icon: _isSending
                          ? const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(Icons.send),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
