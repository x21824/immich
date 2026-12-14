import 'dart:async';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/memory.model.dart';
import 'package:immich_mobile/domain/services/memory.service.dart';
import 'package:immich_mobile/infrastructure/repositories/device_asset.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/device_asset.provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';

// MemoryPage receives a snapshot from its route. Recheck that snapshot when
// phone rows change so its custom pager follows the same rule as timelines.
final visibleMemorySnapshotProvider = FutureProvider.autoDispose.family<List<Memory>, List<Memory>>((
  ref,
  memories,
) async {
  ref.watch(deviceAssetChangesProvider);
  final db = ref.watch(driftProvider);
  final visible = await Future.wait(
    memories.map(
      (memory) async => memory.copyWith(assets: (await deviceAssets(db, memory.assets)).cast<RemoteAsset>()),
    ),
  );
  return visible.where((memory) => memory.assets.isNotEmpty).toList();
});

final memoryLaneProvider = FutureProvider.autoDispose<List<Memory>>((ref) {
  ref.watch(deviceAssetChangesProvider);
  final (userId, enabled) = ref.watch(currentUserProvider.select((user) => (user?.id, user?.memoryEnabled ?? true)));
  if (userId == null || !enabled) {
    return const [];
  }

  final now = DateTime.now();
  final nextMidnight = DateTime(now.year, now.month, now.day + 1);
  final timer = Timer(nextMidnight.difference(now) + const Duration(seconds: 5), ref.invalidateSelf);
  ref.onDispose(timer.cancel);

  final service = MemoryService(ref.watch(driftProvider).memoryRepository);
  return service.getMemoryLane(userId);
});

final allMemoriesProvider = FutureProvider.autoDispose.family<List<Memory>, bool>((ref, onlyFavorites) {
  ref.watch(deviceAssetChangesProvider);
  final (userId, enabled) = ref.watch(currentUserProvider.select((user) => (user?.id, user?.memoryEnabled ?? true)));
  if (userId == null || !enabled) {
    return const [];
  }

  final service = MemoryService(ref.watch(driftProvider).memoryRepository);
  return service.getAll(userId, onlyFavorites: onlyFavorites);
});
