import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jobmanager_app/core/api.dart';
import 'package:jobmanager_app/core/filler.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// A stand-in for the claude command that prints [lines] and records what it was given.
  Future<(Filler, Directory)> fake(String lines) async {
    final dir = Directory.systemTemp.createTempSync('filler-test-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final exe = File('${dir.path}/claude')
      ..writeAsStringSync("#!/bin/sh\nprintf '%s\\n' \"\$@\" > ${dir.path}/args\ncat > ${dir.path}/in\ncat <<'X'\n$lines\nX\n");
    Process.runSync('chmod', ['+x', exe.path]);
    return (Filler(exe.path), dir);
  }

  final brief = {'model': 'sonnet', 'schema': {}, 'system': 'S', 'facts': {'phone': '12345'}, 'personal': 'pay', 'saved': <String>[]};
  Future<Json> go(Filler f, Directory d, [List<String>? seen]) => f.fill(brief, 'https://a.co/f', File('${d.path}/R.pdf')..createSync(), (t) => seen?.add(t), (_) async => false);

  test('it runs locked down, reports progress and returns the report', () async {
    final (f, d) = await fake('{"type":"assistant","message":{"content":[{"type":"tool_use","id":"a","name":"mcp__x__form_input","input":{"ref":"ref_1"}},{"type":"tool_use","id":"b","name":"mcp__x__form_input","input":{"ref":"ref_2"}}]}}\n'
        '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"a"},{"type":"tool_result","tool_use_id":"b","is_error":true}]}}\n'
        '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"c","name":"mcp__x__read_page","input":{}}]}}\n'
        '{"type":"result","structured_output":{"stopped":"ready"}}');
    final seen = <String>[];
    expect(await go(f, d, seen), {'stopped': 'ready', 'filled': 1}); // the refused one doesn't count
    expect(seen.last, 'Filling it in: 1 answer so far');
    final args = File('${d.path}/args').readAsStringSync();
    for (final a in ['--restricted', '--strict-mcp-config', 'dontAsk', '--settings', 'Read', 'mcp__claude-in-chrome__browser_batch']) {
      expect(args, contains(a));
    }
    expect(args, isNot(contains('12345'))); // other programs can read command lines
    expect(File('${d.path}/in').readAsStringSync(), contains('12345'));
  });

  test('carrying on continues the same conversation, and a new form starts another', () async {
    final (f, d) = await fake('{"type":"result","structured_output":{"stopped":"ready"}}');
    Future<(String, String)> run({bool carryOn = false}) async {
      await f.fill(brief, 'https://a.co/f', File('${d.path}/R.pdf')..createSync(), (_) {}, (_) async => false, carryOn: carryOn);
      final args = File('${d.path}/args').readAsLinesSync();
      final i = args.indexWhere((a) => a == '--resume' || a == '--session-id');
      return (args[i], args[i + 1]);
    }

    final first = await run(), more = await run(carryOn: true), other = await run();
    expect((first.$1, more), ('--session-id', ('--resume', first.$2)));
    expect((other.$1, other.$2 == first.$2), ('--session-id', false));
  });

  test('problems are explained', () async {
    var (f, d) = await fake('{"type":"result","is_error":true,"result":"You have hit your session limit"}');
    await expectLater(go(f, d), throwsA(isA<ApiError>().having((e) => e.message, 'message', contains('limit'))));
    (f, d) = await fake('{"type":"user","message":{"content":[{"type":"tool_result","content":"Browser extension is not connected."}]}}');
    await expectLater(go(f, d), throwsA(isA<ApiError>().having((e) => e.message, 'message', Filler.notConnected)));
  });

  test('the real command starts', () async {
    final dir = Directory.systemTemp.createTempSync('filler-live-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final real = {...brief, 'system': 'Call tabs_context_mcp once, then report.', 'schema': {'type': 'object', 'required': ['ok'], 'properties': {'ok': {'type': 'boolean'}}}};
    Object? got;
    try {
      got = await Filler.find()!.fill(real, 'https://a.co/f', File('${dir.path}/R.pdf')..createSync(), (_) {}, (_) async => false);
    } on ApiError catch (e) {
      got = e.message;
    }
    // ignore: avoid_print
    print('LIVE: $got');
  }, skip: Platform.environment['TEST_CLAUDE'] == null, timeout: const Timeout(Duration(minutes: 3)));

  test('a real form, left unsubmitted', () async {
    final real = jsonDecode(File(Platform.environment['TEST_BRIEF']!).readAsStringSync()) as Json;
    final filler = Filler.find()!;
    Future<Json> go(bool more) => filler.fill(real, real['url'] as String, File(Platform.environment['TEST_RESUME']!), (_) {}, (b) async {
      // ignore: avoid_print
      print('ASKED $b');
      return false;
    }, carryOn: more);
    // ignore: avoid_print
    print('REPORT ${jsonEncode(await go(false))}');
    filler.log!.copySync('${filler.log!.path}.first');
    // ignore: avoid_print
    print('AGAIN ${jsonEncode(await go(true))}');
    filler.forget();
  }, skip: Platform.environment['TEST_BRIEF'] == null, timeout: const Timeout(Duration(minutes: 9)));
}
