import 'package:flutter/material.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/presentation/widgets/images/thumbnail.widget.dart';

/// One of a row of small pictures with a name below. [icon] stands in while there is no picture.
class CoverTile extends StatelessWidget {
  final String title;
  final BaseAsset? cover;
  final IconData icon;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  const CoverTile({
    super.key,
    required this.title,
    required this.cover,
    required this.icon,
    required this.onTap,
    this.onLongPress,
  });

  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onTap: onTap,
    onLongPress: onLongPress,
    child: Padding(
      padding: const EdgeInsets.only(right: 10),
      child: SizedBox(
        width: 96,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius: const BorderRadius.all(Radius.circular(16)),
              child: SizedBox.square(
                dimension: 96,
                child: switch (cover) {
                  final cover? => Thumbnail.fromAsset(asset: cover, size: const Size.square(288)),
                  null => ColoredBox(color: context.colorScheme.surfaceContainerHighest, child: Icon(icon)),
                },
              ),
            ),
            const SizedBox(height: 6),
            Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: context.textTheme.labelLarge),
          ],
        ),
      ),
    ),
  );
}
