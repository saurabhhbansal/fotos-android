import 'package:flutter/material.dart';
import 'package:immich_mobile/domain/models/whats_new.model.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';

/// The pictures `assets/whats-new.json` can name
const whatsNewIcons = <String, IconData>{
  'assistant': Icons.smart_toy_outlined,
  'backup': Icons.cloud_upload_outlined,
  'collections': Icons.collections_bookmark_outlined,
  'devices': Icons.devices_outlined,
  'edit': Icons.tune,
  'hidden': Icons.visibility_off_outlined,
  'library': Icons.photo_library_outlined,
  'people': Icons.face_outlined,
  'search': Icons.search,
  'shared': Icons.group_outlined,
  'storage': Icons.smartphone_outlined,
  'widgets': Icons.widgets_outlined,
};

class WhatsNewItems extends StatelessWidget {
  final List<WhatsNewItem> items;

  const WhatsNewItems({super.key, required this.items});

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    spacing: 16,
    children: [
      for (final item in items)
        MergeSemantics(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 16,
            children: [
              Icon(whatsNewIcons[item.icon], size: 28, color: context.primaryColor),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(item.title, style: context.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
                    Text(
                      item.text,
                      style: context.textTheme.bodyMedium?.copyWith(color: context.colorScheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
    ],
  );
}
