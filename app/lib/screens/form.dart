import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/api.dart';
import '../core/browser.dart';
import '../core/session.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';

/// On a computer: the form opens in your browser, and you say whether you submitted it.
Future<void> openForm(BuildContext context, Session session, Json job, String url, int? step) async {
  await openLink(context, url);
  if (!context.mounted) return;
  final yes = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Did you submit it?', style: T.h2),
      content: Text('The form is open in your browser. To have it filled in for you, open it on your phone instead.', style: T.body),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Not yet')),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Yes, I submitted it')),
      ],
    ),
  );
  if (yes == true && context.mounted) await submitted(context, session, job, step);
}

Future<bool> submitted(BuildContext context, Session session, Json job, int? step) {
  final (to, what, done) = step == null ? ('jobs/${job['id']}/decide', 'applied', 'Marked as applied') : ('steps/$step', 'done', 'Step done');
  return attempt(context, () => session.act(to, {'action': what}), done);
}

/// A company's application form, filled in as far as possible. You check it, finish it and submit it on the page itself.
class FormScreen extends StatefulWidget {
  const FormScreen({super.key, required this.session, required this.job, required this.url, this.step});
  final Session session;
  final Json job;
  final String url;

  /// The step this form belongs to, when a company asked for it after you applied.
  final int? step;
  @override
  State<FormScreen> createState() => _FormScreenState();
}

class _FormScreenState extends State<FormScreen> {
  final browser = FormBrowser.make();
  late final Widget page = browser.view();
  late String host = Uri.parse(widget.url).host;
  String script = '';
  List<int>? resume;
  String status = 'Opening the form';
  List<String> checks = [];
  bool busy = true, filled = false, asking = false, asked = false;
  Timer? watch;

  String get path => 'jobs/${widget.job['id']}';

  @override
  void initState() {
    super.initState();
    start();
  }

  @override
  void dispose() {
    watch?.cancel();
    super.dispose();
  }

  void show(String text, {bool working = false}) {
    if (mounted) {
      setState(() {
        status = text;
        busy = working;
      });
    }
  }

  /// Makes sure the script is on the page, which forgets it whenever it loads afresh.
  Future<dynamic> run(String expression) async {
    if (await browser.eval('!!window.__jm') != true) await browser.eval('(() => {$script; return 1})()');
    return browser.eval(expression);
  }

