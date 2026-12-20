import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/api.dart';
import '../core/browser.dart';
import '../core/filler.dart';
import '../core/session.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'form.dart';

/// Asks where to go and what to do there. Looks for the address when a step came without one.
Future<({String url, String task})?> askForTask(BuildContext context, Session session, Json job, [Json? step]) =>
    showDialog(context: context, builder: (_) => _AskTask(session, job, step));

class _AskTask extends StatefulWidget {
  const _AskTask(this.session, this.job, this.step);
  final Session session;
  final Json job;
  final Json? step;
  @override
  State<_AskTask> createState() => _AskTaskState();
}

class _AskTaskState extends State<_AskTask> {
  late final link = TextEditingController(text: widget.step?['url'] as String? ?? '');
  late final task = TextEditingController(text: [widget.step?['title'], widget.step?['detail']].whereType<String>().where((t) => t.isNotEmpty).join('. '));
  bool looking = false;
  String? problem, why;

  @override
  void initState() {
    super.initState();
    if (widget.step != null && link.text.isEmpty) find();
  }

  @override
  void dispose() {
    link.dispose();
    task.dispose();
    super.dispose();
  }

  Future<void> find() async {
    setState(() {
      looking = true;
      problem = why = null;
    });
    String? found, reason;
    try {
      final r = await widget.session.api!.post('jobs/${widget.job['id']}/link', {'step_id': widget.step?['id']}, timeout: const Duration(minutes: 3)) as Json;
      found = r['url'] as String;
      reason = r['why'] as String;
    } on ApiError {
      // You can still paste it.
    }
    if (!mounted) return;
    setState(() {
      looking = false;
      if (link.text.isNotEmpty) return; // you were faster
      link.text = found ?? '';
      link.text.isEmpty ? problem = 'It couldn\'t be found. Paste the link yourself.' : why = '$reason. Check that it\'s the right site before you start.';
    });
  }

  void go() {
    final url = Uri.tryParse(link.text.trim());
    if (url == null || url.scheme != 'https' || !url.host.contains('.')) return setState(() => problem = 'Paste the full link, starting with https://');
    if (url.host == 'linkedin.com' || url.host.endsWith('.linkedin.com')) {
      return setState(() => problem = 'LinkedIn doesn\'t allow automated help and could restrict your account, so do that one yourself.');
    }
    Navigator.pop(context, (url: url.toString(), task: task.text.trim()));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Do it in the browser', style: T.h2),
        content: SizedBox(
          width: 480,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              const SizedBox(height: 6),
              TextField(
                  controller: task,
                  minLines: 2,
                  maxLines: 6,
                  decoration: const InputDecoration(labelText: 'What to do', hintText: 'Fill in this form, update my profile, check my status…')),
              const SizedBox(height: 14),
              TextField(controller: link, onSubmitted: (_) => go(), decoration: const InputDecoration(labelText: 'Link')),
              if (looking) ...[
                const SizedBox(height: 10),
                const LinearProgressIndicator(minHeight: 2),
                const SizedBox(height: 6),
                const Text('Looking for their site. You can paste the link instead.', style: T.small),
              ] else
                TextButton(onPressed: () { link.clear(); find(); }, child: const Text('Find the link for me')),
              if (why != null) Text(why!, style: T.small),
              if (problem != null) Warn(problem!),
              const SizedBox(height: 8),
              const Text('If the site needs an account, sign in to it in your browser first.', style: T.small),
            ]),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: go, child: const Text('Start')),
        ],
      );
}

/// Claude works in your browser while this shows how far it is. You finish and submit there.
class FillInBrowserScreen extends StatefulWidget {
  const FillInBrowserScreen({super.key, required this.session, required this.job, required this.url, this.step, this.task = ''});
  final Session session;
  final Json job;
  final String url;
  final int? step;

  /// What to do there. Empty for filling in an application form.
  final String task;
  @override
  State<FillInBrowserScreen> createState() => _FillInBrowserScreenState();
}

