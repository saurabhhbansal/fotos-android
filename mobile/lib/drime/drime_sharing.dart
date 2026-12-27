import 'package:immich_mobile/drime/drime_api.dart';

/// Somebody with access to a shared folder. What Drime does not say about them is null.
class DrimePerson {
  final int? id;
  final String email;
  final String? name;
  final bool? isOwner;
  final bool? canEdit;

  const DrimePerson({required this.id, required this.email, this.name, this.isOwner, this.canEdit});

  static bool? may(Object? permissions, List<String> names) {
    if (permissions is! Map) {
      return null;
    }
    for (final name in names) {
      if (permissions[name] case final bool allowed) {
        return allowed;
      }
    }
    return null;
  }

  static List<DrimePerson>? list(Object? json) => json is! List
      ? null
      : [
          for (final user in json.whereType<Map>())
            DrimePerson(
              id: int.tryParse('${user['id']}'),
              email: user['email'] is String ? user['email'] as String : '',
              name: switch (user['display_name'] ?? user['name']) {
                final String name when name.isNotEmpty => name,
                _ => null,
              },
              isOwner: user['owns_entry'] is bool ? user['owns_entry'] as bool : null,
              canEdit: may(user['entry_permissions'], const ['edit', 'files.update', 'files.create']),
            ),
        ];
}

/// A folder with what Drime says about its sharing. `canAdd`: may this account add files; null: Drime did not say
typedef DrimeSharedFolder = ({DrimeEntry entry, List<DrimePerson>? people, bool? canAdd});

/// A public link: whoever has the address can open it in a browser.
class DrimeLink {
  final String hash;
  final bool? download;
  final DateTime? expires;
  final bool? isLocked;

  const DrimeLink({required this.hash, this.download, this.expires, this.isLocked});

  String? get url => hash.isEmpty || hash.contains('/') ? null : 'https://dri.me/$hash';

  static DrimeLink? of(Object? json) => json is! Map || json['hash'] is! String || json['hash'] == ''
      ? null
      : DrimeLink(
          hash: json['hash'] as String,
          download: json['allow_download'] is bool ? json['allow_download'] as bool : null,
          expires: DateTime.tryParse('${json['expires_at'] ?? ''}')?.toUtc(),
          isLocked: json['password'] is String ? json['password'] != '' : null,
        );

  Map<String, Object?> toJson() => {
    'hash': hash,
    'allow_download': download,
    'expires_at': expires?.toIso8601String(),
    'locked': isLocked,
  };

  static DrimeLink? fromJson(Object? json) => switch (of(json)) {
    null => null,
    final link => DrimeLink(
      hash: link.hash,
      download: link.download,
      expires: link.expires,
      isLocked: (json! as Map)['locked'] as bool?,
    ),
  };
}

/// Drime's sharing, the same calls as the iPhone app (`DrimeSharing.swift`). What changes who has access is never sent
/// twice after an unclear failure: Drime sends mail for it.
extension DrimeSharing on DrimeApi {
  static List<String> _rights(bool canEdit) =>
      canEdit ? const ['view', 'edit', 'download'] : const ['view', 'download'];

  Future<List<DrimePerson>> _access(int folder, String action, String method, Map<String, Object?> body) async {
    final reply = await json(method, 'file-entries/$folder/$action', body: body, retries: 0);
    final people = DrimePerson.list(reply['users']);
    if ((reply['status'] ?? 'success') != 'success' || people == null) {
      throw const DrimeException.unexpected();
    }
    return people;
  }

  /// Shares a folder with one person, whom Drime tells. Only after the person using the app confirmed the address.
  Future<List<DrimePerson>> share(int folder, String email, {required bool canEdit}) =>
      _access(folder, 'share', 'POST', {
        'emails': [email],
        'permissions': _rights(canEdit),
      });

  Future<List<DrimePerson>> changePermission(int folder, int user, {required bool canEdit}) =>
      _access(folder, 'change-permissions', 'PUT', {'userId': user, 'permissions': _rights(canEdit)});

  Future<List<DrimePerson>> unshare(int folder, int user) => _access(folder, 'unshare', 'POST', {'userId': user});

  /// Gives up the own access to somebody else's folder.
  Future<void> leaveShare(int folder) async {
    final reply = await json('POST', 'file-entries/$folder/unshare', body: const {'userId': 'me'}, retries: 0);
    if (reply['status'] != 'success') {
      throw const DrimeException.unexpected();
    }
  }