  Future<void> start() async {
    script = await rootBundle.loadString('assets/fill.js');
    try {
      await browser.open(widget.url);
      resume = await widget.session.api!.file('$path/resume');
      browser.upload = await keepResume(resume!, widget.session.summary['my_name'] as String?);
    } on ApiError catch (e) {
      checks = ['Your resume couldn\'t be loaded (${e.message}), so attach it yourself.'];
    }
    var moved = false;
    for (var i = 0; i < 30 && mounted; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 700));
      if (!mounted) return;
      try {
        final fields = (await run('__jm.scan()') as List).cast<Json>();
        if (fields.where((f) => f['kind'] != 'file').length >= 2) return await fill();
        if (Uri.parse(await browser.address()).host == 'accounts.google.com') {
          return show('This form needs a Google sign-in, which Google doesn\'t allow inside apps. Open it in your browser with the button at the top.');
        }
        final inner = await run('__jm.inner()') as String;
        if (inner.isNotEmpty && !moved) {
          moved = true;
          await browser.open(inner);
        }
      } catch (_) {
        // The page is still loading.
      }
    }
    show('No form on this page yet. Go to the form, then tap Fill.');
  }

  Future<void> fill() async {
    show('Filling in your details', working: true);
    try {
      host = Uri.parse(await browser.address()).host;
      final fields = (await run('__jm.scan()') as List).cast<Json>();
      if (fields.isEmpty) return show('No form on this page yet. Go to the form, then tap Fill.');
      final done = <int>{};
      Future<void> put(Json answer) async => done.addAll((await run('__jm.fill(${jsonEncode(answer['answers'])})') as List).cast<int>());

      final first = await widget.session.api!.post('$path/fill', {'fields': fields}) as Json;
      await put(first);
      filled = true;
      final todo = (first['todo'] as List).cast<int>();
      String? problem;
      if (todo.isNotEmpty) {
        show('Writing ${todo.length == 1 ? 'one more answer' : '${todo.length} more answers'}', working: true);
        try {
          final rest = await widget.session.api!.post('$path/fill', {
            'fields': [for (final f in fields) if (todo.contains(f['id'])) f],
            'write': true,
          }, timeout: const Duration(minutes: 3)) as Json;
          await put(rest);
          checks = [...checks, for (final w in rest['warnings'] as List) 'Check this: $w'];
        } on ApiError catch (e) {
          problem = e.message;
        }
      }
      final attached = resume != null && await run('__jm.attach(${jsonEncode(base64Encode(resume!))}, ${jsonEncode(resumeName)})') == true;
      final left = [for (final f in fields) if (f['filled'] != true && f['kind'] != 'file' && !done.contains(f['id'])) f['id'] as int];
      await run('__jm.leave(${jsonEncode(left)})');
      show([
        'Filled ${done.length}${attached ? ' and attached your resume' : ''}.',
        left.isEmpty ? 'Check everything, then submit.' : '${left.length} left for you, marked in yellow.',
        ?problem,
      ].join(' '));
      watch ??= Timer.periodic(const Duration(seconds: 2), (_) => look());
      widget.session.refresh(lists: true).ignore();
    } on ApiError catch (e) {
      show(e.message);
    } catch (_) {
      show('The page changed while it was being filled. Tap Fill to try again.');
    }
  }

  String get resumeName => '${(widget.session.summary['my_name'] as String? ?? 'My').replaceAll(RegExp(r'[^A-Za-z0-9]+'), '_')}_Resume.pdf';

  /// Notices the company's "thank you for applying" page.
  Future<void> look() async {
    if (asking || asked || busy) return;
    try {
      if (await run('__jm.submitted()') == true && mounted && !asked) {
        asked = true;
        await confirm('It looks like it went through');
      }
    } catch (_) {
      // Between pages.
    }
  }

  /// Returns whether you submitted it. Nothing is marked as applied without your word.
  Future<void> confirm(String title, {bool leaving = false}) async {
    if (asking) return;
    asking = true;
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title, style: T.h2),
        content: Text(widget.step == null ? 'Mark it as applied and start following its status?' : 'This step will be marked as done.', style: T.body),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(leaving ? 'No, just leave' : 'Not yet')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(widget.step == null ? 'Yes, I applied' : 'Yes, it\'s done')),
        ],
      ),
    );
    asking = false;
    if (yes == null || !mounted) return;
    if (yes && !await submitted(context, widget.session, widget.job, widget.step)) return;
    if (!mounted || (!yes && !leaving)) return;
    setState(() => filled = false);
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: !filled,
        onPopInvokedWithResult: (popped, _) {
          if (!popped) confirm('Did you submit it?', leaving: true);
        },
        child: Scaffold(
          appBar: AppBar(
            title: Text(host, style: T.small, overflow: TextOverflow.ellipsis),
            actions: [
              IconButton(
                  tooltip: 'Open in your browser',
                  icon: const Icon(Icons.open_in_new, size: 20),
                  onPressed: () => openLink(context, widget.url)),
            ],
          ),
          body: Column(children: [
            if (busy) const LinearProgressIndicator(minHeight: 2),
            Expanded(child: page),
            Container(
              width: double.infinity,
              decoration: const BoxDecoration(color: C.surface, border: Border(top: BorderSide(color: C.line))),
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                    for (final c in checks.take(3)) Warn(c),
                    Text(status, style: T.small.copyWith(color: C.text2)),
                    const SizedBox(height: 8),
                    Row(children: [
                      OutlinedButton(onPressed: busy ? null : fill, child: const Text('Fill')),
                      const SizedBox(width: 10),
                      Expanded(child: FilledButton(onPressed: () => confirm('Did you submit it?'), child: const Text('I\'ve submitted it', maxLines: 1))),
                    ]),
                  ]),
                ),
              ),
            ),
          ]),
        ),
      );
}
