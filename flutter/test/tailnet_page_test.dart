import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/mobile/pages/tailnet_page.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('save a Headscale connection, toggle startup and edit without disconnecting', (tester) async {
    final state = <String, dynamic>{
      'configured': false, 'autoConnect': true, 'active': false, 'state': 'Off',
    };
    final calls = <Map<String, dynamic>>[];
    final stale = Completer<String?>();
    var delayPoll = false;
    Future<String?> request(Map<String, dynamic> args) async {
      if (args['op'] == 'status' && delayPoll) return stale.future;
      if (args['op'] != 'status') calls.add(args);
      switch (args['op']) {
        case 'save':
          state.addAll({'configured': true, 'active': true, 'state': 'Running',
            'control': args['control'], 'ip': '100.64.0.8'});
          break;
        case 'autoConnect':
          state['autoConnect'] = args['value'];
          break;
        case 'disconnect':
          state.addAll({'active': false, 'state': 'Off'});
          break;
      }
      return jsonEncode(state);
    }
    await tester.pumpWidget(MaterialApp(home: TailnetPage(request: request)));
    await tester.pumpAndSettle();
    delayPoll = true;
    await tester.pump(const Duration(seconds: 2));
    await tester.tap(find.text('Set up connection'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(DropdownButtonFormField<bool>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Custom Headscale').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save and connect'));
    await tester.pumpAndSettle();
    expect(find.text('Enter an HTTPS server URL'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField).first, 'https://headscale.example');
    await tester.enterText(find.byType(TextFormField).last, 'test-key');
    await tester.tap(find.text('Save and connect'));
    await tester.pumpAndSettle();
    expect(calls.last, {'op': 'save', 'control': 'https://headscale.example', 'authKey': 'test-key'});
    stale.complete('{"configured":false,"active":false,"state":"Off"}');
    delayPoll = false;
    await tester.pumpAndSettle();
    expect(find.text('Connected'), findsOneWidget);
    expect(find.text('100.64.0.8'), findsOneWidget);
    await tester.tap(find.text('Connect on app startup'));
    await tester.pumpAndSettle();
    expect(calls.last['op'], 'autoConnect');
    expect(state['autoConnect'], false);
    expect(find.text('Connected'), findsOneWidget);
    await tester.tap(find.text('https://headscale.example'));
    await tester.pumpAndSettle();
    expect(find.text('test-key'), findsNothing);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Connected'), findsOneWidget);
    await tester.tap(find.text('Disconnect'));
    await tester.pumpAndSettle();
    expect(find.text('Disconnected'), findsOneWidget);
    expect(find.text('https://headscale.example'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
