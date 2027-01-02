// The small Drime of the tests as a program of its own, for the app on an emulator (see /emulator).
// dart run test/drime/serve_fake_drime.dart <folder with phone folders full of pictures> <port> <storage port>
import 'dart:io';

import 'fake_drime.dart';

Future<void> main(List<String> args) async {
  final drime = FakeDrime();
  // for the pictures in Google Play: several photos on one day
  final perDay = int.parse(Platform.environment['PHOTOS_PER_DAY'] ?? '1');
  final uploads = drime.folder('Camera uploads');
  for (final phone in Directory(args[0]).listSync().whereType<Directory>()) {
    final folder = drime.folder(phone.uri.pathSegments.lastWhere((part) => part.isNotEmpty), uploads);
    final pictures = phone.listSync().whereType<File>().where((file) => file.path.endsWith('.jpg')).toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    for (final (index, picture) in pictures.indexed) {
      drime
          .file(
            picture.uri.pathSegments.last,
            folder,
            picture.readAsBytesSync(),
            taken: DateTime.utc(
              2026,
              11,
              20,
            ).subtract(Duration(days: index ~/ perDay * 9, minutes: index % perDay * 20)),
            pictured: true,
          )
          .picture = File(
        '${picture.path}.small',
      ).readAsBytesSync();
    }
  }
  drime.control = (path, query) {
    if (path == 'slow') {
      // every upload takes this long, so that there is time to leave the app
      drime.delays['s3/entries'] = Duration(milliseconds: int.parse(query['ms']!));
      return const {};
    }
    final named = drime.named(query['name'] ?? '').firstOrNull;
    if (path != 'state' && named == null) {
      return {'missing': query['name']};
    }
    switch (path) {
      case 'damage':
        // the copy in Drime is no longer the same as the one on the phone
        named!.data.last ^= 1;
      case 'remove':
        drime.files.remove(named!.id);
    }
    return {
      'refused': drime.refused,
      'erased': drime.erased.length,
      'files': [
        for (final file in drime.files.values)
          if (!file.folder)
            {
              'path': drime.path(file),
              'sha': file.sha,
              'trashed': file.trashed,
              if (file.mime == 'application/json') 'text': String.fromCharCodes(file.data),
            },
      ],
    };
  };
  await drime.start(port: int.parse(args[1]), storagePort: int.parse(args[2]));
  stdout.writeln('ready');
}
