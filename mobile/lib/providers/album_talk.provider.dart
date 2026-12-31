import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/album/album.model.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/drime/shared_albums.dart';

/// Who did something in a shared album. An empty name: nobody said.
typedef AlbumMate = ({String? id, String name, bool isMe});

AlbumMate _mate(Map json) =>
    (id: json['user'] as String?, name: json['who'] as String? ?? '', isMe: json['isMe'] == true);

/// A like ([text] is null) or a comment on one photo of a shared album
typedef AlbumComment = ({int id, String photo, AlbumMate who, String? text, DateTime? at});

/// What one person added to a shared album on one day, the newest first
typedef AlbumEvent = ({String album, String albumName, AlbumMate who, DateTime at, List<String> photos, int videos});

/// What somebody liked on one day, or one comment
typedef AlbumUpdate = ({AlbumMate who, DateTime at, List<String> photos, String? text});

/// The comments as the lines of "Activity" show them, the newest first: likes of one person and day are one line.
List<AlbumUpdate> albumUpdates(List<AlbumComment> comments) {
  final updates = <AlbumUpdate>[];
  final likes = <(String, DateTime), List<AlbumComment>>{};
  for (final comment in comments) {
    final at = comment.at?.toLocal();
    if (at == null) {
      continue;
    }
    if (comment.text case final text?) {
      updates.add((who: comment.who, at: at, photos: [comment.photo], text: text));
    } else {
      (likes[(comment.who.id ?? comment.who.name, DateTime(at.year, at.month, at.day))] ??= []).add(comment);
    }
  }
  for (final list in likes.values) {
    list.sort((a, b) => a.at == b.at ? b.id.compareTo(a.id) : b.at!.compareTo(a.at!));
    updates.add((
      who: list.first.who,
      at: list.first.at!.toLocal(),
      photos: {for (final like in list) like.photo}.toList(),
      text: null,
    ));
  }
  updates.sort((a, b) => b.at.compareTo(a.at));
  return updates.take(200).toList();
}

extension AlbumComments on List<AlbumComment> {
  Iterable<AlbumComment> on(Iterable<String> photos) => where((comment) => photos.contains(comment.photo));

  /// Everybody likes once.
  int likes(Iterable<String> photos) =>
      {for (final like in on(photos).where((comment) => comment.text == null)) like.who.id ?? like.who.name}.length;

  bool isLiked(Iterable<String> photos) => on(photos).any((comment) => comment.text == null && comment.who.isMe);

  List<AlbumComment> written(String photo) => on([photo]).where((comment) => comment.text != null).toList();
}

/// Whether photos of this album can be liked and commented on
bool canTalk(RemoteAlbum? album) =>
    album != null && SharedAlbums.isId(album.id) && album.ownerId != SharedAlbums.icloudId;

/// Likes and comments of a shared album, kept in Drime
final albumTalkProvider = AsyncNotifierProvider.autoDispose.family<AlbumTalkNotifier, List<AlbumComment>, String>(
  AlbumTalkNotifier.new,
);

class AlbumTalkNotifier extends AutoDisposeFamilyAsyncNotifier<List<AlbumComment>, String> {
  var _isLiking = false;

  @override
  Future<List<AlbumComment>> build(String arg) async => (await _ask('talk')).comments;

  Future<({List<AlbumComment> comments, String? problem})> _ask(
    String action, [
    Map<String, Object?> how = const {},
  ]) async {
    final answer = await DrimeService.instance.call('share', {...how, 'album': arg, 'action': action});
    return (
      problem: answer['problem'] as String?,
      comments: [
        for (final json in (answer['comments'] as List? ?? const []).cast<Map>())
          (
            id: json['id'] as int,
            photo: json['photo'] as String,
            who: _mate(json),
            text: json['text'] as String?,
            at: DateTime.tryParse('${json['at']}'),
          ),
      ],
    );
  }

  /// Asks Drime again, for all or for one [photo]. Gives the reason when it did not answer; what is known stays.
  Future<String?> refresh({String? photo}) async {
    final answer = await _ask('talk', {'photo': ?photo, 'force': true});
    state = AsyncData(answer.comments);
    return answer.problem;
  }

  Future<void> _change(String action, Map<String, Object?> how) async {
    try {
      state = AsyncData((await _ask(action, how)).comments);
    } catch (_) {
      state = AsyncData((await _ask('talk')).comments);
      rethrow;
    }
  }

  /// Shown at once. Several photos that were added together have one thumb.
  Future<void> like(List<String> photos, {required bool isOn}) async {
    if (_isLiking) {
      return;
    }
    _isLiking = true;
    final before = state.valueOrNull ?? const [];
    state = AsyncData([
      for (final comment in before)
        if (isOn || comment.text != null || !comment.who.isMe || !photos.contains(comment.photo)) comment,
      if (isOn) (id: 0, photo: photos.first, who: (id: null, name: '', isMe: true), text: null, at: DateTime.now()),
    ]);
    try {
      await _change('like', {'photos': photos, 'isOn': isOn});
    } finally {
      _isLiking = false;
    }
  }

  Future<void> write(String photo, String text) => _change('comment', {'photo': photo, 'text': text});

  Future<void> delete(AlbumComment comment) => _change('uncomment', {'comment': comment.id});
}

/// Who added what to one shared album, or (null) to all of them
final albumEventsProvider = FutureProvider.autoDispose.family<List<AlbumEvent>, String?>((ref, album) async {
  final answer = await DrimeService.instance.call('share', {'album': ?album, 'action': 'activity'});
  return [
    for (final json in (answer['events'] as List).cast<Map>())
      (
        album: json['album'] as String,
        albumName: json['name'] as String,
        who: _mate(json),
        at: DateTime.parse(json['at'] as String).toLocal(),
        photos: (json['photos'] as List).cast<String>(),
        videos: json['videos'] as int,
      ),
  ];
});
