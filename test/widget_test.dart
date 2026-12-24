import 'package:afin/view/home_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('Dashboard permite rolar ate o backup em tela baixa',
      (tester) async {
    var calls = 0;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: DashboardTab(
      resumoFuture: Future.value({'totalReceber': 123.45}),
      lancamentosMesFuture: Future.value([]),
      lancamentosProximoMesFuture: Future.value([]),
      onSync: () async {
        calls++;
      },
      onRestore: () async {},
    ))));
    await tester.pumpAndSettle();
    expect(find.textContaining('123,45'), findsOneWidget);
    final button = find.text('Criar Backup Compactado');
    await tester.drag(find.byType(ListView).first, const Offset(0, -450));
    await tester.pumpAndSettle();
    await tester.tap(button);
    expect(calls, 1);
  });
}
