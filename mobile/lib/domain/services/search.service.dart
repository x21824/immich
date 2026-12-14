import 'package:immich_mobile/data/db/main/database.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/search_result.model.dart';
import 'package:immich_mobile/extensions/asset_extensions.dart';
import 'package:immich_mobile/extensions/string_extensions.dart';
import 'package:immich_mobile/infrastructure/repositories/device_asset.dart';
import 'package:immich_mobile/infrastructure/repositories/search_api.repository.dart';
import 'package:immich_mobile/models/search/search_filter.model.dart';
import 'package:logging/logging.dart';

class SearchService {
  final _log = Logger("SearchService");
  final SearchApiRepository _searchApiRepository;

  final Drift _db;

  SearchService(this._searchApiRepository, this._db);

  Future<SearchResult?> search(SearchFilter filter, int page) async {
    try {
      final assets = <BaseAsset>[];
      int? nextPage = page;
      // Fill a visible page, scanning through server pages with no phone copies.
      do {
        final response = await _searchApiRepository.search(filter, nextPage!);
        if (response == null) return null;
        assets.addAll(await deviceAssets(_db, response.assets.items.map((e) => e.toDto()).toList()));
        nextPage = response.assets.nextPage?.toInt();
      } while (nextPage != null && assets.length < 100);
      return SearchResult(assets: assets, nextPage: nextPage);
    } catch (error, stackTrace) {
      _log.severe("Failed to search for assets", error, stackTrace);
    }
    return null;
  }
}
