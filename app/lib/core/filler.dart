import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import 'api.dart';

/// Claude on this computer, working in your browser through the Claude extension: filling in forms, or a task you gave it.
///
/// It has browser tools only, and assets/guard.py checks each action before it happens. What the guard doesn't allow is refused,
/// so if it can't run, nothing happens. Pressing submit isn't allowed, and for buttons such as Save you're asked first.
class Filler {
  Filler(this.claude, {this.log});
  final String claude;

  /// Where the last run is recorded, to find out what went wrong. It stays on this computer.
  final File? log;

  /// Set when this computer has Claude Code. Null on the phone, which fills forms in by itself.
  static Filler? current;

  static Filler? find() {
    if (!Platform.isLinux) return null;
    final home = Platform.environment['HOME'] ?? '';
    for (final dir in ['$home/.local/bin', ...(Platform.environment['PATH'] ?? '').split(':')]) {
      if (dir.startsWith('/') && File('$dir/claude').existsSync()) return Filler('$dir/claude', log: File('$home/.local/state/jobmanager/last-browser-run.jsonl'));
    }
    return null;
  }

  static const notConnected = 'Your browser isn\'t connected to Claude. Open the Claude extension in your browser, sign in with the same account as Claude Code, then try again.';

  /// The guard refuses these anyway. Not offering them keeps Claude from trying.
  static const _unused = [
    'browser_batch', 'javascript_tool', 'gif_creator', 'upload_image', 'read_console_messages', 'read_network_requests', 'resize_window', 'tabs_close_mcp', //
  ];

  /// The last run's conversation. Only that one can still reach the tab it opened.
  String? _session;
  bool get canCarryOn => _session != null;

  /// Deletes the last run's conversation, which holds your details.
  void forget() {
    final id = _session, projects = Directory('${Platform.environment['HOME']}/.claude/projects');
    _session = null;
    if (id == null || !projects.existsSync()) return;
    for (final d in projects.listSync().whereType<Directory>()) {
      final f = File('${d.path}/$id.jsonl');
      if (f.existsSync()) f.deleteSync();
    }
  }

  Process? _process;
  bool _stopped = false;

  void stop() {
    _stopped = true;
    _process?.kill();
  }