class _FillInBrowserScreenState extends State<FillInBrowserScreen> {
  final filler = Filler.current!;
  bool busy = false;
  String status = '';
  String? problem;
  String? button;
  Completer<bool>? answer;
  Json? report;
  List<String> checks = [];
  final answers = <String, TextEditingController>{};

  String get path => 'jobs/${widget.job['id']}';

  @override
  void initState() {
    super.initState();
    start();
  }

  @override
  void dispose() {
    if (busy) filler.stop();
    filler.forget();
    reply(false);
    for (final c in answers.values) {
      c.dispose();
    }
    super.dispose();
  }

  /// Whether an open question can be answered by typing here.
  static bool typed(String question) => !RegExp('captcha|photo|upload|\\bfile\\b|attach|consent|agree', caseSensitive: false).hasMatch(question);

  /// Claude wants to press a button that could change something.
  Future<bool> allow(String name) {
    if (!mounted) return Future.value(false);
    final wait = Completer<bool>();
    setState(() {
      button = name;
      answer = wait;
    });
    return wait.future;
  }

  void reply(bool ok) {
    answer?.complete(ok);
    answer = null;
    button = null;
  }

  Future<void> start({bool carryOn = false}) async {
    setState(() {
      busy = true;
      problem = null;
      report = null;
      checks = [];
      status = 'Getting your details ready';
    });
    try {
      final api = widget.session.api!;
      final brief = await api.post('$path/form', {'task': widget.task, 'step_id': widget.step, 'url': widget.url}) as Json;
      final resume = await keepResume(await api.file('$path/resume'), widget.session.summary['my_name'] as String?);
      if (!mounted) return;
      setState(() => status = 'Connecting to your browser');
      final done = await filler.fill(brief, widget.url, resume, (text) {
        if (mounted) setState(() => status = text);
      }, allow, carryOn: carryOn);
      var warnings = <String>[];
      if ((done['written'] as List).isNotEmpty) {
        try {
          warnings = ((await api.post('$path/form/check', {'written': done['written']}) as Json)['warnings'] as List).cast<String>();
        } on ApiError {
          warnings = ['the written answers couldn\'t be checked against your facts, so read them closely'];
        }
      }
      if (!mounted) return;
      setState(() {
        report = done;
        checks = warnings;
        for (final q in (done['left'] as List).cast<String>().where(typed)) {
          answers.putIfAbsent(q, TextEditingController.new);
        }
      });
    } on ApiError catch (e) {
      if (mounted) setState(() => problem = e.message);
    }
    if (mounted) {
      setState(() {
        busy = false;
        reply(false);
      });
    }
    widget.session.refresh(lists: true).ignore();
  }

  Future<void> keep() async {
    final given = {for (final e in answers.entries) if (e.value.text.trim().isNotEmpty) e.key: e.value.text.trim()};
    if (given.isEmpty) return say(context, 'Type an answer first');
    final saved = await attempt(context, () async {
      for (final e in given.entries) {
        await widget.session.act('$path/answer', {'question': e.key, 'answer': e.value});
      }
    });
    if (saved && mounted) await start(carryOn: true);
  }

  Future<void> finish() async {
    if (widget.task.isNotEmpty && widget.step == null) return Navigator.pop(context);
    if (await submitted(context, widget.session, widget.job, widget.step) && mounted) Navigator.pop(context);
  }

  static const _titles = {
    'ready': 'Ready for you to check',
    'done': 'Finished',
    'sign_in': 'You need to sign in first',
    'captcha': 'There\'s a check only you can pass',
    'no_form': 'The page wasn\'t what was expected',
    'stuck': 'It needs your help',
  };

