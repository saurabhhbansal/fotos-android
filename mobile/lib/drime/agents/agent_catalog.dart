import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:immich_mobile/drime/agents/agent_format.dart';

/// What the person lets assistants see and do
class AgentSharing {
  final bool changes;
  final bool people;
  final bool locations;
  final bool originals;

  /// How many of the newest photos get a small picture in Drime
  final int pictures;

  const AgentSharing({
    this.changes = false,
    this.people = false,
    this.locations = false,
    this.originals = false,
    this.pictures = 0,
  });

  factory AgentSharing.fromJson(Map<String, dynamic> json) => AgentSharing(
    changes: json['changes'] == true,
    people: json['people'] == true,
    locations: json['locations'] == true,
    originals: json['originals'] == true,
    pictures: json['pictures'] as int? ?? 0,
  );

  Map<String, Object?> toJson() => {
    'changes': changes,
    'people': people,
    'locations': locations,
    'originals': originals,
    'pictures': pictures,
  };

  /// Something was shared before that is not any more
  bool isLessThan(AgentSharing before) =>
      before.changes && !changes ||
      before.people && !people ||
      before.locations && !locations ||
      before.originals && !originals ||
      before.pictures > pictures;
}

typedef AgentStored = ({String hash, String name, int bytes, String mime});

/// One item as the app knows it, hidden and deleted ones left out
class AgentRow {
  final String id;
  final bool isVideo;
  final DateTime taken;
  final Duration offset;
  final int width;
  final int height;
  final Duration? duration;
  final bool isLive;
  final bool isFavorite;

  /// The original is on this phone too
  final bool isOnPhone;
  final String name;
  final int size;

  /// What makes two files the same
  final String? content;
  final String caption;
  final double? latitude;
  final double? longitude;
  final List<String> kinds;
  final List<String> labels;
  final String text;

  /// The file in Drime, and the motion of a Live Photo. null: it is only on this phone, not backed up yet.
  final AgentStored? original;
  final AgentStored? motion;

  /// The photo with its edit, as Drime has it
  final AgentStored? edited;

  /// Edited in a way Drime does not have yet: only the original can be had
  final bool isStale;

  /// Of what the photo looks like: another one after an edit, so that its small picture is made again. In the picture's
  /// name; "1" is the photo as it came.
  final String version;

  const AgentRow({
    required this.id,
    required this.isVideo,
    required this.taken,
    required this.offset,
    required this.name,
    required this.size,
    this.original,
    this.width = 0,
    this.height = 0,
    this.duration,
    this.isLive = false,
    this.isFavorite = false,
    this.isOnPhone = false,
    this.content,
    this.caption = '',
    this.latitude,
    this.longitude,
    this.kinds = const [],
    this.labels = const [],
    this.text = '',
    this.motion,
    this.edited,
    this.isStale = false,
    this.version = '1',
  });

  bool get isBackedUp => original != null;
}

typedef AgentGroup = ({String id, String name, Set<String> items});

/// How well the photos of a person hang together, in the words of the contract (`agent-fits`)
typedef AgentFit = Map<String, Object?>;

/// The library as assistants see it: what is not shared is not in it at all (`AgentCatalog.swift`, `AgentExport.swift`).
class AgentCatalog {
  final AgentSharing sharing;

  /// Oldest first
  final List<AgentRow> rows;
  final List<AgentGroup> albums;
  final List<AgentGroup> people;
  final Map<String, AgentFit> fits;

  /// item → faces that belong to nobody in [people]
  final Map<String, int> unknown;
  final List<Map<String, Object?>> duplicates;
  final ({int used, int total})? usage;

  AgentCatalog._(
    this.sharing,
    this.rows,
    this.albums,
    this.people,
    this.fits,
    this.unknown,
    this.duplicates,
    this.usage,
  );

