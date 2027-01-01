import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/data/store/person.dart';
import 'package:immich_mobile/domain/services/timeline.service.dart';
import 'package:immich_mobile/drime/category_rules.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/drime/smart_album.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/pages/category.page.dart';
import 'package:immich_mobile/presentation/widgets/timeline/followed_timeline.widget.dart';
import 'package:immich_mobile/providers/album_lists.provider.dart';
import 'package:immich_mobile/providers/infrastructure/categories.provider.dart';
import 'package:immich_mobile/providers/search/search_filter.provider.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:immich_mobile/widgets/common/confirm_dialog.dart';
import 'package:intl/intl.dart';
import 'package:openapi/api.dart' show SearchSuggestionType;

/// The photos that fit the rules of a smart album
@RoutePage()
class SmartAlbumPage extends ConsumerWidget {
  final String albumId;

  const SmartAlbumPage({super.key, required this.albumId});

  Future<void> _delete(BuildContext context, WidgetRef ref) async {
    final isSure = await showDialog<bool>(
      context: context,
      builder: (context) => ConfirmDialog(
        title: context.t.smart_album_delete,
        content: context.t.smart_album_delete_about,
        ok: context.t.delete,
      ),
    );
    if (isSure == true && context.mounted) {
      await context.maybePop();
      ref.read(smartAlbumsProvider.notifier).delete(albumId);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final album = ref.watch(smartAlbumsProvider).where((album) => album.id == albumId).firstOrNull;
    return FollowedTimeline(
      photos: smartAlbumPhotosProvider(albumId),
      origin: TimelineOrigin.category,
      title: album?.name ?? '',
      empty: context.t.smart_album_empty,
      error: context.t.scaffold_body_error_occurred,
      menuBuilder: (color, shadows) => PopupMenuButton<VoidCallback>(
        icon: Icon(Icons.more_vert_rounded, color: color, shadows: shadows),
        onSelected: (action) => action(),
        itemBuilder: (_) => [
          PopupMenuItem(
            value: () => unawaited(context.pushRoute(SmartAlbumEditRoute(album: album))),
            child: Text(context.t.edit),
          ),
          PopupMenuItem(value: () => unawaited(_delete(context, ref)), child: Text(context.t.delete)),
        ],
      ),
    );
  }
}

/// Name and rules of a smart album, and how many photos fit right now
@RoutePage()
class SmartAlbumEditPage extends ConsumerStatefulWidget {
  final SmartAlbum? album;

  const SmartAlbumEditPage({super.key, this.album});

  @override
  ConsumerState<SmartAlbumEditPage> createState() => _SmartAlbumEditPageState();
}

class _SmartAlbumEditPageState extends ConsumerState<SmartAlbumEditPage> {
  late final _name = TextEditingController(text: widget.album?.name);
  late List<SmartRule> _rules = widget.album?.rules ?? const [];
  int? _fits;
  Timer? _count;

  @override
  void initState() {
    super.initState();
    if (_rules.isEmpty) {
      _rules = const [SmartRule()];
    }
    _countSoon();
  }

  @override
  void dispose() {
    _count?.cancel();
    _name.dispose();
    super.dispose();
  }

  SmartAlbum get _album =>
      (widget.album ?? ref.read(smartAlbumsProvider.notifier).fresh()).copyWith(name: _name.text.trim(), rules: _rules);

  /// (not after every letter)
  void _countSoon() {
    _count?.cancel();
    _count = Timer(const Duration(milliseconds: 400), () async {
      final rules = _rules;
      int? fits;
      try {
        fits = (await DrimeService.instance.fitting(_album.filters())).length;
      } on Exception {
        fits = null;
      }
      if (mounted && identical(rules, _rules)) {
        setState(() => _fits = fits);
      }
    });
  }

  void _change(List<SmartRule> rules) {
    // an album without a rule would be the whole library
    setState(() => _rules = rules.isEmpty ? const [SmartRule()] : rules);
    _countSoon();
  }

  void _done() {
    final album = _album;
    ref.read(smartAlbumsProvider.notifier).keep(album);
    unawaited(
      widget.album == null ? context.router.replace(SmartAlbumRoute(albumId: album.id)) : context.router.maybePop(),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(context.t.smart_album),
      actions: [
        ValueListenableBuilder(
          valueListenable: _name,
          builder: (_, name, _) =>
              TextButton(onPressed: name.text.trim().isEmpty ? null : _done, child: Text(context.t.done)),
        ),
      ],
    ),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        TextField(
          controller: _name,
          autofocus: widget.album == null,
          textCapitalization: TextCapitalization.sentences,
          decoration: InputDecoration(labelText: context.t.name, border: const OutlineInputBorder()),
        ),
        const SizedBox(height: 24),
        Text(context.t.smart_album_rules, style: context.textTheme.titleSmall),
        const SizedBox(height: 8),
        for (final (index, rule) in _rules.indexed)
          _RuleCard(
            key: ValueKey((index, _rules.length, rule.field)),
            rule: rule,
            onChanged: (rule) => _change([..._rules]..[index] = rule),
            onRemoved: () => _change([..._rules]..removeAt(index)),
          ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () => _change([..._rules, const SmartRule()]),
            icon: const Icon(Icons.add_rounded),
            label: Text(context.t.smart_album_add_rule),
          ),
        ),
        if (_fits case final fits?) ...[
          const SizedBox(height: 8),
          Text(context.t.smart_album_fits(count: fits), style: context.textTheme.bodyMedium),
        ],
      ],
    ),
  );
}

