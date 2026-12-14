import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/presentation/actions/action.widget.dart';
import 'package:immich_mobile/presentation/actions/delete.action.dart';
import 'package:immich_mobile/utils/action_button.utils.dart';

import '../../../unit/factories/remote_asset_factory.dart';

void main() {
  test('delete controls trade ordering slots and device deletion occupies the main bar', () {
    expect(ActionButtonType.delete.index, lessThan(ActionButtonType.deleteLocal.index));
    expect(ActionButtonBuilder.defaultViewerBottomBarButtons, contains(ActionButtonType.deleteLocal));
    expect(ActionButtonBuilder.defaultViewerBottomBarButtons, isNot(contains(ActionButtonType.delete)));
  });

  for (final onPhone in [true, false]) {
    testWidgets('viewer menu contains Trash only when device deletion occupies the main bar: $onPhone', (tester) async {
      final asset = RemoteAssetFactory.create(localId: onPhone ? 'local' : null);
      final actionContext = ActionButtonContext(
        asset: asset,
        isOwner: true,
        isArchived: false,
        isInLockedView: false,
        isStacked: false,
        currentAlbum: null,
        advancedTroubleshooting: false,
        source: .viewer,
      );
      var items = <Widget>[];
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Builder(
            builder: (context) {
              items = ActionButtonBuilder.buildViewerKebabMenu(actionContext, context);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      final actions = items.whereType<ActionMenuItem>().map((item) => item.action);
      expect(actions.whereType<DeleteAction>(), hasLength(onPhone ? 1 : 0));
      expect(actions.whereType<CleanupLocalAction>(), isEmpty);
    });
  }
}