  @override
  Widget build(BuildContext context) {
    final r = report;
    final left = (r?['left'] as List? ?? const []).cast<String>();
    final note = r?['note'] as String? ?? '', found = r?['found'] as String? ?? '';
    final filled = r?['filled'] as int? ?? 0;
    return Scaffold(
      appBar: AppBar(title: Text(widget.task.isEmpty ? 'Fill in browser' : 'In your browser')),
      body: ListView(padding: const EdgeInsets.all(20), children: [
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${widget.job['company'] ?? ''}: ${widget.job['title'] ?? ''}', style: T.small),
              Text(Uri.parse(widget.url).host, style: T.small),
              if (widget.task.isNotEmpty) Text(widget.task, style: T.small.copyWith(color: C.text2), maxLines: 3, overflow: TextOverflow.ellipsis),
              const SizedBox(height: 16),
              Panel(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  if (busy && button != null) ...[
                    Text('Press “$button”?', style: T.h2),
                    const SizedBox(height: 6),
                    const Text('Claude wants to press this button on the page. Check the page in your browser if you\'re not sure what it does.', style: T.body),
                    const SizedBox(height: 12),
                    Wrap(spacing: 8, runSpacing: 8, children: [
                      FilledButton(onPressed: () => setState(() => reply(true)), child: const Text('Allow')),
                      OutlinedButton(onPressed: () => setState(() => reply(false)), child: const Text('Don\'t allow')),
                    ]),
                  ] else if (busy) ...[
                    Text(status, style: T.h2),
                    const SizedBox(height: 12),
                    const LinearProgressIndicator(minHeight: 2),
                    const SizedBox(height: 12),
                    const Text('Leave that tab alone while this runs. Nothing gets submitted, and you\'re asked before anything is saved.', style: T.small),
                  ] else if (r != null) ...[
                    Text(_titles[r['stopped']] ?? 'Finished', style: T.h2),
                    const SizedBox(height: 6),
                    Text(
                        [
                          if (filled > 0) '$filled ${filled == 1 ? 'answer' : 'answers'} filled in.',
                          if (note.isNotEmpty) note,
                          if (r['stopped'] == 'ready') 'Check everything in your browser, then submit it there.',
                        ].join(' '),
                        style: T.body),
                    for (final c in checks) Warn('Check this: $c'),
                  ] else
                    Warn(problem ?? 'It didn\'t finish'),
                  const SizedBox(height: 16),
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    if (busy)
                      OutlinedButton(onPressed: filler.stop, child: const Text('Stop'))
                    else ...[
                      if (r != null) FilledButton(onPressed: finish, child: Text(widget.task.isEmpty ? 'I\'ve submitted it' : widget.step == null ? 'Done' : 'Mark step done')),
                      OutlinedButton(onPressed: () => start(carryOn: filler.canCarryOn), child: Text(filler.canCarryOn ? 'Carry on' : 'Try again')),
                      OutlinedButton(onPressed: () => openLink(context, widget.url), child: const Text('Open it myself')),
                    ],
                  ]),
                ]),
              ),
              if (found.isNotEmpty) ...[
                const Heading('What their site says'),
                Panel(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    SelectableText(found, style: T.body),
                    const SizedBox(height: 12),
                    OutlinedButton(
                        onPressed: () => attempt(context, () => widget.session.act('$path/update', {'text': 'Their site says: $found'}), 'Added. The status and next steps will follow'),
                        child: const Text('Add to this role')),
                  ]),
                ),
              ],
              if (left.isNotEmpty) ...[
                const Heading('Left for you'),
                Panel(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const Text('Type what you want filled in and it goes into the form that\'s open. Answers are saved for later forms too. You can also answer in your browser.', style: T.small),
                    for (final q in left.where((q) => !typed(q))) Padding(padding: const EdgeInsets.only(top: 12), child: Text('$q (in your browser)', style: T.body)),
                    for (final q in left.where(typed))
                      Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(q, style: T.body),
                          const SizedBox(height: 6),
                          TextField(controller: answers[q], minLines: 1, maxLines: 4, decoration: const InputDecoration(hintText: 'Your answer')),
                        ]),
                      ),
                    const SizedBox(height: 12),
                    OutlinedButton(onPressed: keep, child: const Text('Save and fill in')),
                  ]),
                ),
              ],
            ]),
          ),
        ),
      ]),
    );
  }
}
