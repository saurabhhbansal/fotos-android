import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/freed_asset.model.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/drime_proof.dart';
import 'package:immich_mobile/drime/small_copies.dart';
import 'package:immich_mobile/extensions/platform_extensions.dart';
import 'package:immich_mobile/platform/smart_api.g.dart';
import 'package:immich_mobile/services/cleanup.service.dart';
import 'package:mocktail/mocktail.dart';

import '../infrastructure/repository.mock.dart';
import '../repository.mocks.dart';
import '../unit/factories/local_asset_factory.dart';
import '../unit/factories/remote_asset_factory.dart';

class _MockProof extends Mock implements DrimeProof {}

class _MockSmallCopies extends Mock implements SmallCopies {}

void main() {
  late CleanupService sut;

  late MockLocalAssetRepository localAssetRepository;
  late MockAssetMediaRepository assetMediaRepository;

  late _MockProof proof;
  late _MockSmallCopies smallCopies;
  late MockFreedAssetRepository freed;

  /// Items whose picture the app keeps for the locked folder
  late List<String> keptPictures;

  setUpAll(() {
    registerFallbackValue(LocalAssetFactory.create());
    registerFallbackValue((id: '', size: 0));
    registerFallbackValue(File(''));
    registerFallbackValue(DateTime(0));
    registerFallbackValue(HiddenForm.original);
    registerFallbackValue((file: File(''), name: '', taken: DateTime(0), folder: ''));
  });

  setUp(() {
    proof = _MockProof();
    localAssetRepository = MockLocalAssetRepository();
    assetMediaRepository = MockAssetMediaRepository();
    smallCopies = _MockSmallCopies();
    freed = MockFreedAssetRepository();
    keptPictures = [];
    sut = CleanupService(
      localAssetRepository,
      assetMediaRepository,
      proof,
      smallCopies,
      freed,
      keepPreviews: (ids) async => ids.toSet(),
      keepPicture: (id, _) async => keptPictures.add(id),
      isReachable: () async => true,
    );
  });

  group('CleanupService.removeStoredInDrime', () {
    final file = (path: '/nowhere', size: 1, modified: DateTime(2026), changed: DateTime(2026));
    void answer(List<String> proven) => when(
      () => proof.proven(
        any(),
        uploaded: any(named: 'uploaded'),
        progress: any(named: 'progress'),
        isCancelled: any(named: 'isCancelled'),
        readBack: any(named: 'readBack'),
      ),
    ).thenAnswer((_) async => {for (final id in proven) id: (remoteId: 'r$id', sha256: 's$id', file: file)});

    setUp(() {
      when(
        () => proof.stillTrue(any(), any()),
      ).thenAnswer((call) async => (call.positionalArguments.first as Iterable<String>).toList());
      when(
        () => assetMediaRepository.deleteAll(any(), trash: any(named: 'trash')),
      ).thenAnswer((invocation) async => (invocation.positionalArguments.first as List<String>).toList());
      when(() => localAssetRepository.deleteAssets(any())).thenAnswer((_) async {});
      when(() => freed.describe(any())).thenAnswer(
        (call) async => [
          for (final MapEntry(:key, :value) in (call.positionalArguments.first as Map<String, String>).entries)
            FreedAsset(id: key, remoteId: value, checksum: 'c$key', name: '$key.jpg', takenAt: DateTime(2026)),
        ],
      );
      when(() => freed.add(any(), hidden: any(named: 'hidden'))).thenAnswer((_) async {});
      when(() => freed.addAhead(any(), hidden: any(named: 'hidden'))).thenAnswer((_) async => const {});
      when(() => freed.remove(any())).thenAnswer((_) async {});
      when(() => freed.get(any())).thenAnswer((_) async => const []);
      when(smallCopies.partSize).thenAnswer((_) async => 500);
      when(() => localAssetRepository.getHidden(any())).thenAnswer((_) async => const {});
      when(() => freed.setCopy(any(), any())).thenAnswer((_) async {});
      when(() => freed.getEdited(any())).thenAnswer((_) async => const {});
      // unless a test says otherwise: every photo gets a small copy, which Android takes none of
      when(
        () => localAssetRepository.getById(any()),
      ).thenAnswer((call) async => LocalAssetFactory.create(id: call.positionalArguments.first as String));
      when(() => smallCopies.make(any())).thenAnswer(
        (_) async => (file: File('/nowhere/copy'), name: 'copy.jpg', taken: DateTime(2026), folder: 'DCIM/Camera'),
      );
      when(() => smallCopies.keep(any())).thenAnswer((_) async => null);
      when(() => smallCopies.discard(any())).thenAnswer((_) async {});
    });

    test('nothing leaves while originals are being restored, and Hide waits without a word', () async {
      final restoring = CleanupService(
        localAssetRepository,
        assetMediaRepository,
        proof,
        smallCopies,
        freed,
        keepPreviews: (ids) async => ids.toSet(),
        isRestoring: () async => true,
      );

      await expectLater(restoring.removeStoredInDrime(['a']), throwsA(isA<DrimeException>()));
      expect(await restoring.removeStoredInDrime(['a'], trash: false), (deleted: 0, kept: 1));
      await restoring.makeMissingCopies();
      verifyZeroInteractions(proof);
      verifyZeroInteractions(assetMediaRepository);
      verifyZeroInteractions(freed);
    });

    test('says that Drime is out of reach, not that the photos were not confirmed', () async {
      answer([]);
      final offline = CleanupService(
        localAssetRepository,
        assetMediaRepository,
        proof,
        smallCopies,
        freed,
        keepPreviews: (ids) async => ids.toSet(),
        isReachable: () async => false,
      );

      await expectLater(offline.removeStoredInDrime(['a']), throwsA(isA<DrimeException>()));
    });

    test('a video goes without a small copy, and stays when its preview cannot be kept', () async {
      answer(['a', 'b']);
      when(() => localAssetRepository.getById(any())).thenAnswer(
        (call) async =>
            LocalAssetFactory.create(id: call.positionalArguments.first as String).copyWith(type: AssetType.video),
      );
      when(() => smallCopies.make(any())).thenAnswer((_) async => null);
      final sut = CleanupService(
        localAssetRepository,
        assetMediaRepository,
        proof,
        smallCopies,
        freed,
        keepPreviews: (ids) async => {'ra'},
        isReachable: () async => true,
      );

      expect(await sut.removeStoredInDrime(['a', 'b']), (deleted: 1, kept: 1));
      verify(() => assetMediaRepository.deleteAll(['a'], trash: true)).called(1);
    });

    test('after a "No" nothing more is asked', () async {
      final ids = [for (var i = 0; i <= 10000; i++) '$i'];
      answer(ids);
      when(() => assetMediaRepository.deleteAll(any(), trash: any(named: 'trash'))).thenAnswer((_) async => const []);

      expect((await sut.removeStoredInDrime(ids)).deleted, 0);
      verify(() => assetMediaRepository.deleteAll(any(), trash: true)).called(1);
    });

    test('what is noted ahead of a removal goes again when the photo stays', () async {
      answer(['a', 'b']);
      when(() => freed.addAhead(any(), hidden: any(named: 'hidden'))).thenAnswer((_) async => {'a', 'b'});
      when(() => assetMediaRepository.deleteAll(any(), trash: any(named: 'trash'))).thenAnswer((_) async => ['a']);

      await sut.removeStoredInDrime(['a', 'b']);
      verifyInOrder([
        () => freed.addAhead(any(), hidden: null),
        () => assetMediaRepository.deleteAll(['a', 'b'], trash: true),
        () => freed.remove({'b'}),
      ]);
    });

    test('when Android fails in between, the records stay until the photos were looked at again', () async {
      answer(['a']);
      when(() => freed.addAhead(any(), hidden: any(named: 'hidden'))).thenAnswer((_) async => {'a'});
      final left = <String>[];
      when(
        () => freed.dropStillHere(except: any(named: 'except')),
      ).thenAnswer((call) async => left.add('${call.namedArguments[#except]}'));
      when(() => assetMediaRepository.deleteAll(any(), trash: any(named: 'trash'))).thenAnswer((_) async {
        // (the app comes to the front while Android asks)
        await sut.settle();
        throw Exception('gone');
      });

      await expectLater(sut.removeStoredInDrime(['a']), throwsException);
      verifyNever(() => freed.remove(any()));
      await sut.settle();
      expect(left, ['{a}', '{}']);
    });

    test('removes only what Drime confirmed', () async {
      answer(['a', 'c']);

      expect(await sut.removeStoredInDrime(['a', 'b', 'c']), (deleted: 2, kept: 1));
      verify(() => assetMediaRepository.deleteAll(['a', 'c'], trash: true)).called(1);
      verifyNoMoreInteractions(assetMediaRepository);
    });

    test('what is deleted leaves no small copy', () async {
      answer(['a']);

      expect(await sut.removeStoredInDrime(['a'], leaveCopies: false), (deleted: 1, kept: 0));
      verify(() => assetMediaRepository.deleteAll(['a'], trash: true)).called(1);
      verifyZeroInteractions(smallCopies);
    });

    test('a small copy takes the place of what went, and only of that', () async {
      answer(['a', 'b']);
      SmallCopy copy(String id) => (
        file: File('/nowhere/$id'),
        name: SmallCopies.nameOf('$id.HEIC'),
        taken: DateTime(2026),
        folder: 'DCIM/Camera',
      );
      final assets = {
        for (final id in ['a', 'b']) id: LocalAssetFactory.create(id: id),
      };
      final files = {
        for (final id in ['a', 'b']) id: copy(id),
      };
      for (final id in ['a', 'b']) {
        when(() => localAssetRepository.getById(id)).thenAnswer((_) async => assets[id]);
        when(() => smallCopies.make(assets[id]!)).thenAnswer((_) async => files[id]);
        when(() => smallCopies.keep(files[id]!)).thenAnswer((_) async => (id: 'copy of $id', size: 7));
        when(() => smallCopies.discard(files[id]!)).thenAnswer((_) async {});
      }
      when(() => assetMediaRepository.deleteAll(any(), trash: any(named: 'trash'))).thenAnswer((_) async => ['a']);

      expect(await sut.removeStoredInDrime(['a', 'b']), (deleted: 1, kept: 0));
      verifyInOrder([
        () => smallCopies.make(assets['b']!),
        () => freed.describe({'a': 'ra', 'b': 'rb'}),
        () => freed.addAhead(
          any(that: predicate<Iterable<FreedAsset>>((noted) => noted.every((asset) => asset.copyDue))),
          hidden: null,
        ),
        () => assetMediaRepository.deleteAll(['a', 'b'], trash: true),
        () => freed.add(any(that: predicate<Iterable<FreedAsset>>((added) => added.single.remoteId == 'ra'))),
        () => localAssetRepository.deleteAssets(['a']),
        () => smallCopies.keep(files['a']!),
        () => freed.setCopy('a', (id: 'copy of a', size: 7)),
        () => smallCopies.discard(files['b']!),
      ]);
      expect(files['a']!.name, 'a (Drime preview).jpg');
    });

    test('a photo without its small copy stays, a video goes', () async {
      answer(['made', 'unreadable', 'broken', 'gone', 'video']);
      final assets = {
        for (final id in ['made', 'unreadable', 'broken']) id: LocalAssetFactory.create(id: id),
        'video': LocalAssetFactory.create(id: 'video').copyWith(type: AssetType.video),
      };
      final copy = (file: File('/nowhere/made'), name: 'made.jpg', taken: DateTime(2026), folder: 'DCIM/Camera');
      when(
        () => localAssetRepository.getById(any()),
      ).thenAnswer((invocation) async => assets[invocation.positionalArguments.first]);
      when(() => smallCopies.make(assets['made']!)).thenAnswer((_) async => copy);
      when(() => smallCopies.make(assets['unreadable']!)).thenAnswer((_) async => null);
      when(() => smallCopies.make(assets['broken']!)).thenThrow(Exception('no room'));
      when(() => smallCopies.make(assets['video']!)).thenAnswer((_) async => null);
      when(() => smallCopies.keep(copy)).thenAnswer((_) async => null);

      expect(await sut.removeStoredInDrime(['made', 'unreadable', 'broken', 'gone', 'video', 'unproven']), (
        deleted: 2,
        kept: 4,
      ));
      verify(() => assetMediaRepository.deleteAll(['made', 'video'], trash: true)).called(1);
      verifyNoMoreInteractions(assetMediaRepository);
    });

    test('a photo that was edited meanwhile stays, and its small copy goes', () async {
      answer(['a', 'b']);
      final copies = <String, SmallCopy>{};
      for (final id in ['a', 'b']) {
        final asset = LocalAssetFactory.create(id: id);
        final copy = copies[id] = (
          file: File('/nowhere/$id'),
          name: '$id.jpg',
          taken: DateTime(2026),
          folder: 'DCIM/Camera',
        );
        when(() => localAssetRepository.getById(id)).thenAnswer((_) async => asset);
        when(() => smallCopies.make(asset)).thenAnswer((_) async => copy);
        when(() => smallCopies.keep(copy)).thenAnswer((_) async => null);
        when(() => smallCopies.discard(copy)).thenAnswer((_) async {});
      }
      when(() => proof.stillTrue(any(), any())).thenAnswer((_) async => ['a']);

      expect(await sut.removeStoredInDrime(['a', 'b']), (deleted: 1, kept: 1));
      verify(() => assetMediaRepository.deleteAll(['a'], trash: true)).called(1);
      verify(() => smallCopies.discard(copies['b']!)).called(1);
      verifyNever(() => smallCopies.keep(copies['b']!));
    });

    test('Drime out of reach right before the removal: nothing goes, and the person is told', () async {
      answer(['a']);
      final asset = LocalAssetFactory.create(id: 'a');
      final copy = (file: File('/nowhere/a'), name: 'a.jpg', taken: DateTime(2026), folder: 'DCIM/Camera');
      when(() => localAssetRepository.getById('a')).thenAnswer((_) async => asset);
      when(() => smallCopies.make(asset)).thenAnswer((_) async => copy);
      when(() => smallCopies.discard(copy)).thenAnswer((_) async {});
      when(
        () => proof.stillTrue(any(), any()),
      ).thenThrow(const DrimeException(502, 'The connection to Drime was lost.'));

      await expectLater(
        sut.removeStoredInDrime(['a']),
        throwsA(isA<DrimeException>().having((error) => error.message, 'message', contains('Nothing was removed'))),
      );
      verify(() => smallCopies.discard(copy)).called(1);
      verifyZeroInteractions(assetMediaRepository);
    });

    test('Drime out of reach after the first part: the rest stays', () async {
      final ids = [for (var i = 0; i < 501; i++) 'video ${'$i'.padLeft(3, '0')}'];
      answer(ids);
      when(() => localAssetRepository.getById(any())).thenAnswer(
        (call) async => LocalAssetFactory.create(
          id: call.positionalArguments.first as String,
        ).copyWith(type: AssetType.video, createdAt: DateTime(2026)),
      );
      when(() => smallCopies.make(any())).thenAnswer((_) async => null);
      var asked = 0;
      when(() => proof.stillTrue(any(), any())).thenAnswer((call) async {
        if (++asked > 1) {
          throw const DrimeException(502, 'The connection to Drime was lost.');
        }
        return (call.positionalArguments.first as Iterable<String>).toList();
      });

      expect(await sut.removeStoredInDrime(ids), (deleted: 500, kept: 1));
      verify(() => assetMediaRepository.deleteAll(ids.take(500).toList(), trash: true)).called(1);
      verifyNoMoreInteractions(assetMediaRepository);
    });

    test('a photo that was hidden meanwhile gets no small copy', () async {
      answer(['before', 'while asked', 'open']);
      final copies = <String, SmallCopy>{};
      for (final id in ['before', 'while asked', 'open']) {
        final asset = LocalAssetFactory.create(id: id);
        final copy = copies[id] = (
          file: File('/nowhere/$id'),
          name: '$id.jpg',
          taken: DateTime(2026),
          folder: 'DCIM/Camera',
        );
        when(() => localAssetRepository.getById(id)).thenAnswer((_) async => asset);
        when(() => smallCopies.make(asset)).thenAnswer((_) async => copy);
        when(() => smallCopies.keep(copy)).thenAnswer((_) async => null);
        when(() => smallCopies.discard(copy)).thenAnswer((_) async {});
      }
      var hidden = {'before'};
      when(() => localAssetRepository.getHidden(any())).thenAnswer((_) async => hidden);
      when(() => assetMediaRepository.deleteAll(any(), trash: any(named: 'trash'))).thenAnswer((call) async {
        hidden = {'before', 'while asked'};
        return (call.positionalArguments.first as List<String>).toList();
      });

      expect(await sut.removeStoredInDrime(copies.keys.toList()), (deleted: 2, kept: 1));
      verify(() => assetMediaRepository.deleteAll(any(that: isNot(contains('before'))), trash: true)).called(1);
      verify(() => smallCopies.discard(copies['before']!)).called(1);
      verify(() => smallCopies.discard(copies['while asked']!)).called(1);
      verify(() => smallCopies.keep(copies['open']!)).called(1);
      verifyNever(() => smallCopies.keep(copies['while asked']!));
    });

    test('a hidden photo leaves the way Hide takes it, and no other', () async {
      answer(['a']);
      when(() => localAssetRepository.getHidden(any())).thenAnswer((_) async => {'a'});

      expect(await sut.removeStoredInDrime(['a']), (deleted: 0, kept: 1));
      verifyZeroInteractions(assetMediaRepository);

      when(() => localAssetRepository.getById(any())).thenAnswer((_) async => LocalAssetFactory.create());
      when(() => smallCopies.forHidden(any())).thenAnswer((_) async => File('/nowhere/picture'));
      expect(await sut.removeStoredInDrime(['a'], trash: false), (deleted: 1, kept: 0));
      verify(() => assetMediaRepository.deleteAll(['a'], trash: false)).called(1);
      verify(() => freed.add(any(), hidden: HiddenForm.original)).called(1);
      expect(keptPictures, ['ra']);
    });

    test('Hide leaves what no picture could be kept of, and what was shown again meanwhile', () async {
      answer(['a', 'b', 'c']);
      when(() => localAssetRepository.getHidden(any())).thenAnswer((_) async => {'a', 'b'});
      when(() => localAssetRepository.getById(any())).thenAnswer((_) async => LocalAssetFactory.create());
      when(() => smallCopies.forHidden(any())).thenAnswer((_) async => File('/nowhere/picture'));
      when(() => smallCopies.forHidden('a')).thenAnswer((_) async => null);
      var unpictured = const <String>{};

      expect(await sut.removeStoredInDrime(['a', 'b', 'c'], trash: false, onUnpictured: (ids) => unpictured = ids), (
        deleted: 1,
        kept: 2,
      ));
      expect(unpictured, {'a'});
      verify(() => assetMediaRepository.deleteAll(['b'], trash: false)).called(1);
    });

    test('stopping while the small copies are made removes nothing', () async {
      answer(['a', 'b']);
      final asset = LocalAssetFactory.create(id: 'a');
      final copy = (file: File('/nowhere/a'), name: 'a.jpg', taken: DateTime(2026), folder: 'DCIM/Camera');
      var isStopped = false;
      when(() => localAssetRepository.getById('a')).thenAnswer((_) async => asset);
      when(() => localAssetRepository.getById('b')).thenAnswer((_) async => LocalAssetFactory.create(id: 'b'));
      when(() => smallCopies.make(asset)).thenAnswer((_) async {
        isStopped = true;
        return copy;
      });
      when(() => smallCopies.discard(copy)).thenAnswer((_) async {});

      expect(await sut.removeStoredInDrime(['a', 'b'], isCancelled: () => isStopped), (deleted: 0, kept: 0));
      verify(() => smallCopies.make(any())).called(1);
      verify(() => smallCopies.discard(copy)).called(1);
      verifyZeroInteractions(assetMediaRepository);
    });

    test('nobody is asked when no small copy could be made', () async {
      answer(['a']);
      final asset = LocalAssetFactory.create(id: 'a');
      when(() => localAssetRepository.getById('a')).thenAnswer((_) async => asset);
      when(() => smallCopies.make(asset)).thenAnswer((_) async => null);

      expect(await sut.removeStoredInDrime(['a']), (deleted: 0, kept: 1));
      verifyZeroInteractions(assetMediaRepository);
    });

    test('removes nothing when nothing is confirmed', () async {
      answer(const []);

      expect(await sut.removeStoredInDrime(['a']), (deleted: 0, kept: 1));
      verifyZeroInteractions(assetMediaRepository);
    });

    test('removes nothing when it is stopped', () async {
      answer(['a']);

      expect(await sut.removeStoredInDrime(['a'], isCancelled: () => true), (deleted: 0, kept: 0));
      verifyZeroInteractions(assetMediaRepository);
    });
  });

  group('small copies of photos that left the phone before', () {
    HeldCopy copy(String id, SmallCopyState state) => (
      asset: FreedAsset(
        id: id,
        remoteId: 'r$id',
        checksum: 'c$id',
        name: 'IMG_1.jpg',
        takenAt: DateTime(2026),
        copyId: 'copy $id',
      ),
      state: state,
    );
    final own = copy('own', .own);
    final edited = copy('edited', .edited);
    final foreign = copy('foreign', .foreign);
    final lost = copy('lost', .own);
    final all = ['rown', 'redited', 'rforeign', 'rlost', 'runclear', 'rnone'];

    setUp(() {
      registerFallbackValue(const <FreedAsset>[]);
      when(
        () => smallCopies.look(any()),
      ).thenAnswer((_) async => (copies: [own, edited, foreign, lost], unclear: {'runclear'}));
      when(() => smallCopies.remove(any(), trash: any(named: 'trash'))).thenAnswer(
        (call) async => [
          for (final asset in call.positionalArguments.first as List<FreedAsset>)
            if (asset.id != 'own' && asset.id != 'lost') asset,
        ],
      );
      when(() => freed.forgetCopies(any())).thenAnswer((_) async {});
      when(() => proof.held(any())).thenAnswer((_) async => {'rown', 'redited', 'rforeign'});
      when(() => smallCopies.forHidden(any())).thenAnswer((_) async => File('/nowhere/picture'));
      when(() => freed.setHidden(any(), any())).thenAnswer((_) async {});
    });

    test('Hide removes them for good, once Drime was asked for the originals', () async {
      when(
        () => assetMediaRepository.deleteAll(['copy foreign'], trash: false),
      ).thenAnswer((_) async => ['copy foreign']);

      expect(await sut.hideSmallCopies(all), {'redited', 'rlost', 'runclear'});
      verify(
        () => proof.held({'rown': 'cown', 'redited': 'cedited', 'rforeign': 'cforeign', 'rlost': 'clost'}),
      ).called(1);
      verify(() => smallCopies.remove([own.asset, edited.asset])).called(1);
      verify(() => freed.forgetCopies(['copy foreign'])).called(1);
      verify(() => freed.setHidden(['rown', 'rforeign'], HiddenForm.smallCopy)).called(1);
      expect(keptPictures, ['rown', 'redited', 'rforeign']);
    });

    test('Hide leaves them when Drime can not be asked', () async {
      when(() => proof.held(any())).thenThrow(const DrimeException(502, 'No connection.'));

      expect(await sut.hideSmallCopies(all), {'rown', 'redited', 'rforeign', 'rlost', 'runclear'});
      verifyNever(() => smallCopies.remove(any(), trash: any(named: 'trash')));
      verifyZeroInteractions(assetMediaRepository);
    });

    test('Delete puts them into the trash of the phone', () async {
      expect(await sut.foreignSmallCopies(all), ['copy foreign']);
      expect(await sut.trashSmallCopies(all), {'redited', 'rforeign', 'runclear'});
      verify(() => smallCopies.remove([own.asset, edited.asset, foreign.asset, lost.asset], trash: true)).called(1);
    });
  });

  group('Unhide', () {
    late Directory directory;
    final bytes = utf8.encode('the original');
    final checksum = base64Encode(sha256.convert(bytes).bytes);
    FreedAsset taken(String id, HiddenForm form, {String? sum}) => FreedAsset(
      id: id,
      remoteId: 'r$id',
      checksum: sum ?? checksum,
      name: '$id.jpg',
      albumName: 'Camera',
      takenAt: DateTime(2026),
      hidden: form,
    );

    setUp(() {
      directory = Directory.systemTemp.createTempSync();
      sut = CleanupService(
        localAssetRepository,
        assetMediaRepository,
        proof,
        smallCopies,
        freed,
        keepPreviews: (ids) async => ids.toSet(),
        original: (id) async => id == 'roffline'
            ? throw const DrimeException(0, 'gone')
            : (File('${directory.path}/$id')..writeAsBytesSync(bytes)),
      );
      when(() => localAssetRepository.getIdsByChecksums(any())).thenAnswer((_) async => const []);
      when(() => freed.getEdited(any())).thenAnswer((_) async => const {});
      when(() => freed.forget(any())).thenAnswer((_) async {});
      when(() => freed.endHidden(any())).thenAnswer((_) async {});
      when(() => freed.setCopy(any(), any())).thenAnswer((_) async {});
      when(
        () => smallCopies.saveOriginal(
          any(),
          name: any(named: 'name'),
          taken: any(named: 'taken'),
          folder: any(named: 'folder'),
        ),
      ).thenAnswer((_) async => 'saved');
    });

    tearDown(() => directory.deleteSync(recursive: true));

    test('brings the original back into its album, only with the right content, and tries the rest later', () async {
      when(freed.getUnhidden).thenAnswer(
        (_) async => [
          taken('a', .original),
          taken('offline', .original),
          taken('b', .original, sum: 'another'),
          // another file of the same photo
          taken('a', .original),
        ],
      );
      expect(await sut.returnUnhidden(), 2);
      verify(
        () => smallCopies.saveOriginal(any(), name: 'a.jpg', taken: DateTime(2026), folder: 'DCIM/Camera'),
      ).called(1);
      verify(() => freed.forget(['ra'])).called(1);
      verifyNoMoreInteractions(smallCopies);
      expect(directory.listSync(), isEmpty);
    });

    test('one that is on the phone again is not written a second time', () async {
      when(freed.getUnhidden).thenAnswer((_) async => [taken('a', .original)]);
      when(() => localAssetRepository.getIdsByChecksums([checksum])).thenAnswer((_) async => ['7']);
      expect(await sut.returnUnhidden(), 0);
      verifyZeroInteractions(smallCopies);
      verify(() => freed.forget(['ra'])).called(1);
    });

    test('makes the small copies that are missing, and gives up when it keeps failing', () async {
      final due = [
        for (final id in ['c', 'a', 'offline', 'offline', 'offline', 'b']) taken(id, .smallCopy),
      ];
      final copy = (
        file: File('/nowhere/copy'),
        name: 'a (Drime preview).jpg',
        taken: DateTime(2026),
        folder: 'DCIM/Camera',
      );
      when(freed.getCopyDue).thenAnswer((_) async => due);
      // (the app ended before it could note that this one has its copy)
      final noted = FreedAsset(
        id: 'copy:80',
        remoteId: 'rc',
        checksum: 'c',
        name: 'c.jpg',
        takenAt: DateTime(2026),
        copyId: '80',
        copySize: 5,
      );
      when(
        () => smallCopies.look(any()),
      ).thenAnswer((_) async => (copies: [(asset: noted, state: SmallCopyState.own)], unclear: const <String>{}));
      when(() => freed.remove(any())).thenAnswer((_) async {});
      when(
        () => smallCopies.ofEdited(
          any(),
          name: 'a.jpg',
          taken: DateTime(2026),
          folder: 'DCIM/Camera',
          edge: SmallCopies.edge,
        ),
      ).thenAnswer((_) async => copy);
      when(() => smallCopies.keep(copy)).thenAnswer((_) async => (id: '70', size: 1));

      await sut.makeMissingCopies();
      verifyInOrder([
        () => freed.remove(['copy:80']),
        () => freed.setCopy('c', (id: '80', size: 5)),
        () => freed.setCopy('a', (id: '70', size: 1)),
      ]);
      verifyNever(
        () => smallCopies.ofEdited(
          any(),
          name: 'b.jpg',
          taken: DateTime(2026),
          folder: 'DCIM/Camera',
          edge: SmallCopies.edge,
        ),
      );
    });

    test('a photo that was freed before gets its small copy', () async {
      final copy = (
        file: File('/nowhere/copy'),
        name: 'a (Drime preview).jpg',
        taken: DateTime(2026),
        folder: 'DCIM/Camera',
      );
      when(freed.getUnhidden).thenAnswer((_) async => [taken('a', .smallCopy)]);
      when(
        () => smallCopies.ofEdited(
          any(),
          name: 'a.jpg',
          taken: DateTime(2026),
          folder: 'DCIM/Camera',
          edge: SmallCopies.edge,
        ),
      ).thenAnswer((_) async => copy);
      when(() => smallCopies.keep(copy)).thenAnswer((_) async => (id: '70', size: 1));
      expect(await sut.returnUnhidden(), 0);
      verifyInOrder([() => freed.setCopy('a', (id: '70', size: 1)), () => freed.endHidden('ra')]);
    });
  });

  group('CleanupService.deleteLocalAssets', () {
    test('returns 0 and does nothing for empty input', () async {
      final result = await sut.deleteLocalAssets([]);

      expect(result, 0);
      verifyNever(() => assetMediaRepository.deleteAll(any(), trash: any(named: 'trash')));
      verifyNever(() => localAssetRepository.deleteAssets(any()));
    });

    test('deletes in a single batch when under limit', () async {
      final ids = List.generate(999, (i) => 'asset-$i');

      when(() => assetMediaRepository.deleteAll(any(), trash: any(named: 'trash'))).thenAnswer((invocation) async {
        return (invocation.positionalArguments.first as List<String>).toList();
      });
      when(() => localAssetRepository.deleteAssets(any())).thenAnswer((_) async {});

      final result = await sut.deleteLocalAssets(ids);

      expect(result, ids.length);
      verify(() => assetMediaRepository.deleteAll(ids)).called(1);
      verify(() => localAssetRepository.deleteAssets(ids)).called(1);
    });

    test('deletes in platform-specific batches when over limit', () async {
      final batchSize = CurrentPlatform.isAndroid ? 2000 : 10000;
      final ids = List.generate(batchSize * 2 + 501, (i) => 'asset-$i');
      final capturedBatches = <List<String>>[];

      when(() => assetMediaRepository.deleteAll(any(), trash: any(named: 'trash'))).thenAnswer((invocation) async {
        final batch = (invocation.positionalArguments.first as List<String>).toList();
        capturedBatches.add(batch);
        return batch;
      });
      when(() => localAssetRepository.deleteAssets(any())).thenAnswer((_) async {});

      final result = await sut.deleteLocalAssets(ids);

      expect(result, ids.length);
      expect(capturedBatches.length, 3);
      expect(capturedBatches[0].length, batchSize);
      expect(capturedBatches[1].length, batchSize);
      expect(capturedBatches[2].length, 501);
      expect(capturedBatches[0].first, 'asset-0');
      expect(capturedBatches[0].last, 'asset-${batchSize - 1}');
      expect(capturedBatches[1].first, 'asset-$batchSize');
      expect(capturedBatches[1].last, 'asset-${batchSize * 2 - 1}');
      expect(capturedBatches[2].first, 'asset-${batchSize * 2}');
      expect(capturedBatches[2].last, 'asset-${batchSize * 2 + 500}');
      verify(() => localAssetRepository.deleteAssets(any())).called(3);
    });

    test('after a no nobody is asked about the parts after it', () async {
      final batchSize = CurrentPlatform.isAndroid ? 2000 : 10000;
      final ids = List.generate(batchSize * 2 + 1, (i) => 'asset-$i');
      final answers = [ids.sublist(0, batchSize), const <String>[]];
      when(
        () => assetMediaRepository.deleteAll(any(), trash: any(named: 'trash')),
      ).thenAnswer((_) async => answers.removeAt(0));
      when(() => localAssetRepository.deleteAssets(any())).thenAnswer((_) async {});

      expect(await sut.deleteLocalAssets(ids), batchSize);
      expect(answers, isEmpty);
    });
  });

  group('the gallery follows the edit', () {
    final file = (path: '/nowhere', size: 1, modified: DateTime(2026), changed: DateTime(2026));
    final SmallCopy copy = (
      file: File('/nowhere/edited.jpg'),
      name: 'x (Drime preview).jpg',
      taken: DateTime(2026),
      folder: 'DCIM/Camera',
    );
    late RemoteAsset asset;
    late List<String> order;

    HeldCopy held(String id, SmallCopyState state) => (
      asset: FreedAsset(
        id: 'was $id',
        remoteId: asset.id,
        checksum: asset.checksum!,
        name: asset.name,
        takenAt: DateTime(2026),
        copyId: id,
        copySize: 1,
      ),
      state: state,
    );

    void onPhone(List<String> localIds, [List<HeldCopy> copies = const []]) {
      when(() => localAssetRepository.getIdsByChecksums([asset.checksum!])).thenAnswer((_) async => localIds);
      when(() => smallCopies.look([asset.id])).thenAnswer((_) async => (copies: copies, unclear: const <String>{}));
    }

    setUp(() {
      asset = RemoteAssetFactory.create();
      order = [];
      final loaded = File('${Directory.systemTemp.path}/fotos-test-${asset.id}');
      sut = CleanupService(
        localAssetRepository,
        assetMediaRepository,
        proof,
        smallCopies,
        freed,
        keepPreviews: (ids) async => ids.toSet(),
        edited: (_) async => loaded..writeAsBytesSync([1]),
        original: (_) async => loaded..writeAsBytesSync([2]),
      );
      addTearDown(() => expect(loaded.existsSync(), isFalse));
      registerFallbackValue(loaded);
      when(() => proof.proven(any(), readBack: any(named: 'readBack'))).thenAnswer(
        (call) async => {
          for (final id in call.positionalArguments.first as List<String>)
            id: (remoteId: asset.id, sha256: 's', file: file),
        },
      );
      when(
        () => proof.stillTrue(any(), any()),
      ).thenAnswer((call) async => (call.positionalArguments.first as Iterable<String>).toList());
      when(() => localAssetRepository.getHidden(any())).thenAnswer((_) async => const {});
      when(() => localAssetRepository.deleteAssets(any())).thenAnswer((_) async {});
      when(() => freed.describe(any())).thenAnswer((_) async => const []);
      when(() => freed.add(any(), hidden: any(named: 'hidden'))).thenAnswer((_) async {});
      when(() => freed.addAhead(any(), hidden: any(named: 'hidden'))).thenAnswer((_) async => const {});
      when(() => freed.remove(any())).thenAnswer((_) async {});
      when(() => freed.setCopy(any(), any())).thenAnswer((_) async {});
      when(() => freed.forgetCopies(any())).thenAnswer((_) async {});
      when(() => smallCopies.folderOf(any())).thenAnswer((_) async => 'Pictures/Trips');
      when(
        () => smallCopies.ofEdited(any(), name: asset.name, taken: asset.createdAt, folder: 'Pictures/Trips'),
      ).thenAnswer((_) async => copy);
      when(() => smallCopies.discard(copy)).thenAnswer((_) async {});
      when(() => smallCopies.takeBack(any(), any())).thenAnswer((_) async => order.add('back'));
      when(() => smallCopies.keep(copy)).thenAnswer((_) async {
        order.add('keep');
        return (id: 'new', size: 9);
      });
      when(() => smallCopies.remove(any())).thenAnswer((_) async {
        order.add('remove');
        return const [];
      });
      when(() => assetMediaRepository.deleteAll(any(), trash: any(named: 'trash'))).thenAnswer((call) async {
        order.add('delete');
        return call.positionalArguments.first as List<String>;
      });
    });

    test('the edited picture is there before the original goes', () async {
      onPhone(['a', 'twin']);
      expect(await sut.showEdited(asset), isTrue);
      expect(order, ['keep', 'delete']);
      verify(() => assetMediaRepository.deleteAll(['a', 'twin'], trash: true)).called(1);
      verify(() => freed.setCopy('a', (id: 'new', size: 9))).called(1);
    });

    test('when the person says no, the original stays and the edited picture goes', () async {
      onPhone(['a']);
      when(() => assetMediaRepository.deleteAll(any(), trash: true)).thenAnswer((_) async => const []);
      expect(await sut.showEdited(asset), isFalse);
      expect(order, ['keep', 'back']);
      verifyNever(() => freed.setCopy(any(), any()));
    });

    test('nothing is touched when Drime can’t confirm the original', () async {
      onPhone(['a']);
      when(() => proof.proven(any(), readBack: any(named: 'readBack'))).thenAnswer((_) async => const {});
      expect(await sut.showEdited(asset), isFalse);
      expect(order, isEmpty);
    });

    test('a later edit takes the place of the one before', () async {
      onPhone(const [], [held('old', SmallCopyState.own)]);
      expect(await sut.showEdited(asset), isTrue);
      expect(order, ['keep', 'remove']);
      verify(() => freed.setCopy('was old', (id: 'new', size: 9))).called(1);
      verifyNever(() => assetMediaRepository.deleteAll(any(), trash: any(named: 'trash')));
    });

    test('a photo that is not on the phone is not put there', () async {
      onPhone(const []);
      expect(await sut.showEdited(asset), isNull);
      expect(await sut.showOriginal(asset), isNull);
      expect(order, isEmpty);
    });

    test('the picture of an edit before goes as well when the original came back beside it', () async {
      onPhone(['a'], [held('old', SmallCopyState.own), held('other', SmallCopyState.foreign)]);
      expect(await sut.showEdited(asset), isTrue);
      expect(order, ['keep', 'delete', 'remove', 'delete']);
      verify(() => assetMediaRepository.deleteAll(['other'], trash: true)).called(1);
      verify(() => freed.setCopy('a', (id: 'new', size: 9))).called(1);
    });

    test('Reset asks for the picture from before the app was installed again', () async {
      asset = asset.copyWith(checksum: base64Encode(sha256.convert([2]).bytes));
      onPhone(const [], [held('old', SmallCopyState.foreign)]);
      when(
        () => smallCopies.saveOriginal(any(), name: asset.name, taken: asset.createdAt, folder: 'Pictures/Trips'),
      ).thenAnswer((_) async => 'saved');
      when(() => smallCopies.replaced([asset.id])).thenAnswer((_) async {});
      expect(await sut.showOriginal(asset), isTrue);
      verify(() => assetMediaRepository.deleteAll(['old'], trash: true)).called(1);
      verify(() => freed.forgetCopies(['old'])).called(1);
    });

    test('Reset brings the original back, but not a file that is another one', () async {
      onPhone(const [], [held('old', SmallCopyState.own)]);
      when(
        () => smallCopies.saveOriginal(any(), name: asset.name, taken: asset.createdAt, folder: 'Pictures/Trips'),
      ).thenAnswer((_) async => 'saved');
      when(() => smallCopies.replaced([asset.id])).thenAnswer((_) async {});
      expect(await sut.showOriginal(asset), isFalse);
      verifyNever(() => smallCopies.replaced(any()));

      final id = asset.id;
      asset = asset.copyWith(checksum: base64Encode(sha256.convert([2]).bytes));
      expect(asset.id, id);
      onPhone(const [], [held('old', SmallCopyState.own)]);
      expect(await sut.showOriginal(asset), isTrue);
      verify(() => smallCopies.replaced([asset.id])).called(1);
    });
  });
}
