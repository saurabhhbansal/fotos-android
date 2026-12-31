import 'package:drift/drift.dart';
import 'package:immich_mobile/data/db/main/dao/person.drift.dart';
import 'package:immich_mobile/data/db/main/database.dart';
import 'package:immich_mobile/data/db/main/table/people/asset_face.drift.dart';
import 'package:immich_mobile/data/db/main/table/people/person.drift.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/person.model.dart';

@DriftAccessor()
class PeopleDatabaseRepository extends DatabaseAccessor<Drift> with $PeopleDatabaseRepositoryMixin {
  PeopleDatabaseRepository(super.attachedDatabase);

  Drift get _db => attachedDatabase;

  /// The person for the given [personId], if any
  Stream<Person?> watchPerson(String personId) {
    final query = _db.select(_db.personEntity)..where((row) => row.id.equals(personId));

    return query.map((row) => row.toDto()).watchSingleOrNull();
  }

  /// The people associated with a given [assetId]; for a photo that is only on the phone see `SmartIndex.phoneId`
  Stream<List<Person>> watchPeopleForAsset(String assetId) {
    // An asset can have multiple face records for the same person (e.g., metadata
    // imports alongside ML detections). Use a subquery instead of a join so each
    // person is returned once, regardless of how many of their faces are on the asset
    final faceQuery = _db.assetFaceEntity.selectOnly()
      ..addColumns([_db.assetFaceEntity.personId])
      ..where(
        _db.assetFaceEntity.assetId.equals(assetId) &
            _db.assetFaceEntity.isVisible.equals(true) &
            _db.assetFaceEntity.deletedAt.isNull(),
      );

    final query = _db.select(_db.personEntity)
      ..where((row) => row.id.isInQuery(faceQuery) & row.isHidden.equals(false));

    return query.map((row) => row.toDto()).watch();
  }

  /// All known people with a known associated face and asset
  ///
  /// If [minFaces] is provided (defaults to 3), restrict to people having at least that many unique face entries
  ///
  /// [isHidden] asks for the hidden ones instead
  Stream<List<Person>> watchAll({int minFaces = 3, bool isHidden = false}) {
    final people = _db.personEntity;
    final faces = _db.assetFaceEntity;
    final assets = _db.remoteAssetEntity;

    final query =
        _db.select(people).join([
            innerJoin(faces, faces.personId.equalsExp(people.id)),
            leftOuterJoin(assets, assets.id.equalsExp(faces.assetId)),
          ])
          ..where(
            people.isHidden.equals(isHidden) &
                (assets.id.isNotNull() &
                        assets.deletedAt.isNull() &
                        assets.visibility.equalsValue(AssetVisibility.timeline) |
                    faces.assetId.isInQuery(
                      _db.phoneOnlyAsset.selectOnly()..addColumns([_db.phoneOnlyAsset.faceAssetId]),
                    )) &
                faces.isVisible.equals(true) &
                faces.deletedAt.isNull(),
          )
          ..groupBy(
            [people.id],
            having:
                faces.id.count().isBiggerOrEqualValue(minFaces) |
                people.name.equals('').not() |
                people.isFavorite.equals(true),
          )
          ..orderBy([
            OrderingTerm(expression: people.isFavorite, mode: OrderingMode.desc),
            OrderingTerm(expression: people.name.equals('').not(), mode: OrderingMode.desc),
            OrderingTerm(expression: faces.id.count(), mode: OrderingMode.desc),
          ]);

    return query.map((row) {
      final person = row.readTable(people);
      return person.toDto();
    }).watch();
  }

  Future<int> updateName(String personId, String name) {
    final query = _db.update(_db.personEntity)..where((row) => row.id.equals(personId));

    return query.write(PersonEntityCompanion(name: Value(name), updatedAt: Value(DateTime.now())));
  }

  Future<int> updateBirthday(String personId, DateTime birthday) {
    final query = _db.update(_db.personEntity)..where((row) => row.id.equals(personId));

    return query.write(PersonEntityCompanion(birthDate: Value(birthday), updatedAt: Value(DateTime.now())));
  }

  Future<int> updateHidden(String personId, bool isHidden) {
    final query = _db.update(_db.personEntity)..where((row) => row.id.equals(personId));

    return query.write(PersonEntityCompanion(isHidden: Value(isHidden), updatedAt: Value(DateTime.now())));
  }

  Future<int> updateFavorite(String personId, bool isFavorite) {
    final query = _db.update(_db.personEntity)..where((row) => row.id.equals(personId));

    return query.write(PersonEntityCompanion(isFavorite: Value(isFavorite), updatedAt: Value(DateTime.now())));
  }

  /// Another picture of the person: it is asked for again.
  Future<int> touch(String personId) {
    final query = _db.update(_db.personEntity)..where((row) => row.id.equals(personId));

    return query.write(PersonEntityCompanion(updatedAt: Value(DateTime.now())));
  }

  /// Gives the faces of [others] to [personId]
  Future<void> merge(String personId, List<String> others) => _db.transaction(() async {
    await (_db.update(
      _db.assetFaceEntity,
    )..where((row) => row.personId.isIn(others))).write(AssetFaceEntityCompanion(personId: Value(personId)));
    await (_db.delete(_db.personEntity)..where((row) => row.id.isIn(others))).go();
  });

  /// Takes the faces of [personId] on [assetIds] from them
  Future<void> removeFrom(String personId, List<String> assetIds) => (_db.delete(
    _db.assetFaceEntity,
  )..where((row) => row.personId.equals(personId) & row.assetId.isIn(assetIds))).go();
}

extension on PersonEntityData {
  Person toDto() => Person(id: id, updatedAt: updatedAt, name: name, birthDate: birthDate, isFavorite: isFavorite);
}
