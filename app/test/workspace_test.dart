import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jobmanager_app/core/api.dart';
import 'package:jobmanager_app/core/workspace.dart';

void main() {
  late Workspace work;
  setUp(() {
    final home = Directory.systemTemp.createTempSync('jobmanager');
    addTearDown(() => home.deleteSync(recursive: true));
    work = Workspace(claude: '/bin/claude', home: home.path);
  });
  Json brief(String name) => {'name': name, 'files': {'TASK.md': 'T', 'CLAUDE.md': 'C', '.gitignore': '.env'}};

  test('your changes are kept and each task finds its own folder', () {
    final step = work.create(brief('acme-app-2-7'), wholeRole: false);
    File('${step.path}/TASK.md').writeAsStringSync('mine');
    work.create(brief('acme-app-2-7'), wholeRole: false);
    expect(File('${step.path}/TASK.md').readAsStringSync(), 'mine');
    expect(work.made(7, null), isNull); // that 7 is a step
    expect(work.made(2, 7)!.path, step.path);
    final role = work.create(brief('acme-app-7'), wholeRole: true);
    expect(work.made(7, null)!.path, role.path);
    expect(work.made(3, 7), isNull);
  });

  test('a folder can only be made inside the work folder', () {
    for (final name in ['../x', 'a/b', '', '-x', '.x']) {
      expect(() => work.create(brief(name), wholeRole: false), throwsA(isA<ApiError>()));
    }
  });

  test('the chat from last time goes on', () {
    final dir = work.create(brief('acme-app-2-7'), wholeRole: false);
    expect(work.command(dir, 'Begin').last, 'Begin');
    File('${work.home}/.claude/projects/${dir.path.replaceAll(RegExp('[^A-Za-z0-9]'), '-')}/a.jsonl').createSync(recursive: true);
    expect(work.command(dir, 'Begin').last, '--continue');
  });

  test('a real terminal opens in the folder', () async {
    final fake = File('${work.home}/claude')..writeAsStringSync('#!/bin/sh\n{ pwd; printf "%s\\n" "\$@"; } > "\$(dirname "\$0")/said"\nkill -9 \$PPID\n');
    Process.runSync('chmod', ['+x', fake.path]);
    final real = Workspace(claude: fake.path, home: work.home), dir = real.create(brief('acme-app-2-7'), wholeRole: false);
    await real.open(dir, 'Start "this" \$HOME; now');
    final said = File('${work.home}/said');
    for (var i = 0; i < 100 && !(said.existsSync() && said.lengthSync() > 0); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(said.readAsLinesSync(), [dir.path, '--permission-mode', 'manual', 'Start "this" \$HOME; now']);
  }, skip: Platform.environment['TEST_TERMINAL'] == null);
}
