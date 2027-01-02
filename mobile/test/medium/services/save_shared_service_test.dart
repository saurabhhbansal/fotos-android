import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/services/save_shared.service.dart';

import '../../unit/factories/remote_asset_factory.dart';
import '../service_context.dart';

void main() {
  late MediumServiceContext ctx;
  late Directory parts;
  final stored = <(String, int, String)>[];

  setUp(() async {
    ctx = MediumServiceContext();
    parts = await Directory.systemTemp.createTemp('save');
    stored.clear();
  });
  tearDown(() async {
    await ctx.dispose();
    await parts.delete(recursive: true);
  });

  test('saves with the time of the album, once, and leaves nothing behind', () async {
    final user = await ctx.newUser();
    String checksum(String content) => base64Encode(sha256.convert(utf8.encode(content)).bytes);
    await ctx.newRemoteAsset(ownerId: user.id, checksum: checksum('mine'));
    await ctx.newLocalAsset(checksum: checksum('here'));
    final sut = SaveSharedService(
      ctx.db.localAssetRepository,
      ctx.db.remoteAssetRepository,
      download: (id, file) async => id == 'gone' ? throw const SocketException('') : file.writeAsString(id),
      store: (path, name, taken, folder) async {
        stored.add((File(path).readAsStringSync(), taken, folder));
        return '1';
      },
      parts: () async => parts,
    );
    final taken = DateTime.utc(2020, 2, 3);
    final photos = [
      for (final id in ['new', 'mine', 'here', 'gone']) RemoteAssetFactory.create(id: id).copyWith(createdAt: taken),
    ];
    final steps = <int>[];
    final result = await sut.save(user.id, photos, progress: steps.add);

    expect(result, (saved: 1, already: 2, failed: 1));
    expect(stored, [('new', taken.millisecondsSinceEpoch, 'DCIM/Fotos')]);
    expect(steps, [0, 1, 2, 3]);
    expect(parts.listSync(recursive: true).whereType<File>(), isEmpty);
  });
}
