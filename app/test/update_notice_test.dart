import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tucson_app/ui/update_notice.dart';

void main() {
  testWidgets('a new build: a visible tab offers to reload, a hidden one reloads by itself', (tester) async {
    var newer = false, reloads = 0;
    await tester.pumpWidget(ProviderScope(
      overrides: [
        updateCheckProvider.overrideWithValue(() async => newer),
        reloadProvider.overrideWithValue(() => reloads++),
      ],
      child: const MaterialApp(home: UpdateNotice(child: Text('plan'))),
    ));
    await tester.pump(const Duration(minutes: 11));
    await tester.pump();
    expect(find.text('TUCSON was updated'), findsNothing);
    newer = true;
    await tester.pump(const Duration(minutes: 10));
    await tester.pump();
    expect(find.text('TUCSON was updated'), findsOneWidget);
    expect(reloads, 0);
    await tester.tap(find.text('Reload'));
    expect(reloads, 1);
    for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    expect(reloads, 2);
    for (final s in [AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    await tester.pumpWidget(const SizedBox());
  });
}
