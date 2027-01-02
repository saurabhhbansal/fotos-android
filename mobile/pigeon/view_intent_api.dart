import 'package:pigeon/pigeon.dart';

@ConfigurePigeon(
  PigeonOptions(
    dartOut: 'lib/platform/view_intent_api.g.dart',
    kotlinOut: 'android/app/src/main/kotlin/app/alextran/immich/viewintent/ViewIntent.g.kt',
    kotlinOptions: KotlinOptions(package: 'app.alextran.immich.viewintent'),
    dartOptions: DartOptions(),
    dartPackageName: 'immich_mobile',
  ),
)
/// Without [path] and [localAssetId] the file can't be read
class ViewIntentPayload {
  final String? path;
  final String mimeType;
  final String? localAssetId;

  /// Where the other app showed the file from
  final String? uri;

  /// The file's name there, if the other app says it
  final String? name;

  const ViewIntentPayload({this.path, required this.mimeType, this.localAssetId, this.uri, this.name});
}

/// An entry of the menu that a long press on the app's icon opens
class AppShortcut {
  const AppShortcut({required this.id, required this.label, required this.link, required this.isSearch});

  final String id;
  final String label;

  /// A `fotos://` address
  final String link;

  /// Has the picture of a search instead of an album
  final bool isSearch;
}

@HostApi()
abstract class ViewIntentHostApi {
  @async
  ViewIntentPayload? consumeViewIntent();

  /// The file at [uri] as a copy in the app's cache, for one the app does not know. null: it can't be read.
  @async
  String? copyViewedFile(String uri, String mimeType);

  /// These instead of those there were, the first at the top
  void setShortcuts(List<AppShortcut> shortcuts);
}