  factory AgentCatalog({
    required AgentSharing sharing,
    required Iterable<AgentRow> rows,
    Iterable<AgentGroup> albums = const [],
    Iterable<AgentGroup> people = const [],
    Map<String, AgentFit> fits = const {},
    Map<String, int> unknown = const {},
    double? Function(String a, String b)? likeness,
    ({int used, int total})? usage,
  }) {
    final sorted = rows.toList()
      ..sort((a, b) {
        final order = a.taken.compareTo(b.taken);
        return order != 0 ? order : a.id.compareTo(b.id);
      });
    final visible = {for (final row in sorted) row.id};
    List<AgentGroup> seen(Iterable<AgentGroup> groups) => [
      for (final group in groups)
        (id: group.id, name: AgentText.name(group.name), items: group.items.intersection(visible)),
    ]..sort((a, b) => a.id.compareTo(b.id));
    final shownAlbums = seen(albums);
    final shownPeople = sharing.people
        ? seen(people).where((person) => person.items.isNotEmpty).toList()
        : <AgentGroup>[];
    final who = {for (final person in shownPeople) person.id};
    return AgentCatalog._(
      sharing,
      sorted,
      shownAlbums,
      shownPeople,
      {
        for (final MapEntry(:key, :value) in fits.entries)
          if (who.contains(key)) key: value,
      },
      sharing.people ? unknown : const {},
      AgentDuplicates.groups(sorted, shownAlbums, likeness),
      usage,
    );
  }

  late final Map<String, List<String>> _albumsOf = _memberships(albums);
  late final Map<String, List<String>> _peopleOf = _memberships(people);

  static Map<String, List<String>> _memberships(List<AgentGroup> groups) {
    final found = <String, List<String>>{};
    for (final group in groups) {
      for (final item in group.items) {
        (found[item] ??= []).add(group.id);
      }
    }
    return found;
  }

  static String _time(AgentRow row) => AgentText.time(row.taken, row.offset);

  Map<String, Object?> _item(AgentRow row) => {
    'id': row.id,
    'type': row.isVideo ? 'video' : 'photo',
    'taken': _time(row),
    'name': row.name,
    'size': row.size,
    if (row.width > 0) 'w': row.width,
    if (row.height > 0) 'h': row.height,
    if (row.isVideo && row.duration != null) 'dur': row.duration!.inMilliseconds / 1000,
    if (row.isLive) 'live': true,
    if (row.isFavorite) 'fav': true,
    if (row.caption.isNotEmpty) 'cap': AgentText.start(row.caption, AgentFormat.maxCaption),
    if (row.labels.isNotEmpty) 'labels': row.labels.take(8).toList(),
    if (row.kinds.isNotEmpty) 'tags': row.kinds,
    'albums': ?_albumsOf[row.id],
    'people': ?_peopleOf[row.id],
    // "drime" would mean that it can't be in an album
    'where': row.isOnPhone ? 'phone' : 'freed',
    'backed_up': row.isBackedUp,
    if (sharing.locations && row.latitude != null && row.longitude != null) ...{
      'lat': row.latitude,
      'lon': row.longitude,
    },
    'unknown_faces': ?unknown[row.id],
  };

  Map<String, Object?> _files(AgentRow row, AgentStored original) {
    Map<String, Object?> file(AgentStored stored) => {
      'hash': stored.hash,
      'name': stored.name,
      'bytes': stored.bytes,
      'mime': stored.mime,
    };
    return {
      'original': file(original),
      if (row.motion case final motion?) 'live': file(motion),
      if (row.edited case final edited?) 'current': file(edited),
      if (row.isStale) 'stale': true,
    };
  }

  /// The parts of the library: a year, or 1500 items of it
  late final List<({String key, List<AgentRow> rows})> slices = () {
    final out = <({String key, List<AgentRow> rows})>[];
    // by the year as it is written, which is that of the place
    final years = <String, List<AgentRow>>{};
    for (final row in rows) {
      (years[_time(row).substring(0, 4)] ??= []).add(row);
    }
    for (final year in years.keys.toList()..sort()) {
      final all = years[year]!;
      for (var from = 0, part = 1; from < all.length; from += AgentFormat.itemsPerShard, part++) {
        out.add((
          key: part == 1 ? year : '$year.$part',
          rows: all.sublist(from, min(all.length, from + AgentFormat.itemsPerShard)),
        ));
      }
    }
    return out;
  }();

