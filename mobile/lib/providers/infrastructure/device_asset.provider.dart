import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/infrastructure/repositories/device_asset.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';

final deviceAssetChangesProvider = StreamProvider((ref) => deviceAssetChanges(ref.watch(driftProvider)));

final visibleRemoteAssetProvider = StreamProvider.autoDispose.family<RemoteAsset?, String>(
  (ref, id) => ref.watch(driftProvider).remoteAssetRepository.watch(id),
);