extension on SmartField {
  String title(BuildContext context) => switch (this) {
    .favorite => context.t.favorite,
    .photo => context.t.photos,
    .video => context.t.videos,
    .live => context.t.rule_live,
    .lastDays => context.t.rule_last_days,
    .between => context.t.rule_between,
    .person => context.t.person,
    .city => context.t.city,
    .country => context.t.country,
    .make => context.t.rule_camera_make,
    .model => context.t.camera_model,
    .lens => context.t.lens_model,
    .filename => context.t.rule_filename,
    .kind => context.t.rule_kind,
  };
}

class _RuleCard extends StatelessWidget {
  final SmartRule rule;
  final ValueChanged<SmartRule> onChanged;
  final VoidCallback onRemoved;

  const _RuleCard({super.key, required this.rule, required this.onChanged, required this.onRemoved});

  Widget _day(BuildContext context, String title, DateTime? day, ValueChanged<DateTime> choose) => Expanded(
    child: OutlinedButton(
      onPressed: () async {
        final now = DateTime.now();
        final chosen = await showDatePicker(
          context: context,
          initialDate: day ?? now,
          firstDate: DateTime(1800),
          lastDate: DateTime(now.year + 1),
        );
        if (chosen != null) {
          choose(chosen);
        }
      },
      child: Text(day == null ? title : DateFormat.yMMMd().format(day)),
    ),
  );

  @override
  Widget build(BuildContext context) => Card(
    margin: const EdgeInsets.only(bottom: 8),
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 4, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<SmartField>(
                    value: rule.field,
                    isExpanded: true,
                    items: [
                      for (final field in SmartField.values)
                        DropdownMenuItem(value: field, child: Text(field.title(context))),
                    ],
                    // what was chosen for a person means nothing for a city
                    onChanged: (field) => field == null ? null : onChanged(SmartRule(field: field)),
                  ),
                ),
              ),
              IconButton(tooltip: context.t.remove, onPressed: onRemoved, icon: const Icon(Icons.close_rounded)),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: switch (rule.field.input) {
              .nothing => const SizedBox.shrink(),
              .yesOrNo => SegmentedButton<bool>(
                segments: [
                  ButtonSegment(value: true, label: Text(context.t.yes)),
                  ButtonSegment(value: false, label: Text(context.t.no)),
                ],
                selected: {rule.isOn},
                onSelectionChanged: (chosen) => onChanged(rule.copyWith(isOn: chosen.single)),
              ),
              // day by day up to a month, then a month at a time
              .days => Row(
                children: [
                  IconButton(
                    tooltip: context.t.fewer_days,
                    onPressed: rule.days <= 1
                        ? null
                        : () => onChanged(rule.copyWith(days: rule.days - (rule.days > 30 ? 30 : 1))),
                    icon: const Icon(Icons.remove_circle_outline_rounded),
                  ),
                  Text(context.t.rule_days(count: rule.days)),
                  IconButton(
                    tooltip: context.t.more_days,
                    onPressed: rule.days >= 3630
                        ? null
                        : () => onChanged(rule.copyWith(days: rule.days + (rule.days >= 30 ? 30 : 1))),
                    icon: const Icon(Icons.add_circle_outline_rounded),
                  ),
                ],
              ),
              .range => Row(
                children: [
                  _day(context, context.t.start_date, rule.from, (day) => onChanged(rule.copyWith(from: day))),
                  const SizedBox(width: 8),
                  _day(context, context.t.end_date, rule.to, (day) => onChanged(rule.copyWith(to: day))),
                ],
              ),
              .choice => _Choice(
                rule: rule,
                onChanged: (text) => onChanged(rule.copyWith(text: text)),
              ),
              .words => TextFormField(
                initialValue: rule.text,
                autocorrect: false,
                onChanged: (text) => onChanged(rule.copyWith(text: text)),
              ),
            },
          ),
        ],
      ),
    ),
  );
}

/// What there is in the library
class _Choice extends ConsumerWidget {
  final SmartRule rule;
  final ValueChanged<String> onChanged;

  const _Choice({required this.rule, required this.onChanged});

  Map<String, String> _options(BuildContext context, WidgetRef ref) {
    Map<String, String> known(SearchSuggestionType type) => {
      for (final name in ref.watch(getSearchSuggestionsProvider(.new(type: type))).valueOrNull ?? const <String>[])
        name: name,
    };
    return switch (rule.field) {
      .person => {
        for (final person in ref.watch(PersonStore.instance.all()).valueOrNull ?? const [])
          if (person.name.isNotEmpty) person.id: person.name,
      },
      .city => known(.city),
      .country => known(.country),
      .make => known(.cameraMake),
      .model => known(.cameraModel),
      .lens => known(.cameraLensModel),
      .kind => {
        for (final kind in ref.watch(photoKindsProvider).valueOrNull?.keys ?? const <PhotoKind>[])
          kind.name: kind.title(context),
      },
      _ => const {},
    };
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final options = _options(context, ref);
    // what was chosen stays, also when no photo has it any more
    if (rule.text.isNotEmpty) {
      options.putIfAbsent(rule.text, () => rule.field == .person ? context.t.unknown : rule.text);
    }
    return DropdownButton<String>(
      value: rule.text.isEmpty ? null : rule.text,
      hint: Text(options.isEmpty ? context.t.nothing_here_yet : context.t.choose),
      isExpanded: true,
      items: [
        for (final MapEntry(key: id, value: name) in options.entries)
          DropdownMenuItem(
            value: id,
            child: Text(name, overflow: TextOverflow.ellipsis),
          ),
      ],
      onChanged: (id) => id == null ? null : onChanged(id),
    );
  }
}