  /// `pictures`: item → hash of its small picture in Drime
  Map<String, AgentDraft> shard(({String key, List<AgentRow> rows}) slice, Map<String, String> pictures) {
    final texts = {
      for (final row in slice.rows)
        if (row.text.trim() case final text when text.isNotEmpty) row.id: AgentText.start(text, AgentFormat.maxText),
    };
    final shown = {for (final row in slice.rows) row.id: ?pictures[row.id]};
    return {
      'items': AgentDraft('items', slice.key, {'items': slice.rows.map(_item).toList()}),
      if (texts.isNotEmpty) 'text': AgentDraft('text', slice.key, {'text': texts}),
      if (shown.isNotEmpty) 'pictures': AgentDraft('pictures', slice.key, {'pictures': shown}),
      if (sharing.originals)
        'files': AgentDraft('files', slice.key, {
          'files': {
            for (final row in slice.rows)
              if (row.original case final original?) row.id: _files(row, original),
          },
        }),
    };
  }

  AgentDraft? duplicateDraft() {
    if (duplicates.isEmpty) {
      return null;
    }
    final keys = {
      for (final slice in slices)
        for (final row in slice.rows) row.id: slice.key,
    };
    return AgentDraft('duplicates', null, {
      'groups': [
        for (final group in duplicates)
          {
            ...group,
            'in': {for (final id in group['items']! as List) ?keys[id]}.toList()..sort(),
          },
      ],
    });
  }

  /// Several people in a file, so that a change touches few of them
  List<({String key, AgentDraft draft, List<String> people})> fitDrafts({int rows = 2000}) {
    final out = <({String key, AgentDraft draft, List<String> people})>[];
    var part = <String, AgentFit>{};
    var count = 0;
    void close() {
      if (part.isNotEmpty) {
        final key = '${out.length + 1}';
        out.add((key: key, draft: AgentDraft('fits', key, {'people': part}), people: part.keys.toList()));
        part = {};
        count = 0;
      }
    }

    for (final id in fits.keys.toList()..sort()) {
      final fit = fits[id]!;
      final size = (fit['inside']! as List).length + (fit['missing']! as List).length;
      if (count > 0 && count + size > rows) {
        close();
      }
      part[id] = fit;
      count += size;
    }
    close();
    return out;
  }

  /// Everything of the index that does not depend on stored files
  Map<String, Object?> index({required int generation, required DateTime now, required String app}) {
    List<String> shardsOf(Set<String> items) => [
      for (final slice in slices)
        if (slice.rows.any((row) => items.contains(row.id))) slice.key,
    ];
    final large = [
      for (final slice in slices)
        for (final row in slice.rows) (id: row.id, bytes: row.size, shard: slice.key),
    ]..sort((a, b) => a.bytes != b.bytes ? b.bytes.compareTo(a.bytes) : b.id.compareTo(a.id));
    return {
      'format': 'homeroll-agent-index',
      'version': AgentFormat.version,
      'generation': generation,
      'written': AgentText.time(now),
      'app': app,
      'allow_changes': sharing.changes,
      'shares_people': sharing.people,
      'shares_locations': sharing.locations,
      'shares_pictures': sharing.pictures > 0,
      'shares_originals': sharing.originals,
      'totals': _totals(),
      'shards': <Object?>[],
      'duplicate_groups': duplicates.length,
      'extra_copies_bytes': [
        for (final group in duplicates)
          if (group['kind'] == 'identical') group['bytes']! as int,
      ].fold<int>(0, (sum, bytes) => sum + bytes),
      'albums': [
        for (final album in albums)
          {'id': album.id, 'name': album.name, 'count': album.items.length, 'in': shardsOf(album.items)},
      ],
      'people': [
        for (final person in people)
          <String, Object?>{
            'id': person.id,
            'name': person.name,
            'photos': person.items.length,
            'in': shardsOf(person.items),
          },
      ],
      'largest': [
        for (final (:id, :bytes, :shard) in large.take(50)) {'id': id, 'bytes': bytes, 'shard': shard},
      ],
      if (usage case final usage?)
        'storage': {'drime_used': usage.used, 'drime_available': max(0, usage.total - usage.used)},
    };
  }

