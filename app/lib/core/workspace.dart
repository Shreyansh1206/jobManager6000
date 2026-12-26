import 'dart:io';

import 'api.dart';
import 'filler.dart';

/// Folders on this computer where Claude Code works on an assignment with you.
class Workspace {
  Workspace({required this.claude, required this.home});
  final String claude, home;

  /// Null on the phone, and on a computer without Claude Code.
  static Workspace? current;
  static Workspace? find() {
    final home = Platform.environment['HOME'], filler = Filler.current;
    return home == null || filler == null ? null : Workspace(claude: filler.claude, home: home);
  }

  Directory get root => Directory('$home/JobManager/work');

  /// The folder made earlier for this role and step, if there is one.
  Directory? made(int job, int? step) {
    if (!root.existsSync()) return null;
    final end = step == null ? '-$job' : '-$job-$step';
    for (final d in root.listSync().whereType<Directory>()) {
      if (d.path.endsWith(end) && File('${d.path}/.role').existsSync() == (step == null)) return d;
    }
    return null;
  }

  /// Writes the files. Anything already there is left alone.
  Directory create(Json brief, {required bool wholeRole}) {
    final name = brief['name'] as String;
    if (!RegExp(r'^[a-z0-9][a-z0-9-]*$').hasMatch(name)) throw const ApiError('The server gave a folder name that can\'t be used');
    final dir = Directory('${root.path}/$name');
    try {
      dir.createSync(recursive: true);
      for (final file in ['TASK.md', 'CLAUDE.md', '.gitignore']) {
        final f = File('${dir.path}/$file');
        if (!f.existsSync()) f.writeAsStringSync((brief['files'] as Map)[file] as String);
      }
      if (wholeRole) File('${dir.path}/.role').writeAsStringSync('');
    } on FileSystemException catch (e) {
      throw ApiError('Couldn\'t make the folder: ${e.osError?.message ?? e.message}');
    }
    return dir;
  }

  /// Claude Code keeps the chats of each folder under a name made from its path.
  bool started(Directory dir) {
    final chats = Directory('$home/.claude/projects/${dir.absolute.path.replaceAll(RegExp('[^A-Za-z0-9]'), '-')}');
    return chats.existsSync() && chats.listSync().any((f) => f.path.endsWith('.jsonl'));
  }

  /// What runs in the terminal: the chat from last time, or a new one that starts on the task. You're asked before commands run.
  List<String> command(Directory dir, String start) =>
      [claude, '--permission-mode', 'manual', if (started(dir)) '--continue' else start];

  Future<void> open(Directory dir, String start) async {
    // The shell stays open afterwards, so an error can be read and the folder used.
    final run = ['bash', '-c', '"\$@"; exec bash', 'work', ...command(dir, start)];
    for (final (program, args) in [
      ('gnome-terminal', ['--working-directory=${dir.path}', '--', ...run]),
      ('x-terminal-emulator', ['-e', ...run]),
    ]) {
      try {
        await Process.start(program, args, workingDirectory: dir.path, mode: ProcessStartMode.detached);
        return;
      } on ProcessException {
        continue;
      }
    }
    throw ApiError('No terminal could be opened. The folder is ready at ${dir.path}: open a terminal there and run claude');
  }
}
