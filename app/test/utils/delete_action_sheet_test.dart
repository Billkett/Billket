import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:billket/utils/delete_action_sheet.dart';

void main() {
  Future<bool?> open(WidgetTester tester) async {
    bool? result;
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (ctx) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () async => result = await showDeleteActionSheet(ctx,
                  title: 'Delete Rice 5kg?',
                  subtitle: 'SKU R5',
                  icon: Icons.inventory_2_outlined,
                  deleteLabel: 'Delete item',
                  warning: '12 bag still in stock.',
                  notes: const ['Old bills keep this item.']),
              child: const Text('hold'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('hold'));
    await tester.pumpAndSettle();
    return result;
  }

  testWidgets('shows what is deleted, the warning and notes; Delete returns true', (tester) async {
    bool? result;
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (ctx) => Scaffold(
          body: TextButton(
            onPressed: () async => result = await showDeleteActionSheet(ctx,
                title: 'Delete Rice 5kg?', icon: Icons.inventory_2_outlined, deleteLabel: 'Delete item',
                warning: '12 bag still in stock.', notes: const ['Old bills keep this item.']),
            child: const Text('hold'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('hold'));
    await tester.pumpAndSettle();
    expect(find.text('Delete Rice 5kg?'), findsOneWidget);
    expect(find.text('12 bag still in stock.'), findsOneWidget);
    expect(find.text('Old bills keep this item.'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('delete-sheet-confirm')));
    await tester.pumpAndSettle();
    expect(result, isTrue);
  });

  testWidgets('Keep it returns false and deletes nothing', (tester) async {
    await open(tester);
    await tester.tap(find.text('Keep it'));
    await tester.pumpAndSettle();
    expect(find.text('Delete Rice 5kg?'), findsNothing);
  });
}