  Map<String, Object?> _totals() {
    Map<String, int> part(bool Function(AgentRow row) which) => {
      'items': rows.where(which).length,
      'bytes': rows.where(which).fold<int>(0, (sum, row) => sum + row.size),
    };
    final years = <String, int>{};
    for (final row in rows) {
      years.update(_time(row).substring(0, 4), (count) => count + 1, ifAbsent: () => 1);
    }
    return {
      'items': rows.length,
      'photos': rows.where((row) => !row.isVideo).length,
      'videos': rows.where((row) => row.isVideo).length,
      'live_photos': rows.where((row) => row.isLive).length,
      'favorites': rows.where((row) => row.isFavorite).length,
      'backed_up': rows.where((row) => row.isBackedUp).length,
      if (rows.isNotEmpty) ...{'oldest': _time(rows.first), 'newest': _time(rows.last)},
      'per_year': years,
      'phone': part((row) => row.isOnPhone),
      'freed': part((row) => !row.isOnPhone),
      'drime': const {'items': 0, 'bytes': 0},
      'photo': part((row) => !row.isVideo),
      'video': part((row) => row.isVideo),
      'screenshot': part((row) => row.kinds.contains('screenshot')),
      'in_drime': part((_) => true),
      'can_be_freed': part((row) => row.isOnPhone && row.isBackedUp),
    };
  }

  /// The same for two indexes that say the same: time, number and free space alone are no reason to write
  static String fingerprint(Map<String, Object?> index) => sha256
      .convert(
        utf8.encode(
          jsonEncode({...index}..removeWhere((key, _) => const {'generation', 'written', 'storage'}.contains(key))),
        ),
      )
      .toString();
}

/// One file still to be stored, named by its content
class AgentDraft {
  final String name;
  final List<int> json;

  const AgentDraft._(this.name, this.json);

  factory AgentDraft(String kind, String? key, Map<String, Object?> content) {
    final json = utf8.encode(
      jsonEncode({'format': 'homeroll-agent-$kind', 'version': AgentFormat.version, ...content}),
    );
    final sum = sha256.convert(json).toString().substring(0, 12);
    return AgentDraft._(['agent', kind, 'v1', ?key, sum].join('-'), json);
  }
}

abstract final class AgentFiles {
  static const _ours = [
    'agent-index-v1',
    'agent-items-v1-',
    'agent-text-v1-',
    'agent-pictures-v1-',
    'agent-files-v1-',
    'agent-fits-v1-',
    'agent-duplicates-v1-',
    'agent-results-v1',
  ];

  /// Only names this app gives
  static bool isOurs(String name) => _ours.any(name.startsWith);

  static final _list = () {
    const clash = r'( ?\(\d+\)| ?\d{1,3})?';
    const end = '$clash(\\.json)?$clash\\.deflate';
    return RegExp(
      '^(agent-index-v1$end|agent-results-v1$clash\\.json|'
      'agent-(items|text|pictures|files|fits)-v1-[0-9.]+-[0-9a-f]{12}$end|agent-duplicates-v1-[0-9a-f]{12}$end)\$',
    );
  }();

  /// A list of this export by its whole name, also with the number Drime adds. Only these are ever deleted for good.
  static bool isList(String name) => _list.hasMatch(name);

  static String pictureName(String item, String version) => '$item.$version.bin';

