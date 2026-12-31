part of 'drime_server.dart';

/// Who added, liked and commented what in shared albums
extension _Talk on DrimeServer {
  Future<void> _talk(HttpRequest request, String action, Map<String, dynamic> body) async {
    final id = '${body['album'] ?? ''}';
    if (action == 'activity') {
      return DrimeServer._reply(request, {'events': _events(id.isEmpty ? null : id)});
    }
    final folder =
        _Shared._folderOf(id) ?? (throw const DrimeException(404, 'This shared album is no longer available.'));
    shared.require(folder);
    int entry(Object? id) =>
        DrimeServer._entryId('$id') ?? (throw const DrimeException(404, 'This photo is no longer in the album.'));
    String? problem;
    switch (action) {
      case 'like':
        await talk.like(folder, [for (final id in body['photos'] as List) entry(id)], isOn: body['isOn'] == true);
      case 'comment':
        await talk.write(folder, entry(body['photo']), '${body['text']}');
      case 'uncomment':
        await talk.delete(folder, body['comment'] as int);
      default:
        // offline what is known is shown, with the reason
        try {
          await (body['photo'] == null
              ? talk.refresh(folder, force: body['force'] == true)
              : talk.reload(folder, entry(body['photo'])));
        } on DrimeException catch (error) {
          problem = SharedAlbums.explain(error);
        }
    }
    final album = shared.require(folder);
    return DrimeServer._reply(request, {
      'problem': problem,
      'comments': [
        for (final comment in talk.of(folder).where((comment) => !shared.hidesComment(comment.id, comment.user)))
          {
            'id': comment.id,
            'photo': DrimeServer.assetId(comment.entry),
            ..._who(album, comment.user, comment.name),
            if (!comment.isLike) 'text': comment.text,
            'at': comment.at?.toIso8601String(),
          },
      ],
    });
  }

  /// What to call somebody in an album. An empty name: nobody said.
  Map<String, Object?> _who(SharedAlbum album, int? user, String? other) {
    final me = _account!;
    final isMe = user == me.id || user == null && (other ?? '').isEmpty && album.isMine;
    final owner = album.owner;
    final person = album.people.where((person) => user != null && person.id == user).firstOrNull;
    final ownerName = owner?.name ?? owner?.email;
    return {
      'who': isMe
          ? me.name
          : person != null
          ? person.name ?? person.email
          : user != null && user == owner?.id
          ? ownerName
          : (other ?? '').isNotEmpty
          ? other
          : album.isMine
          ? ''
          : ownerName ?? '',
      'user': user == null ? null : DrimeServer.userId(user),
      'isMe': isMe,
    };
  }

  /// The photos of one or all shared albums by who added them and on which day, the newest first, at most 80. Without a
  /// note it was the owner of the album.
  List<Map<String, Object?>> _events(String? only) {
    final events = <(DateTime, Map<String, Object?>)>[];
    for (final album in shared.albums.where((album) => !album.isSynced)) {
      final id = _Shared.sharedId(album);
      if (only != null && only != id) {
        continue;
      }
      final groups = <(int?, DateTime), List<SharedPhoto>>{};
      for (final photo in album.photos) {
        if (photo.entry.createdAt?.toLocal() case final added?) {
          (groups[(photo.writer, DateTime(added.year, added.month, added.day))] ??= []).add(photo);
        }
      }
      for (final MapEntry(key: (writer, _), value: photos) in groups.entries) {
        photos.sort((a, b) => b.entry.createdAt!.compareTo(a.entry.createdAt!));
        final at = photos.first.entry.createdAt!;
        events.add((
          at,
          {
            'album': id,
            'name': album.name,
            ..._who(album, writer, photos.map((photo) => photo.writerName).nonNulls.firstOrNull),
            'at': at.toIso8601String(),
            'photos': [for (final photo in photos) DrimeServer.assetId(photo.entry.id)],
            'videos': photos.where((photo) => DrimeMedia.isVideo(photo.entry)).length,
          },
        ));
      }
    }
    events.sort((a, b) => b.$1.compareTo(a.$1));
    return [for (final (_, event) in events.take(80)) event];
  }
}
