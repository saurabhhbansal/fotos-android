import 'dart:async';

import 'package:flutter/material.dart';
import 'package:immich_mobile/constants/enums.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/drime/app_update.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/providers/gallery_permission.provider.dart';
import 'package:immich_mobile/widgets/common/consent_page.dart';
import 'package:url_launcher/url_launcher.dart';

/// Android's question about the photos comes only after the app has said what it does with them. Who says "Not now" is not
/// asked by Android either, until they want it (`PhotoAccessCard`).
Future<DevicePermissionStatus> askForPhotos(NavigatorState navigator, GalleryPermissionNotifier permission) async {
  final status = await permission.getGalleryPermissionStatus();
  if (status.hasAccess || !navigator.mounted) {
    return status;
  }
  final isYes = await navigator.push(MaterialPageRoute<bool>(builder: (_) => const PhotosConsentPage())) ?? false;
  await Store.put(StoreKey.photosNotNow, !isYes);
  return isYes ? await permission.requestGalleryPermission() : status;
}

class PhotosConsentPage extends StatelessWidget {
  const PhotosConsentPage({super.key});

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    return ConsentPage(
      icon: Icons.photo_library_outlined,
      title: t.photos_ask_title,
      points: [
        (Icons.cloud_upload_outlined, t.photos_ask_what),
        (Icons.place_outlined, t.photos_ask_place),
        (Icons.search, t.photos_ask_search),
        (Icons.lock_outline, t.photos_ask_drime),
      ],
      yes: t.continue$,
      no: t.not_now,
      onAnswer: (isYes) => Navigator.of(context).pop(isYes),
      extra: [
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton(
            onPressed: () => unawaited(launchUrl(Uri.parse(fotosPrivacy), mode: LaunchMode.externalApplication)),
            child: Text(t.about_privacy),
          ),
        ),
      ],
    );
  }
}
