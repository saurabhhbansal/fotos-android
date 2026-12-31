/// The lists of the Library page that somebody can put in another order
enum LibraryList { sections, cards, mediaTypes, utilities }

enum LibrarySection { pinned, cards, recentDays, mediaTypes, utilities, devices, folders }

enum LibraryCard { people, places, onThisDevice, memories, featured, trips }

/// How somebody arranged the Library page (`Pinned.swift` and `SectionOrder.swift` of the iPhone app)
class LibraryArrangement {
  /// Favorites, the locked folder, duplicates and the trash have their buttons at the top.
  static const pinnedAtFirst = ['recentlySaved', 'videos', 'screenshots'];

  final Map<LibraryList, List<String>> orders;

  /// Kinds of photos by their name, cards as `s.<name>`, albums as `a.<id>`
  final List<String> pinned;

  /// Sections of which only the title shows
  final Set<String> folded;

  /// How often each album was opened
  final Map<String, int> opened;

  const LibraryArrangement({
    this.orders = const {},
    this.pinned = pinnedAtFirst,
    this.folded = const {},
    this.opened = const {},
  });

  factory LibraryArrangement.fromJson(Map<String, dynamic> json) {
    final orders = json['orders'] as Map? ?? const {};
    return LibraryArrangement(
      orders: {
        for (final list in LibraryList.values)
          if (orders[list.name] case final List names) list: names.cast<String>(),
      },
      pinned: (json['pinned'] as List?)?.cast<String>() ?? pinnedAtFirst,
      folded: {...(json['folded'] as List? ?? const []).cast<String>()},
      opened: (json['opened'] as Map? ?? const {}).cast<String, int>(),
    );
  }

  Map<String, dynamic> toJson() => {
    'orders': {for (final MapEntry(:key, :value) in orders.entries) key.name: value},
    'pinned': pinned,
    'folded': folded.toList(),
    'opened': opened,
  };

  LibraryArrangement copyWith({
    Map<LibraryList, List<String>>? orders,
    List<String>? pinned,
    Set<String>? folded,
    Map<String, int>? opened,
  }) => LibraryArrangement(
    orders: orders ?? this.orders,
    pinned: pinned ?? this.pinned,
    folded: folded ?? this.folded,
    opened: opened ?? this.opened,
  );

  /// Those of [known] in the order that somebody gave them
  List<T> inOrder<T extends Enum>(LibraryList list, Iterable<T> known) {
    final names = {for (final value in known) value.name: value};
    return [for (final name in all(orders[list] ?? const [], names.keys.toList())) names[name]!];
  }

  /// The saved order. What an update adds goes after its neighbour of the first order, not to the end; names that this
  /// version doesn't know, and doubles, are left out.
  static List<String> all(List<String> saved, List<String> known) {
    final order = saved.where(known.contains).toSet().toList();
    for (final (index, name) in known.indexed) {
      if (order.contains(name)) {
        continue;
      }
      final neighbour = index == 0 ? -1 : order.indexOf(known[index - 1]);
      order.insert(neighbour < 0 ? order.length : neighbour + 1, name);
    }
    return order;
  }

  /// Only some of the list are there to be moved (those with something in them): the others keep their places.
  static List<String> merge(List<String> all, List<String> shown) {
    final next = shown.iterator;
    return [for (final name in all) shown.contains(name) && next.moveNext() ? next.current : name];
  }
}
