import 'package:flutter/material.dart';
import 'package:immich_mobile/generated/translations.g.dart';

class PersonOptionSheet extends StatelessWidget {
  const PersonOptionSheet({
    super.key,
    this.onEditName,
    this.onEditBirthday,
    this.onReview,
    this.onFavorite,
    this.onMerge,
    this.onHide,
    this.onQuiet,
    this.isQuiet = false,
    this.isFavorite = false,
    this.birthdayExists = false,
  });

  final VoidCallback? onEditName;
  final VoidCallback? onEditBirthday;
  final VoidCallback? onReview;
  final VoidCallback? onFavorite;
  final VoidCallback? onMerge;
  final VoidCallback? onHide;
  final VoidCallback? onQuiet;

  /// Doesn't come up in memories and Featured Photos
  final bool isQuiet;
  final bool isFavorite;
  final bool birthdayExists;

  @override
  Widget build(BuildContext context) {
    final TextStyle textStyle = Theme.of(context).textTheme.bodyLarge!.copyWith(fontWeight: FontWeight.w600);

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 24.0),
        child: ListView(
          shrinkWrap: true,
          children: [
            ListTile(
              leading: const Icon(Icons.edit),
              title: Text(context.t.edit_name, style: textStyle),
              onTap: onEditName,
            ),
            ListTile(
              leading: const Icon(Icons.cake),
              title: Text(birthdayExists ? context.t.edit_birthday : context.t.add_birthday, style: textStyle),
              onTap: onEditBirthday,
            ),
            ListTile(
              leading: Icon(isFavorite ? Icons.favorite_rounded : Icons.favorite_border_rounded),
              title: Text(isFavorite ? context.t.unfavorite : context.t.favorite, style: textStyle),
              onTap: onFavorite,
            ),
            ListTile(
              leading: const Icon(Icons.person_search_outlined),
              title: Text(context.t.review_more_photos, style: textStyle),
              onTap: onReview,
            ),
            ListTile(
              leading: const Icon(Icons.merge),
              title: Text(context.t.merge_person, style: textStyle),
              onTap: onMerge,
            ),
            ListTile(
              leading: Icon(isQuiet ? Icons.person_outline : Icons.person_off_outlined),
              title: Text(isQuiet ? context.t.feature_person_again : context.t.dont_feature_person, style: textStyle),
              subtitle: isQuiet ? null : Text(context.t.dont_feature_person_hint),
              onTap: onQuiet,
            ),
            ListTile(
              leading: const Icon(Icons.visibility_off_outlined),
              title: Text(context.t.hide_person, style: textStyle),
              subtitle: Text(context.t.hide_person_hint),
              onTap: onHide,
            ),
          ],
        ),
      ),
    );
  }
}
