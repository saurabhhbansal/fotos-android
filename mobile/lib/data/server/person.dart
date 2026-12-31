import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/data/server/api_repository.dart';
import 'package:immich_mobile/domain/models/person.model.dart';
import 'package:immich_mobile/providers/api.provider.dart';
import 'package:openapi/api.dart';

final personApiRepositoryProvider = Provider((ref) => PersonApiRepository(ref.watch(apiServiceProvider).peopleApi));

class PersonApiRepository extends ApiRepository {
  final PeopleApi _api;

  const PersonApiRepository(this._api);

  Future<Person> update(
    String id, {
    String? name,
    DateTime? birthday,
    bool? isHidden,
    bool? isFavorite,
    String? cover,
  }) async {
    final birthdayUtc = birthday == null ? null : DateTime.utc(birthday.year, birthday.month, birthday.day);
    final dto = PersonUpdateDto(
      name: name == null ? const Optional.absent() : Optional.present(name),
      birthDate: birthdayUtc == null ? const Optional.absent() : Optional.present(birthdayUtc),
      isHidden: isHidden == null ? const Optional.absent() : Optional.present(isHidden),
      isFavorite: isFavorite == null ? const Optional.absent() : Optional.present(isFavorite),
      featureFaceAssetId: cover == null ? const Optional.absent() : Optional.present(cover),
    );
    final response = await checkNull(_api.updatePerson(id, dto));
    return _toPerson(response);
  }

  /// [id] stays, [others] become part of it
  Future<void> merge(String id, List<String> others) =>
      checkNull(_api.mergePeople(MergePersonDto(ids: [id, ...others])));

  static Person _toPerson(PersonResponseDto dto) => .new(
    birthDate: dto.birthDate,
    id: dto.id,
    name: dto.name ?? '',
    updatedAt: dto.updatedAt.orElse(null),
    isFavorite: dto.isFavorite.orElse(null) ?? false,
  );
}