  static DrimeSharedFolder _folder(Map<String, dynamic> json) => (
    entry: DrimeEntry.fromJson(json),
    people: DrimePerson.list(json['users']),
    canAdd: DrimePerson.may(json['permissions'], const ['files.create', 'files.update', 'edit']),
  );

  /// Folders other people share with this account
  Future<List<DrimeSharedFolder>> foldersSharedWithMe() async {
    final found = <int, DrimeSharedFolder>{};
    for (var page = 1; page <= 10; page++) {
      final reply = await json(
        'GET',
        'drive/file-entries',
        query: {'workspaceId': '0', 'sharedOnly': 'true', 'type': 'folder', 'perPage': '200', 'page': '$page'},
      );
      final data = reply['data'];
      if (data is! List) {
        throw const DrimeException.unexpected();
      }
      for (final json in data.whereType<Map<String, dynamic>>()) {
        final folder = _folder(json);
        if (folder.entry.isFolder) {
          found[folder.entry.id] = folder;
        }
      }
      if (data.isEmpty || page >= (int.tryParse('${reply['last_page']}') ?? 1)) {
        break;
      }
    }
    return found.values.toList()..sort((a, b) => a.entry.id.compareTo(b.entry.id));
  }

  Future<DrimeSharedFolder> sharedFolder(int id) async =>
      switch ((await json('GET', 'file-entries/$id/model'))['fileEntry']) {
        final Map<String, dynamic> json => _folder(json),
        _ => throw const DrimeException.unexpected(),
      };

  /// Copies made by Drime in another folder; the originals stay where they are.
  Future<List<DrimeEntry>> duplicate(List<int> ids, int folder) async {
    for (final wait in const [2, 8, 20, 0]) {
      try {
        final reply = await json(
          'POST',
          'file-entries/duplicate',
          query: const {'workspaceId': '0'},
          body: {'entryIds': ids, 'destinationId': folder},
          retries: 0,
          timeout: const Duration(minutes: 4),
        );
        final entries = reply['entries'];
        if ((reply['status'] ?? 'success') != 'success' || entries is! List) {
          throw const DrimeException.unexpected();
        }
        return [for (final entry in entries.whereType<Map<String, dynamic>>()) DrimeEntry.fromJson(entry)];
      } on DrimeException catch (error) {
        // refused before anything was copied: safe to ask again
        if (error.status != 429 || wait == 0) {
          rethrow;
        }
        await Future<void>.delayed(Duration(seconds: wait));
      }
    }
    throw const DrimeException(429, 'Drime is busy. Please try again shortly.');
  }

  Future<void> rename(int id, String name) async {
    final reply = await json('PUT', 'file-entries/$id', body: {'name': name});
    if ((reply['status'] ?? 'success') != 'success') {
      throw const DrimeException.unexpected();
    }
  }

  // Links

  Future<DrimeLink?> link(int entry) async {
    try {
      return DrimeLink.of((await json('GET', 'file-entries/$entry/shareable-link'))['link']);
    } on DrimeException catch (error) {
      if (error.status == 404) {
        return null;
      }
      rethrow;
    }
  }

  /// Makes the public link, or changes the one there is (its address stays). Drime takes other names for a change, and
  /// sets everything anew with it.
  Future<DrimeLink> setLink(
    int entry, {
    required bool exists,
    required String? password,
    required DateTime? expires,
    required bool download,
  }) async {
    final until = expires?.toUtc().toIso8601String();
    final reply = await json(
      exists ? 'PUT' : 'POST',
      'file-entries/$entry/shareable-link',
      body: exists
          ? {'password': password, 'expiresAt': until, 'allowDownload': download, 'allowEdit': false}
          : {'password': password, 'expires_at': until, 'allow_download': download, 'allow_edit': false},
      retries: 0,
    );
    final link = DrimeLink.of(reply['link']) ?? (throw const DrimeException.unexpected());
    return DrimeLink(
      hash: link.hash,
      download: download,
      expires: expires?.toUtc(),
      isLocked: password?.isNotEmpty ?? false,
    );
  }

  Future<void> removeLink(int entry) async {
    try {
      await json('DELETE', 'file-entries/$entry/shareable-link');
    } on DrimeException catch (error) {
      if (error.status != 404) {
        rethrow;
      }
    }
  }
}
