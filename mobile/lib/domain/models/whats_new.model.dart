/// One version in the short list of what is new, in words for everyone: `assets/whats-new.json`, the newest version
/// first. Every version that is released gets an entry (test/drime/whats_new_test.dart looks after it); the full list is
/// in the release's notes. Who has a finished version sees finished versions, each with everything since the one before.
class WhatsNew {
  final String version;
  final String name;
  final List<WhatsNewItem> items;

  const WhatsNew({required this.version, required this.name, required this.items});

  factory WhatsNew.fromJson(Map<String, dynamic> json) => WhatsNew(
    version: json['version'] as String,
    name: json['name'] as String,
    items: [for (final item in json['items'] as List) WhatsNewItem.fromJson(item as Map<String, dynamic>)],
  );

  bool get isBeta => version.contains('-beta.');
}

class WhatsNewItem {
  /// Which of the pictures the app knows
  final String icon;
  final String title;
  final String text;

  const WhatsNewItem({required this.icon, required this.title, required this.text});

  factory WhatsNewItem.fromJson(Map<String, dynamic> json) =>
      WhatsNewItem(icon: json['icon'] as String, title: json['title'] as String, text: json['text'] as String);
}
