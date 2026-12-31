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
class ViewIntentPayload {
  final String? path;
  final String mimeType;
  final String? localAssetId;

  const ViewIntentPayload({this.path, required this.mimeType, this.localAssetId});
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

  /// These instead of those there were, the first at the top
  void setShortcuts(List<AppShortcut> shortcuts);
}
