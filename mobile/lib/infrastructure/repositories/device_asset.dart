import 'package:drift/drift.dart';
import 'package:immich_mobile/constants/fork.dart';
import 'package:immich_mobile/data/db/main/database.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';

/// The single device-presence definition: a local row with the same checksum.
Expression<String> deviceLocalId(Drift db, Expression<String> checksum, {Expression<String>? localId}) =>
    subqueryExpression<String>(
      db.localAssetEntity.selectOnly()
        ..addColumns([db.localAssetEntity.id])
        ..where(
          localId == null
              ? db.localAssetEntity.checksum.equalsExp(checksum)
              : db.localAssetEntity.id.equalsExp(localId),
        )
        ..limit(1),
    );

Expression<bool> onDevice(Drift db, Expression<String> checksum) =>
    kOnlyShowOnDevice ? deviceLocalId(db, checksum).isNotNull() : const Constant(true);

/// Revisions also change when a checksum changes without changing the row count.
Stream<int> deviceAssetChanges(Drift db) {
  var revision = 0;
  final query = db.localAssetEntity.selectOnly()..addColumns([db.localAssetEntity.id.count()]);
  return query.watch().map((_) => revision++);
}

/// Apply the same definition to API results and externally supplied timelines.
/// Resolve local IDs again so stale DTO mappings cannot keep deleted files visible.
Future<List<BaseAsset>> deviceAssets(Drift db, List<BaseAsset> assets) async {
  if (!kOnlyShowOnDevice || assets.isEmpty) {
    return assets;
  }
  final result = <BaseAsset>[];
  // Bound the number of SQL parameters for large folder and memory timelines.
  for (var offset = 0; offset < assets.length; offset += 400) {
    final batch = assets.skip(offset).take(400).toList();
    final expressions = [
      for (final asset in batch)
        deviceLocalId(db, Variable<String>(asset.checksum), localId: asset is LocalAsset ? Variable(asset.id) : null),
    ];
    final row = await db.selectExpressions(expressions).getSingle();
    for (var i = 0; i < batch.length; i++) {
      final asset = batch[i];
      final localId = row.read(expressions[i]);
      if (localId == null) continue;
      if (asset is LocalAsset) {
        result.add(asset);
      } else if (asset is RemoteAsset) {
        result.add(asset.copyWith(localId: localId));
      }
    }
  }
  return result;
}