  /// Which small pictures are there, which are missing and which have to go. Wanted are those of the newest [limit]; ones
  /// that slipped a little out of that range stay, so that a new photo does not throw out an old picture every time.
  static ({Map<String, int> keep, List<String> missing, List<int> stale}) pictures(
    Map<String, String> versions,
    int limit,
    List<({int id, String name})> there,
  ) {
    final items = versions.keys.toList();
    final wanted = {for (final id in items.reversed.take(limit + limit ~/ 4)) pictureName(id, versions[id]!): id};
    final keep = <String, int>{};
    final stale = <int>[];
    for (final entry in there.toList()..sort((a, b) => b.id.compareTo(a.id))) {
      final item = wanted[entry.name];
      if (item != null && !keep.containsKey(item)) {
        keep[item] = entry.id;
      } else {
        stale.add(entry.id);
      }
    }
    return (
      keep: keep,
      missing: [
        for (final id in items.reversed.take(limit))
          if (!keep.containsKey(id)) id,
      ],
      stale: stale,
    );
  }
}

/// The same files, and pictures of the same moment that look nearly the same. Only suggestions (`AgentDuplicates.swift`).
abstract final class AgentDuplicates {
  static const _window = Duration(seconds: 120);
  static const _neighbours = 12;
  static const _alike = 0.985;

  static List<Map<String, Object?>> groups(
    List<AgentRow> rows,
    List<AgentGroup> albums,
    double? Function(String a, String b)? likeness,
  ) {
    int albumsOf(AgentRow row) => albums.where((album) => album.items.contains(row.id)).length;
    final rules = <(String, num Function(AgentRow row))>[
      ('is a favourite', (row) => row.isFavorite ? 1 : 0),
      ('has a caption', (row) => row.caption.isEmpty ? 0 : 1),
      ('is in more albums', albumsOf),
      ('has the higher resolution', (row) => row.width * row.height),
      ('is a Live Photo', (row) => row.isLive ? 1 : 0),
      ('is on the phone', (row) => row.isOnPhone ? 1 : 0),
      ('is the larger file', (row) => row.size),
    ];
    Map<String, Object?> group(String kind, List<AgentRow> members) {
      var left = members;
      String? reason;
      for (final (name, value) in rules) {
        if (left.length > 1) {
          final best = left.map(value).reduce(max);
          final top = left.where((row) => value(row) == best).toList();
          if (top.length < left.length) {
            reason ??= name;
            left = top;
          }
        }
      }
      // rows are sorted by time
      final keep = left.first;
      return {
        'kind': kind,
        'keep': keep.id,
        'reason': reason ?? 'was taken first',
        'items': [for (final row in members) row.id]..sort(),
        'bytes': members.fold<int>(0, (sum, row) => sum + (row == keep ? 0 : row.size)),
      };
    }

    final out = <Map<String, Object?>>[];
    final same = <String, List<AgentRow>>{};
    for (final row in rows) {
      if (row.content case final content?) {
        (same[content] ??= []).add(row);
      }
    }
    final others = <String>{};
    for (final content in same.keys.toList()..sort()) {
      final members = same[content]!;
      if (members.length > 1) {
        final found = group('identical', members);
        out.add(found);
        others.addAll((found['items']! as List).cast<String>().where((id) => id != found['keep']));
      }
    }
    if (likeness == null) {
      return out;
    }

    final photos = rows.where((row) => !row.isVideo && !others.contains(row.id)).toList();
    final parent = <int, int>{};
    int root(int of) {
      var at = of;
      while (parent[at] != null && parent[at] != at) {
        at = parent[at]!;
      }
      return at;
    }

    for (var a = 0; a < photos.length; a++) {
      for (var b = a + 1; b < min(photos.length, a + 1 + _neighbours); b++) {
        if (photos[b].taken.difference(photos[a].taken) > _window) {
          break;
        }
        if ((likeness(photos[a].id, photos[b].id) ?? 0) >= _alike) {
          final (x, y) = (root(a), root(b));
          parent[x] = x;
          parent[y] = x;
        }
      }
    }
    final sets = <int, List<AgentRow>>{};
    for (final at in parent.keys.toList()..sort()) {
      (sets[root(at)] ??= []).add(photos[at]);
    }
    for (final members in sets.values) {
      if (members.length > 1) {
        out.add(group('similar', members));
      }
    }
    return out;
  }
}