  /// Works on the page at [url] and returns Claude's report. [brief] is what the server gave for this role.
  /// With [carryOn] it continues in the tab from the last run. [allow] is asked before a button is pressed that could change something.
  Future<Json> fill(Json brief, String url, File resume, void Function(String) progress, Future<bool> Function(String button) allow, {bool carryOn = false}) async {
    _stopped = false;
    if (!carryOn) forget();
    carryOn = canCarryOn;
    final session = _session ??= File('/proc/sys/kernel/random/uuid').readAsStringSync().trim();
    final run = await Directory.systemTemp.createTemp('jobmanager-form-'); // readable by you only
    Timer? asking;
    IOSink? record;
    try {
      final guard = File('${run.path}/guard.py')..writeAsStringSync(await rootBundle.loadString('assets/guard.py'));
      File('${run.path}/guard.json').writeAsStringSync(jsonEncode({'url': url, 'resume': resume.path, 'personal': brief['personal'], 'saved': brief['saved'], 'carry_on': carryOn}));
      final hook = [
        {
          'matcher': '',
          'hooks': [
            {'type': 'command', 'command': 'python3 -I ${guard.path} ${run.path}', 'timeout': 330},
          ],
        },
      ];
      final settings = File('${run.path}/settings.json')..writeAsStringSync(jsonEncode({'hooks': {'PreToolUse': hook, 'PostToolUse': hook}}));
      if (_stopped) throw const ApiError('Stopped');
      final p = _process = await Process.start(
        claude,
        [
          '-p', '--chrome', '--restricted', '--strict-mcp-config', //
          '--tools', 'Read', // a file can only be uploaded if it may be read; the guard refuses reading itself
          '--disallowedTools', _unused.map((t) => 'mcp__claude-in-chrome__$t').join(','), '--permission-mode', 'dontAsk', '--disable-slash-commands', //
          carryOn ? '--resume' : '--session-id', session, '--model', brief['model'] as String, '--effort', 'medium', '--settings', settings.path,
          '--json-schema', jsonEncode(brief['schema']), '--system-prompt', brief['system'] as String, '--output-format', 'stream-json', '--verbose',
        ],
        workingDirectory: resume.parent.path, // only files in here can be uploaded
        // A stray API key would bill the API instead of using your plan.
        environment: {for (final e in Platform.environment.entries) if (!const {'ANTHROPIC_API_KEY', 'ANTHROPIC_AUTH_TOKEN', 'ANTHROPIC_PROFILE'}.contains(e.key)) e.key: e.value},
        includeParentEnvironment: false,
      );
      final errors = p.stderr.transform(const Utf8Decoder(allowMalformed: true)).join();
      p.stdin.add(utf8.encode(jsonEncode({if (carryOn) 'now': 'Carry on in the tab that is still open', 'address': url, 'resume_file': resume.path, 'facts': brief['facts']})));
      unawaited(p.stdin.close().then((_) {}, onError: (Object _) {}));
      if (log != null) {
        log!.parent.createSync(recursive: true);
        log!.writeAsStringSync('');
        Process.runSync('chmod', ['600', log!.path]); // it holds your details
        record = log!.openWrite();
      }
      final limit = Timer(const Duration(minutes: 30), p.kill);
      final asked = <String>{};
      asking = Timer.periodic(const Duration(milliseconds: 300), (_) async {
        for (final f in run.listSync().whereType<File>()) {
          final name = f.uri.pathSegments.last;
          if (!name.startsWith('ask-') || !name.endsWith('.json') || !asked.add(name)) continue;
          final ok = await allow((jsonDecode(f.readAsStringSync()) as Json)['button'] as String);
          if (!run.existsSync()) return; // it ended meanwhile
          final answer = File('${run.path}/${name.replaceFirst('ask', 'answer')}.new')..writeAsStringSync(jsonEncode({'ok': ok}), flush: true);
          answer.renameSync(answer.path.replaceFirst(RegExp(r'\.new$'), ''));
        }
      });
      Json? result;
      final tried = <String, String>{}, entered = <String>{}; // counted here, because Claude's own count can be wrong
      var offline = false;
      try {
        await for (final line in p.stdout.transform(const Utf8Decoder(allowMalformed: true)).transform(const LineSplitter())) {
          record?.writeln(line);
          final Json event;
          try {
            event = jsonDecode(line) as Json;
          } on FormatException {
            continue;
          }
          if (event['type'] == 'result') result = event;
          final content = event['message'] is Map ? (event['message'] as Map)['content'] : null;
          if (content is! List) continue;
          for (final part in content.whereType<Json>()) {
            if (part['type'] == 'tool_result' && jsonEncode(part['content']).contains('extension is not connected')) {
              offline = true;
              p.kill();
            }
            if (part['type'] == 'tool_result' && part['is_error'] != true) {
              if (tried[part['tool_use_id']] case final String field) entered.add(field);
            }
            if (part['type'] != 'tool_use') continue;
            final tool = (part['name'] as String).split('__').last, action = (part['input'] as Map)['action'];
            if (tool == 'form_input' || action == 'type') tried['${part['id']}'] = '${(part['input'] as Map)['ref'] ?? part['id']}';
            progress(switch (tool) {
              'navigate' => 'Opening the page',
              'file_upload' => 'Attaching your resume',
              'StructuredOutput' => 'Finishing up',
              _ => entered.isEmpty ? 'Reading the page' : 'Filling it in: ${entered.length} ${entered.length == 1 ? 'answer' : 'answers'} so far',
            });
          }
        }
      } finally {
        limit.cancel();
      }
      await p.exitCode;
      if (offline) throw const ApiError(notConnected);
      if (_stopped) throw const ApiError('Stopped. Whatever was filled in is still in your browser.');
      if (result?['structured_output'] case final Json report) return {...report, 'filled': entered.length};
      if (result == null) _session = null; // it may not have been kept
      final said = '${result?['result'] ?? ''} ${await errors}'.toLowerCase();
      if (said.contains('limit')) throw const ApiError('Your Claude plan\'s limit is used up for now. Try again later.');
      if (said.contains('login') || said.contains('log in')) throw const ApiError('Claude Code on this computer is signed out. Run "claude" in a terminal and sign in.');
      throw const ApiError('Claude stopped before finishing. Check the form in your browser, or try again.');
    } on ProcessException {
      throw const ApiError('Claude Code couldn\'t be started on this computer');
    } finally {
      asking?.cancel();
      await record?.close();
      _process = null;
      run.deleteSync(recursive: true);
    }
  }
}
