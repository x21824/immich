import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/constants/enums.dart';
import 'package:immich_mobile/domain/services/search.service.dart';
import 'package:immich_mobile/extensions/asset_extensions.dart';
import 'package:immich_mobile/infrastructure/repositories/search_api.repository.dart';
import 'package:immich_mobile/models/folder/root_folder.model.dart';
import 'package:immich_mobile/models/search/search_filter.model.dart';
import 'package:immich_mobile/repositories/folder_api.repository.dart';
import 'package:immich_mobile/services/folder.service.dart';
import 'package:mocktail/mocktail.dart';
import 'package:openapi/api.dart' as api;

import '../../medium/repository_context.dart';

// With the fork switch off, absent checksums survive and the result/path
// assertions fail, including the expected visible page length.
class MockSearchRepository extends Mock implements SearchApiRepository {}

class MockSearchFilter extends Mock implements SearchFilter {}

class MockSearchResponse extends Mock implements api.SearchResponseDto {}

class MockSearchAssets extends Mock implements api.SearchAssetResponseDto {}

class MockAssetResponse extends Mock implements api.AssetResponseDto {}

class MockFolderRepository extends Mock implements FolderApiRepository {}

api.AssetResponseDto asset(String id, String checksum) {
  final dto = MockAssetResponse();
  final date = DateTime.utc(2026, 1, 1);
  when(() => dto.id).thenReturn(id);
  when(() => dto.checksum).thenReturn(checksum);
  when(() => dto.originalFileName).thenReturn('$id.jpg');
  when(() => dto.fileCreatedAt).thenReturn(date);
  when(() => dto.updatedAt).thenReturn(date);
  when(() => dto.createdAt).thenReturn(date);
  when(() => dto.ownerId).thenReturn('owner');
  when(() => dto.visibility).thenReturn(api.AssetVisibility.timeline);
  when(() => dto.type).thenReturn(api.AssetTypeEnum.IMAGE);
  when(() => dto.duration).thenReturn(0);
  when(() => dto.isFavorite).thenReturn(false);
  when(() => dto.isEdited).thenReturn(false);
  when(() => dto.livePhotoVideoId).thenReturn(const .absent());
  when(() => dto.stack).thenReturn(const .absent());
  when(() => dto.exifInfo).thenReturn(const .absent());
  return dto;
}

api.SearchResponseDto page(List<api.AssetResponseDto> items, {String? next}) {
  final response = MockSearchResponse();
  final assets = MockSearchAssets();
  when(() => response.assets).thenReturn(assets);
  when(() => assets.items).thenReturn(items);
  when(() => assets.nextPage).thenReturn(next);
  return response;
}

void main() {
  late MediumRepositoryContext ctx;
  late MockSearchRepository repository;
  late SearchFilter filter;
  late SearchService service;

  setUp(() {
    ctx = MediumRepositoryContext();
    repository = MockSearchRepository();
    filter = MockSearchFilter();
    service = SearchService(repository, ctx.db);
  });
  tearDown(() => ctx.dispose());

  test('matches API checksums before remote sync and skips pages with no device matches', () async {
    final local = await ctx.newLocalAsset(checksum: 'present');
    when(() => repository.search(filter, 1)).thenAnswer((_) async => page([asset('absent-1', 'absent')], next: '2'));
    when(() => repository.search(filter, 2)).thenAnswer((_) async => page([asset('absent-2', 'absent')], next: '3'));
    when(
      () => repository.search(filter, 3),
    ).thenAnswer((_) async => page([asset('present', 'present'), asset('absent-3', 'absent')]));
    final result = await service.search(filter, 1);
    expect(result, isNotNull);
    expect(result!.assets.map((a) => a.id), ['present']);
    expect(result.assets.single.localId, local.id);
    expect(result.nextPage, isNull);
    verify(() => repository.search(filter, 3)).called(1);
  });

  test('all remote-only pages terminate with an empty visible result and no next page', () async {
    when(() => repository.search(filter, 1)).thenAnswer((_) async => page([asset('absent', 'absent')], next: '2'));
    when(() => repository.search(filter, 2)).thenAnswer((_) async => page([]));
    final result = await service.search(filter, 1);
    expect(result!.assets, isEmpty);
    expect(result.nextPage, isNull);
  });

  test('visible paging keeps the server continuation and fills gaps across server pages', () async {
    await ctx.newLocalAsset(checksum: 'present');
    when(() => repository.search(filter, 1)).thenAnswer(
      (_) async =>
          page([for (var i = 0; i < 60; i++) asset('first-$i', 'present'), asset('absent', 'absent')], next: '2'),
    );
    when(
      () => repository.search(filter, 2),
    ).thenAnswer((_) async => page([for (var i = 0; i < 40; i++) asset('second-$i', 'present')], next: '3'));
    final result = await service.search(filter, 1);
    expect(result!.assets, hasLength(100));
    expect(result.assets.every((a) => a.hasLocal), isTrue);
    expect(result.nextPage, 3);
    verifyNever(() => repository.search(filter, 3));
  });

  test('folders hide remote-only paths, retain matching ancestors and filter their assets', () async {
    await ctx.newLocalAsset(checksum: 'present');
    final folders = MockFolderRepository();
    final present = asset('present', 'present').toDtoWithExif();
    final absent = asset('absent', 'absent').toDtoWithExif();
    when(folders.getAllUniquePaths).thenAnswer((_) async => ['cloud', 'phone/child']);
    when(() => folders.getAssetsForPath('cloud')).thenAnswer((_) async => [absent]);
    when(() => folders.getAssetsForPath('phone/child')).thenAnswer((_) async => [present]);
    when(() => folders.getAssetsForPath('/')).thenAnswer((_) async => [absent, present]);
    final service = FolderService(folders, ctx.db);
    final tree = await service.getFolderStructure(SortOrder.asc);
    expect(tree.subfolders.map((f) => f.name), ['phone']);
    expect(tree.subfolders.single.subfolders.single.name, 'child');
    final assets = await service.getFolderAssets(RootFolder(path: '/', subfolders: []), SortOrder.asc);
    expect(assets.map((a) => a.id), ['present']);
    expect(assets.single.hasLocal, isTrue);
  });
}
