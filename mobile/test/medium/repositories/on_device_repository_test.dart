import 'dart:async';

import 'package:async/async.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/data/db/main/table/local/asset.dart';
import 'package:immich_mobile/data/db/main/table/remote/asset.dart';
import 'package:immich_mobile/data/db/main/table/remote/asset.drift.dart';
import 'package:immich_mobile/data/db/main/table/remote/exif.drift.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/map.model.dart';
import 'package:immich_mobile/domain/models/timeline.model.dart';
import 'package:immich_mobile/domain/services/timeline.service.dart';
import 'package:immich_mobile/infrastructure/repositories/device_asset.dart';
import 'package:immich_mobile/providers/album/pending_album_uploads.provider.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/memory.provider.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import '../repository_context.dart';

// With the fork switch off, remote-only rows and empty collections reappear,
// so the visibility/count assertions below fail.
void main() {
  late MediumRepositoryContext ctx;
  late String owner;

  setUpAll(initializeDateFormatting);
  setUp(() async {
    ctx = MediumRepositoryContext();
    owner = (await ctx.newUser()).id;
  });
  tearDown(() => ctx.dispose());

  Future<void> expectOnly(TimelineQuery query, String id) async {
    expect((await query.assetSource(0, 10)).map((a) => a.id), [id]);
    expect((await query.bucketSource().first).fold<int>(0, (n, b) => n + b.assetCount), 1);
    expect((await query.assetSource(0, 1)).single.localId, isNotNull);
    expect(await query.assetSource(1, 1), isEmpty);
  }

  test('main counts and pages exclude remote-only rows, including after local deletion', () async {
    final present = await ctx.newRemoteAsset(ownerId: owner, checksum: 'present');
    await ctx.newRemoteAsset(ownerId: owner, checksum: 'absent');
    final local = await ctx.newLocalAsset(checksum: present.checksum);
    // Duplicated phone copies must not duplicate remote rows or bucket counts.
    final duplicate = await ctx.newLocalAsset(checksum: present.checksum);
    final query = ctx.db.timelineRepository.main([owner], GroupAssetsBy.day);
    await expectOnly(query, present.id);
    final buckets = StreamQueue(query.bucketSource());
    expect((await buckets.next).single.assetCount, 1);
    await ctx.db.localAssetEntity.deleteWhere((row) => row.id.isIn([local.id, duplicate.id]));
    expect(await buckets.next, isEmpty);
    expect(await query.assetSource(0, 10), isEmpty);
    expect(await ctx.db.remoteAssetRepository.get(present.id), isNull);
    await buckets.cancel();
  });

  test('album timeline, count, list and cover use phone copies', () async {
    final present = await ctx.newRemoteAsset(ownerId: owner, checksum: 'present');
    final absent = await ctx.newRemoteAsset(ownerId: owner, checksum: 'absent');
    await ctx.newLocalAsset(checksum: present.checksum);
    final album = await ctx.newRemoteAlbum(ownerId: owner, thumbnailAssetId: absent.id);
    final empty = await ctx.newRemoteAlbum(ownerId: owner, thumbnailAssetId: absent.id);
    await ctx.newRemoteAlbumAsset(albumId: album.id, assetId: present.id);
    await ctx.newRemoteAlbumAsset(albumId: album.id, assetId: absent.id);
    await ctx.newRemoteAlbumAsset(albumId: empty.id, assetId: absent.id);
    for (final grouping in [GroupAssetsBy.day, GroupAssetsBy.none]) {
      await expectOnly(ctx.db.timelineRepository.remoteAlbum(album.id, grouping), present.id);
    }
    final albums = await ctx.db.remoteAlbumRepository.getAll();
    expect(albums.map((a) => a.id), [album.id]);
    expect(albums.single.assetCount, 1);
    expect(albums.single.thumbnailAssetId, present.id);
    final watched = await ctx.db.remoteAlbumRepository.watchAlbum(album.id).first;
    expect(watched!.assetCount, 1);
    expect(watched.thumbnailAssetId, present.id);
  });

  test('person timelines and list hide people with no phone assets', () async {
    final present = await ctx.newRemoteAsset(ownerId: owner, checksum: 'present');
    final absent = await ctx.newRemoteAsset(ownerId: owner, checksum: 'absent');
    await ctx.newLocalAsset(checksum: present.checksum);
    final person = await ctx.newPerson(ownerId: owner);
    final hidden = await ctx.newPerson(ownerId: owner);
    await ctx.newFace(assetId: present.id, personId: person.id);
    await ctx.newFace(assetId: absent.id, personId: person.id);
    await ctx.newFace(assetId: absent.id, personId: hidden.id);
    for (final grouping in [GroupAssetsBy.day, GroupAssetsBy.none]) {
      await expectOnly(ctx.db.timelineRepository.person(owner, person.id, grouping), present.id);
    }
    expect((await ctx.db.peopleDatabaseRepository.watchAll(minFaces: 1).first).map((p) => p.id), [person.id]);
  });

  test('place list, cover, timeline and map markers exclude remote-only assets', () async {
    final present = await ctx.newRemoteAsset(ownerId: owner, checksum: 'present');
    final absent = await ctx.newRemoteAsset(ownerId: owner, checksum: 'absent');
    await ctx.newLocalAsset(checksum: present.checksum);
    for (final asset in [present, absent]) {
      await ctx.db.remoteExifEntity.insertOne(
        RemoteExifEntityCompanion.insert(
          assetId: asset.id,
          city: const Value('Here'),
          latitude: const Value(10),
          longitude: const Value(10),
        ),
      );
    }
    final elsewhere = await ctx.newRemoteAsset(ownerId: owner);
    await ctx.db.remoteExifEntity.insertOne(
      RemoteExifEntityCompanion.insert(assetId: elsewhere.id, city: const Value('Elsewhere')),
    );
    expect(await ctx.db.remoteAssetRepository.getPlaces(owner), [('Here', present.id)]);
    await expectOnly(ctx.db.timelineRepository.place('Here', GroupAssetsBy.day), present.id);
    expect(await ctx.db.timelineRepository.place('Elsewhere', GroupAssetsBy.day).assetSource(0, 10), isEmpty);
    final options = TimelineMapOptions(
      bounds: LatLngBounds(southwest: const LatLng(-80, -170), northeast: const LatLng(80, 170)),
    );
    expect((await ctx.db.mapRepository.remote([owner], options).markerSource(null)).map((m) => m.assetId), [
      present.id,
    ]);
    await expectOnly(
      ctx.db.timelineRepository.geographicMap([owner], () => options, const Stream.empty(), GroupAssetsBy.day),
      present.id,
    );
  });

  test('library origins all use the same presence rule, including trash and locked', () async {
    for (final visibility in [AssetVisibility.timeline, AssetVisibility.archive, AssetVisibility.locked]) {
      final present = await ctx.newRemoteAsset(
        ownerId: owner,
        visibility: visibility,
        isFavorite: true,
        type: AssetType.video,
      );
      await ctx.newRemoteAsset(ownerId: owner, visibility: visibility, isFavorite: true, type: AssetType.video);
      await ctx.newLocalAsset(checksum: present.checksum);
      final repo = ctx.db.timelineRepository;
      final query = switch (visibility) {
        AssetVisibility.timeline => repo.remote(owner, GroupAssetsBy.day),
        AssetVisibility.archive => repo.archived(owner, GroupAssetsBy.day),
        _ => repo.locked(owner, GroupAssetsBy.day),
      };
      await expectOnly(query, present.id);
      if (visibility == AssetVisibility.timeline) {
        await expectOnly(repo.video(owner, GroupAssetsBy.day), present.id);
        await expectOnly(repo.favorite(owner, GroupAssetsBy.day), present.id);
        await (ctx.db.remoteAssetEntity.update()..where((row) => row.id.equals(present.id))).write(
          RemoteAssetEntityCompanion(uploadedAt: Value(DateTime.now())),
        );
        await expectOnly(repo.recentlyAdded(owner, GroupAssetsBy.day), present.id);
      }
    }
    final trashed = await ctx.newRemoteAsset(ownerId: owner, deletedAt: DateTime.now());
    await ctx.newRemoteAsset(ownerId: owner, deletedAt: DateTime.now());
    await ctx.newLocalAsset(checksum: trashed.checksum);
    await expectOnly(ctx.db.timelineRepository.trash(owner, GroupAssetsBy.none), trashed.id);
  });

  test('memories and static viewer timelines drop missing copies and empty memories', () async {
    final present = await ctx.newRemoteAsset(ownerId: owner);
    final absent = await ctx.newRemoteAsset(ownerId: owner);
    await ctx.newLocalAsset(checksum: present.checksum);
    final memory = await ctx.newMemory(ownerId: owner);
    final hidden = await ctx.newMemory(ownerId: owner);
    await ctx.newMemoryAsset(memoryId: memory.id, assetId: present.id);
    await ctx.newMemoryAsset(memoryId: memory.id, assetId: absent.id);
    await ctx.newMemoryAsset(memoryId: hidden.id, assetId: absent.id);
    final memories = await ctx.db.memoryRepository.getAll(owner, onlyToday: false);
    expect(memories.map((m) => m.id), [memory.id]);
    expect(memories.single.assets.map((a) => a.id), [present.id]);
    expect(await ctx.db.memoryRepository.get(hidden.id), isNull);
    expect(await ctx.db.memoryRepository.getCount(), 1);
    final supplied = [present.toDto(), absent.toDto()];
    await expectOnly(ctx.db.timelineRepository.fromAssets(supplied, TimelineOrigin.folder), present.id);
    await expectOnly(ctx.db.timelineRepository.fromAssetsWithBuckets(supplied, TimelineOrigin.deepLink), present.id);
  });

  test('API filter rejects stale local IDs and preserves real local-only rows without checksums', () async {
    final local = await ctx.newLocalAsset(checksumOption: const .none());
    final absent = await ctx.newRemoteAsset(ownerId: owner);
    final filtered = await deviceAssets(ctx.db, [local.toDto(), absent.toDto(localId: 'stale-id')]);
    expect(filtered.map((a) => a.id), [local.id]);
  });

  test('an open memory snapshot loses a deleted phone copy and hides the empty memory', () async {
    final remote = await ctx.newRemoteAsset(ownerId: owner);
    final local = await ctx.newLocalAsset(checksum: remote.checksum);
    final memory = await ctx.newMemory(ownerId: owner);
    await ctx.newMemoryAsset(memoryId: memory.id, assetId: remote.id);
    final snapshot = await ctx.db.memoryRepository.getAll(owner, onlyToday: false);
    final container = ProviderContainer(overrides: [driftProvider.overrideWithValue(ctx.db)]);
    addTearDown(container.dispose);
    final provider = visibleMemorySnapshotProvider(snapshot);
    final removed = Completer<void>();
    container.listen(provider, (previous, next) {
      if (next.valueOrNull?.isEmpty == true && !removed.isCompleted) removed.complete();
    });
    expect((await container.read(provider.future)).single.assets.single.id, remote.id);
    await ctx.db.localAssetEntity.deleteWhere((row) => row.id.equals(local.id));
    await removed.future;
    expect(await container.read(provider.future), isEmpty);
  });

  test('upload previews and displayed count omit deleted phone rows without altering the upload queue', () async {
    final present = await ctx.newLocalAsset();
    final absent = await ctx.newLocalAsset();
    await ctx.db.localAssetEntity.deleteWhere((row) => row.id.equals(absent.id));
    final container = ProviderContainer(overrides: [driftProvider.overrideWithValue(ctx.db)]);
    addTearDown(container.dispose);
    final queue = pendingAlbumUploadsProvider('album');
    container.read(queue.notifier).enqueue([present.toDto(), absent.toDto()]);
    final visible = visiblePendingAlbumUploadsProvider('album');
    container.listen(visible, (_, next) {});
    expect((await container.read(visible.future)).map((p) => p.asset.id), [present.id]);
    expect(container.read(queue), hasLength(2));
  });
}
