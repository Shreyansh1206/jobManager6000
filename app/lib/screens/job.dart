import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/api.dart';
import '../core/browser.dart';
import '../core/filler.dart';
import '../core/workspace.dart';
import '../core/session.dart';
import '../ui/role.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'ask.dart';
import 'drafts.dart';
import 'fill_browser.dart';
import 'work.dart';
import 'form.dart';

class JobScreen extends StatefulWidget {
  const JobScreen({super.key, required this.session, required this.id});
  final Session session;
  final int id;
  @override
  State<JobScreen> createState() => _JobScreenState();
}

/// Icons for what the server suggests doing with a role.
const moveIcons = {
  'draft': Icons.drafts_outlined,
  'fill': Icons.edit_document,
  'other_form': Icons.travel_explore,
  'link': Icons.open_in_new,
  'update': Icons.add_comment_outlined,
  'follow_up': Icons.schedule_send_outlined,
  'email': Icons.mail_outlined,
  'prepare': Icons.edit_note,
  'dm': Icons.chat_outlined,
  'self': Icons.person_outline,
  'applied': Icons.check,
  'skip': Icons.close,
  'new': Icons.undo,
};
const moveDone = {
  'email': 'Writing a draft for you to check',
  'prepare': 'Preparing your application',
  'dm': 'Writing a DM for you to send',
  'follow_up': 'Writing a follow-up for you to check',
  'self': 'Moved to Working on',
  'applied': 'Marked as applied',
  'skip': 'Put away',
  'new': 'Moved back to the list',
};

class _JobScreenState extends State<JobScreen> {
  final note = TextEditingController();
  bool busy = false;

  @override
  void dispose() {
    note.dispose();
    super.dispose();
  }

  /// Carries out one of the choices the server offered for this role.
  Future<void> go(Json j, Json move) async {
    final key = move['key'] as String;
    Future<void> show(Widget screen) => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => screen));
    switch (key) {
      case 'fill':
        if (Filler.current != null && !FormBrowser.available) {
          return show(FillInBrowserScreen(session: widget.session, job: j, url: move['url'] as String, step: move['step_id'] as int?));
        }
        if (!FormBrowser.available) return openForm(context, widget.session, j, move['url'] as String, move['step_id'] as int?);
        return show(FormScreen(session: widget.session, job: j, url: move['url'] as String, step: move['step_id'] as int?));
      case 'other_form':
        final step = move['step'] as Json?;
        final go = await askForTask(context, widget.session, j, step);
        if (go == null || !mounted) return;
        return show(FillInBrowserScreen(session: widget.session, job: j, url: go.url, step: step?['id'] as int?, task: go.task.isEmpty ? 'Fill in the form on this page' : go.task));
      case 'work':
        return workOn(context, widget.session, j, move['step'] as Json?).then((_) {
          if (mounted) setState(() {}); // the folder exists now
        });
      case 'link':
        return openLink(context, move['url'] as String);
      case 'update':
        return show(UpdateScreen(session: widget.session, id: widget.id, company: j['company'] as String? ?? ''));
      case 'draft':
        return review(j, move['draft_id'] as int);
    }
    setState(() => busy = true);
    final ok = await attempt(context, () => widget.session.act('jobs/${widget.id}/decide', {'action': key, 'note': note.text}), moveDone[key]);
    if (!mounted) return;
    setState(() => busy = false);
    if (ok) note.clear();
    if (ok && key == 'skip') Navigator.pop(context);
  }

  Future<void> review(Json j, int draft) async {
    final m = (j['messages'] as List).cast<Json>().where((m) => m['id'] == draft).firstOrNull;
    if (m == null) return;
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => MessageScreen(session: widget.session, message: {...m, 'company': j['company'], 'title': j['title']}),
      ),
    );
  }

  Future<void> more(Json j, List<Json> moves) async {
    final writes = moves.any((m) => const {'email', 'dm', 'prepare', 'follow_up'}.contains(m['key']));
    final picked = await showModalBottomSheet<Json>(
      context: context,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(8, 16, 8, 8 + MediaQuery.viewInsetsOf(context).bottom),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (writes)
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                  child: TextField(
                    controller: note,
                    minLines: 1,
                    maxLines: 5,
                    decoration: const InputDecoration(hintText: 'Anything the message should mention'),
                  ),
                ),
              for (final m in moves)
                ListTile(
                  leading: Icon(moveIcons[m['key']] ?? Icons.arrow_forward, color: C.text2),
                  title: Text(m['label'] as String, style: T.body),
                  subtitle: (m['hint'] as String).isEmpty ? null : Text(m['hint'] as String, style: T.small),
                  onTap: () => Navigator.pop(context, m),
                ),
            ],
          ),
        ),
      ),
    );
    if (picked != null && mounted) await go(j, picked);
  }

  Future<void> setStage(Json j) async {
    final picked = await showModalBottomSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final s in statuses.entries)
              ListTile(
                title: Text(s.value, style: T.body),
                trailing: s.key == (j['stage'] ?? 'applied') ? const Icon(Icons.check, color: C.accent) : null,
                onTap: () => Navigator.pop(context, s.key),
              ),
          ],
        ),
      ),
    );
    if (picked != null && mounted) await attempt(context, () => widget.session.act('jobs/${widget.id}/stage', {'stage': picked}), 'Status updated');
  }

  Widget bar(Json j) {
    final moves = [
      for (final m in (j['moves'] as List? ?? const []).cast<Json>())
        m['key'] != 'fill' || FormBrowser.available
            ? m
            : Filler.current != null
                ? {...m, 'label': 'Fill in browser', 'hint': 'Claude fills it in for you to check and submit'}
                : {...m, 'label': 'Open form', 'hint': 'Opens in your browser. Your phone can fill it in for you.'},
    ];
    if (moves.isEmpty) return const SizedBox();
    if (Filler.current != null && !FormBrowser.available) {
      final step = (j['steps'] as List? ?? const []).cast<Json>().where((s) => s['kind'] == 'form' && s['url'] == null && (s['warning'] ?? '') == '').firstOrNull;
      if (step != null) moves.insert(0, {'key': 'other_form', 'label': 'Do in browser', 'hint': step['title'], 'step': step});
      moves.insert(1, {'key': 'other_form', 'label': 'Use the browser', 'hint': 'Fill a form, update a profile, check your status'});
    }
    if (Workspace.current != null) moves.add({'key': 'work', 'label': 'Work on an assignment', 'hint': 'Claude Code starts on it in a folder on this computer'});
    final skip = j['status'] == 'new' ? moves.where((m) => m['key'] == 'skip').firstOrNull : null;
    final rest = [
      for (final m in moves.skip(1))
        if (m != skip) m,
    ];
    final main = FilledButton(onPressed: busy ? null : () => go(j, moves.first), child: Text(moves.first['label'] as String, maxLines: 1));
    return Container(
      decoration: const BoxDecoration(
        color: C.surface,
        border: Border(top: BorderSide(color: C.line)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: EdgeInsets.fromLTRB(pageSide(context), 10, pageSide(context) - 8, 10),
          child: Row(
            children: [
              if (skip != null) ...[OutlinedButton(onPressed: busy ? null : () => go(j, skip), child: const Text('Skip')), const SizedBox(width: 10)],
              if (isWide(context)) ConstrainedBox(constraints: const BoxConstraints(minWidth: 240), child: main) else Expanded(child: main),
              if (rest.isEmpty)
                const SizedBox(width: 8)
              else
                IconButton(tooltip: 'More choices', icon: const Icon(Icons.more_vert), onPressed: busy ? null : () => more(j, rest)),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Loader<Json>(
    session: widget.session,
    load: (api) async => await api.get('jobs/${widget.id}') as Json,
    wrap: (body, j) => Scaffold(
      appBar: AppBar(
        actions: [
          if (j != null)
            TextButton.icon(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => AskScreen(session: widget.session, id: widget.id, company: j['company'] as String? ?? ''),
                ),
              ),
              icon: const Icon(Icons.question_answer_outlined, size: 18),
              label: const Text('Ask'),
            ),
          if ((j?['url'] as String? ?? '').isNotEmpty)
            TextButton.icon(
              onPressed: () => openLink(context, j!['url'] as String),
              icon: const Icon(Icons.open_in_new, size: 18),
              label: const Text('Listing'),
            ),
          const SizedBox(width: 8),
        ],
      ),
      body: body,
      bottomNavigationBar: j == null ? null : bar(j),
    ),
    builder: (context, j) {
      final packet = j['packet'] as Json?;
      final brief = j['brief'] as Json?;
      final why = j['why'] as String?;
      final messages = (j['messages'] as List).cast<Json>();
      final applied = const {'applied', 'in conversation'}.contains(j['status']);
      final steps = (j['steps'] as List? ?? const []).cast<Json>();
      final received = (j['received'] as List? ?? const []).cast<Json>();
      final watch = [...?(brief?['watch'] as List?)?.cast<String>(), if (brief == null) ...(j['red_flags'] as List).cast<String>()];
      final wide = isWide(context);
      final application = [
        if (packet != null) ...[
          const Heading('Your prepared application'),
          PacketView(session: widget.session, id: widget.id, packet: packet, correctable: !applied),
        ],
      ];
      final apply = [
        if (brief == null)
          const Panel(child: Text('The brief for this role hasn\'t been written yet. The full listing is below.', style: T.small))
        else if (!applied)
          HowToApply(job: j, steps: (brief['apply'] as List).cast<String>()),
      ];
      final checks = [
        if (!applied && (j['unusual'] as List).isNotEmpty)
          Group('Extra task', [for (final u in j['unusual'] as List) Bullet(u as String, icon: Icons.assignment_outlined, color: C.warn)]),
        if (watch.isNotEmpty)
          Group(applied ? 'Worth checking' : 'Check before applying', [for (final w in watch) Bullet(w, icon: Icons.error_outline, color: C.warn)]),
        if (why != null) Group('Why it scored ${j['score']}', [Text(why, style: T.body.copyWith(color: C.text2))]),
      ];
      final background = [
        if (brief != null)
          Columns([
            [CompanyBlock(job: j)],
            [
              Group('The work', [for (final r in brief['role'] as List) Bullet(r as String)]),
            ],
            [
              Group('What they want', [for (final r in brief['wants'] as List) Bullet(r as String)]),
            ],
          ]),
      ];
      // What has happened since you applied, and what to do next.
      final progress = [
        if (applied)
          Panel(
            onTap: () => setStage(j),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Status${j['stage_at'] == null ? '' : ', ${when(j['stage_at'] as num)}'}', style: T.small),
                      Text(statuses[j['stage']] ?? 'Applied', style: T.strong),
                      if ((j['stage_note'] as String? ?? '').isNotEmpty) Text(j['stage_note'] as String, style: T.small.copyWith(color: C.text2)),
                    ],
                  ),
                ),
                const Text('Change', style: TextStyle(color: C.accent)),
              ],
            ),
          ),
        if (j['working'] == true)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 10),
            child: Row(
              children: [
                SizedBox.square(dimension: 14, child: CircularProgressIndicator(strokeWidth: 2)),
                SizedBox(width: 10),
                Expanded(child: Text('Working on the next step', style: T.small)),
              ],
            ),
          ),
        if (steps.isNotEmpty) const Heading('Your next steps'),
        for (final step in steps)
          StepPanel(
            step: step,
            inBrowser: () => go(j, {'key': 'other_form', 'step': step}),
            work: () => go(j, {'key': 'work', 'step': step}),
            started: Workspace.current?.made(widget.id, step['id'] as int) != null,
            busy: busy,
            fill: () => go(j, {'key': 'fill', 'url': step['url'], 'step_id': step['id']}),
            review: messages.any((m) => m['id'] == step['outbox_id'] && m['status'] == 'draft') ? () => review(j, step['outbox_id'] as int) : null,
            act: (action, done) => attempt(context, () => widget.session.act('steps/${step['id']}', {'action': action}), done),
          ),
        if (applied && steps.isEmpty && j['working'] != true && j['stage'] != 'rejected')
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: Text('Nothing to do right now. When you hear from them, add it here and the next step gets worked out.', style: T.small),
          ),
        for (final m in messages)
          if (m['status'] != 'draft' || !steps.any((s) => s['outbox_id'] == m['id'])) // a step already shows its own draft
            MessageTile(session: widget.session, message: {...m, 'company': j['company'], 'title': j['title']}),
        if (received.isNotEmpty)
          Fold('What they wrote', [
            for (final m in received)
              Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text([m['from_addr'], when(m['received_at'] as num?)].whereType<String>().join(' · '), style: T.small),
                    const SizedBox(height: 4),
                    SelectableText(m['body'] as String? ?? '', style: T.body.copyWith(color: C.text2)),
                  ],
                ),
              ),
          ]),
      ];
      return ScrollPage(
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(roleTitle(j), style: T.h1),
                    const SizedBox(height: 4),
                    Text(j['company'] as String? ?? '', style: T.body.copyWith(color: C.text2)),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              ScoreBadge(j['score'] as int?),
            ],
          ),
          if (brief != null)
            Padding(
              padding: const EdgeInsets.only(top: 14),
              child: Text(brief['summary'] as String, style: T.body),
            ),
          const SizedBox(height: 16),
          if (!applied) FactGrid(job: j),
          if (!applied) ...[
            ...progress,
            // On a phone they simply follow each other.
            if (application.isNotEmpty)
              Columns(
                [
                  application,
                  [...apply, ...checks],
                ],
                flex: const [3, 2],
              )
            else
              Columns([apply, checks]),
            ...background,
          ] else if (wide) ...[
            Columns(
              [
                progress,
                [FactGrid(job: j), ...apply, ...checks],
              ],
              flex: const [3, 2],
            ),
            ...background,
            if (application.isNotEmpty)
              Fold('What you prepared', [
                Columns([application]),
              ]),
          ] else ...[
            ...progress,
            Fold('About this role', [FactGrid(job: j), ...application, ...apply, ...checks, ...background]),
          ],
          const SizedBox(height: 16),
          Columns(
            [
              [
                Fold('Full listing', [
                  SelectableText(
                    (j['description'] as String? ?? '').isEmpty ? 'No text was provided. Open the listing to read it.' : j['description'] as String,
                    style: T.small.copyWith(color: C.text2),
                  ),
                ]),
              ],
              [
                Fold('History', [
                  for (final e in (j['events'] as List).cast<Json>())
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Text('${when(e['ts'] as num)} · ${e['detail']}', style: T.small),
                    ),
                ]),
              ],
            ],
            flex: const [3, 2],
          ),
        ],
      );
    },
  );
}

class Group extends StatelessWidget {
  const Group(this.title, this.children, {super.key});
  final String title;
  final List<Widget> children;
  @override
  Widget build(BuildContext context) =>
      children.isEmpty ? const SizedBox() : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Heading(title), ...children]);
}

class Bullet extends StatelessWidget {
  const Bullet(this.text, {super.key, this.icon, this.color = C.muted});
  final String text;
  final IconData? icon;
  final Color color;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 26,
          height: 22,
          child: Align(
            alignment: Alignment.centerLeft,
            child: icon == null ? Icon(Icons.circle, size: 5, color: color) : Icon(icon, size: 17, color: color),
          ),
        ),
        Expanded(
          child: Text(text, style: T.body.copyWith(color: C.text2)),
        ),
      ],
    ),
  );
}

class Fold extends StatelessWidget {
  const Fold(this.title, this.children, {super.key});
  final String title;
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => ExpansionTile(
    title: Text(title, style: T.h2),
    tilePadding: EdgeInsets.zero,
    childrenPadding: const EdgeInsets.only(bottom: 12),
    expandedCrossAxisAlignment: CrossAxisAlignment.start,
    shape: const Border(top: BorderSide(color: C.line)),
    collapsedShape: const Border(top: BorderSide(color: C.line)),
    iconColor: C.muted,
    collapsedIconColor: C.muted,
    children: children,
  );
}

class FactGrid extends StatelessWidget {
  const FactGrid({super.key, required this.job});
  final Json job;

  @override
  Widget build(BuildContext context) {
    final f = job['facts'] as Json? ?? const {};
    final incentive = f['incentive_pay'] as String?;
    final place = job['location'] as String? ?? '';
    final items = [
      if (payText(job).isNotEmpty)
        (
          'Pay',
          (incentive == null ? payText(job) : payText(job).replaceFirst(' a month', '')) +
              (incentive == null ? '' : '\n+ ${shortPay(incentive).replaceFirst(' a month', '')} incentive'),
        ),
      if (job['apply_by'] != null) ('Apply by', dayText(job['apply_by'] as String)!),
      if (f['duration'] != null) ('Length', '${f['duration']}${f['part_time'] == true ? ', part time' : ''}'),
      if (f['applicants'] != null) ('Applicants', '${f['applicants']}${f['openings'] == null ? '' : ' for ${f['openings']} places'}'),
      if (f.isEmpty && place.isNotEmpty) ('Location', place),
    ];
    if (items.isEmpty) return const SizedBox();
    return Panel(
      child: LayoutBuilder(
        builder: (context, box) => Wrap(
          spacing: 16,
          runSpacing: 14,
          children: [
            for (final (label, value) in items)
              SizedBox(
                width: box.maxWidth >= 640
                    ? (box.maxWidth - 16 * (items.length - 1)) / items.length
                    : (items.length == 1 ? box.maxWidth : (box.maxWidth - 16) / 2),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(label, style: T.small),
                    Text(value, style: T.body),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class HowToApply extends StatelessWidget {
  const HowToApply({super.key, required this.job, required this.steps});
  final Json job;
  final List<String> steps;

  @override
  Widget build(BuildContext context) {
    final (name, icon) = channels[job['channel']] ?? channels['site']!;
    final email = job['contact_email'] as String?;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Panel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Expanded(child: Text('How to apply', style: T.h2)),
                Fact(icon, name, color: C.accent),
              ],
            ),
            const SizedBox(height: 12),
            for (final (i, step) in steps.indexed)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 26,
                      child: Text(
                        '${i + 1}',
                        style: T.body.copyWith(color: C.accent, fontWeight: FontWeight.w600),
                      ),
                    ),
                    Expanded(child: Text(step, style: T.body)),
                  ],
                ),
              ),
            if (email != null) SelectableText(email, style: T.small.copyWith(color: C.accent)),
          ],
        ),
      ),
    );
  }
}

class CompanyBlock extends StatelessWidget {
  const CompanyBlock({super.key, required this.job});
  final Json job;

  @override
  Widget build(BuildContext context) {
    final research = job['research'] as Json?;
    final site = (job['facts'] as Json?)?['website'] as String?;
    final sources = (research?['sources'] as List? ?? const []).cast<String>();
    final links = {?site, ...sources};
    final (label, icon, color) = switch (job['trust']) {
      'confirmed' => ('Outside sources back this up', Icons.verified_outlined, C.accent),
      'caution' => ('Mass posting, nothing independent found', Icons.error_outline, C.warn),
      _ => ('Nothing independent found', Icons.help_outline, C.muted),
    };
    return Group('The company', [
      if (research != null)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Fact(icon, label, color: color),
        ),
      Text((job['brief'] as Json)['company'] as String, style: T.body.copyWith(color: C.text2)),
      if (links.isNotEmpty)
        Wrap(
          spacing: 4,
          children: [
            for (final l in links)
              TextButton(
                style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 4), textStyle: T.small),
                onPressed: () => openLink(context, l),
                child: Text(l == site ? 'Their website' : (Uri.tryParse(l)?.host ?? l).replaceFirst('www.', '')),
              ),
          ],
        ),
    ]);
  }
}

class PacketView extends StatelessWidget {
  const PacketView({super.key, required this.session, required this.id, required this.packet, this.correctable = true});
  final bool correctable;
  final Session session;
  final int id;
  final Json packet;

  void copy(BuildContext context, String text) {
    Clipboard.setData(ClipboardData(text: text));
    say(context, 'Copied');
  }

  Future<void> fill(BuildContext context, String question) async {
    final answer = await showDialog<String>(
      context: context,
      builder: (_) => AnswerDialog(question: question),
    );
    if (answer == null || answer.trim().isEmpty || !context.mounted) return;
    await attempt(context, () => session.act('jobs/$id/answer', {'question': question, 'answer': answer.trim()}), 'Saved for next time too');
  }

  @override
  Widget build(BuildContext context) {
    Widget block(String title, String text) => Panel(
      onTap: () => copy(context, text),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text(title, style: T.small)),
              const Icon(Icons.copy, size: 16, color: C.muted),
            ],
          ),
          const SizedBox(height: 4),
          Text(text, style: T.body),
        ],
      ),
    );
    final resume = (packet['resume'] as String? ?? '').split('/').last;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final w in packet['warnings'] as List? ?? const []) Warn('Check this: $w'),
        if (resume.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Text('Resume to use: $resume', style: T.small),
          ),
        block('Cover note', packet['note'] as String),
        if (correctable)
          Padding(
            padding: const EdgeInsets.only(top: 6, bottom: 14),
            child: CorrectionBox(
              ask: (text) => attempt(context, () => session.act('jobs/$id/packet', {'instruction': text}, timeout: const Duration(minutes: 4))),
              note: packet['said'] as String? ?? '',
              undo: packet['can_undo'] == true ? () => attempt(context, () => session.act('jobs/$id/packet', {'undo': true})) : null,
            ),
          ),
        if ((packet['plan'] as String).isNotEmpty) block('Plan for the extra requirement', packet['plan'] as String),
        for (final a in (packet['answers'] as List).cast<Json>())
          if (a['needs_student'] == true)
            Panel(
              onTap: () => fill(context, a['question'] as String),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(a['question'] as String, style: T.body),
                  const Warn('Needs you. Tap to answer.'),
                ],
              ),
            )
          else
            block(a['question'] as String, a['answer'] as String),
      ],
    );
  }
}

class AnswerDialog extends StatefulWidget {
  const AnswerDialog({super.key, required this.question});
  final String question;
  @override
  State<AnswerDialog> createState() => _AnswerDialogState();
}

class _AnswerDialogState extends State<AnswerDialog> {
  final text = TextEditingController();

  @override
  void dispose() {
    text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Your answer', style: T.h2),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(widget.question, style: T.small),
          const SizedBox(height: 12),
          TextField(controller: text, autofocus: true, minLines: 1, maxLines: 8),
        ],
      ),
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
      FilledButton(onPressed: () => Navigator.pop(context, text.text), child: const Text('Save')),
    ],
  );
}

/// One thing a company is waiting for, with whatever has been prepared for it.
class StepPanel extends StatelessWidget {
  const StepPanel({super.key, required this.step, required this.busy, required this.fill, required this.inBrowser, required this.work, this.started = false, required this.review, required this.act});
  final Json step;
  final bool busy;
  final VoidCallback fill, inBrowser, work;

  /// Whether there's a folder for it already.
  final bool started;
  final VoidCallback? review;
  final void Function(String action, String done) act;

  @override
  Widget build(BuildContext context) {
    final s = step;
    final kind = s['kind'] as String, url = s['url'] as String?, plan = s['plan'] as String?;
    final warning = s['warning'] as String? ?? '';
    final icon = const {
      'reply': Icons.reply,
      'form': Icons.edit_document,
      'task': Icons.assignment_outlined,
      'interview': Icons.videocam_outlined,
      'document': Icons.attach_file,
    }[kind];
    return Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2, right: 10),
                child: Icon(icon ?? Icons.arrow_forward, size: 18, color: C.accent),
              ),
              Expanded(child: Text(s['title'] as String, style: T.strong)),
              if (s['due'] != null) Text(dayText(s['due'] as String) ?? '', style: T.small.copyWith(color: C.warn)),
            ],
          ),
          if ((s['detail'] as String? ?? '').isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: SelectableText(s['detail'] as String, style: T.small.copyWith(color: C.text2)),
            ),
          if (warning.isNotEmpty) Warn(warning),
          if (plan != null && plan.isNotEmpty)
            Theme(
              data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
              child: ExpansionTile(
                title: const Text('How to prepare', style: T.body),
                tilePadding: EdgeInsets.zero,
                childrenPadding: const EdgeInsets.only(bottom: 8),
                expandedCrossAxisAlignment: CrossAxisAlignment.start,
                iconColor: C.muted,
                collapsedIconColor: C.muted,
                children: [for (final line in plan.split('\n').where((l) => l.trim().isNotEmpty)) Bullet(line.trim().replaceFirst(RegExp(r'^[-•]\s*'), ''))],
              ),
            ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (review != null) FilledButton(onPressed: busy ? null : review, child: const Text('Review reply')),
              if (kind == 'reply' && review == null && warning.isEmpty)
                OutlinedButton(onPressed: busy ? null : () => act('draft', 'Writing a draft for you to check'), child: const Text('Draft reply')),
              if (Workspace.current != null && kind == 'task' && warning.isEmpty)
                FilledButton(onPressed: busy ? null : work, child: Text(started ? 'Continue work' : 'Work on it')),
              if (url != null && warning.isEmpty)
                kind == 'form'
                    ? FilledButton(onPressed: busy ? null : fill, child: Text(FormBrowser.available ? 'Fill form' : Filler.current != null ? 'Fill in browser' : 'Open form'))
                    : OutlinedButton(onPressed: () => openLink(context, url), child: const Text('Open link')),
              if (Filler.current != null && warning.isEmpty && (kind == 'form' ? url == null : const {'document', 'other'}.contains(kind)))
                FilledButton(onPressed: busy ? null : inBrowser, child: const Text('Do in browser')),
              OutlinedButton(onPressed: busy ? null : () => act('done', 'Step done'), child: const Text('Done')),
              TextButton(
                style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 8)),
                onPressed: busy ? null : () => act('drop', 'Removed'),
                child: const Text('Remove'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Tells the agent what happened: either their message, or your own words.
class UpdateScreen extends StatefulWidget {
  const UpdateScreen({super.key, required this.session, required this.id, required this.company});
  final Session session;
  final int id;
  final String company;
  @override
  State<UpdateScreen> createState() => _UpdateScreenState();
}

class _UpdateScreenState extends State<UpdateScreen> {
  final text = TextEditingController();
  bool theirs = true, busy = false;

  @override
  void dispose() {
    text.dispose();
    super.dispose();
  }

  Future<void> paste() async {
    final clip = (await Clipboard.getData(Clipboard.kTextPlain))?.text ?? '';
    if (clip.isNotEmpty && mounted) setState(() => text.text = clip);
  }

  Future<void> save() async {
    setState(() => busy = true);
    final ok = await attempt(
      context,
      () => theirs
          ? widget.session.act('conversations', {'job_id': widget.id, 'text': text.text})
          : widget.session.act('jobs/${widget.id}/update', {'text': text.text}),
      'Got it. Working out the next step.',
    );
    if (!mounted) return;
    setState(() => busy = false);
    if (ok) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Add an update')),
    body: ScrollPage(
      narrow: true,
      children: [
        SegmentedButton<bool>(
          segments: const [
            ButtonSegment(value: true, label: Text('They wrote')),
            ButtonSegment(value: false, label: Text('My own words')),
          ],
          selected: {theirs},
          showSelectedIcon: false,
          onSelectionChanged: (v) => setState(() => theirs = v.first),
        ),
        const SizedBox(height: 14),
        Text(
          theirs
              ? 'Paste their whole message, including any links and dates.'
              : 'Say what happened or what to do next, such as "I finished the test" or "They called, tell them I can start on 5 January".',
          style: T.small,
        ),
        const SizedBox(height: 14),
        TextField(
          controller: text,
          minLines: 7,
          maxLines: null,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(labelText: theirs ? 'What ${widget.company} wrote' : 'What happened', alignLabelWithHint: true),
        ),
        if (theirs)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(onPressed: paste, icon: const Icon(Icons.content_paste, size: 18), label: const Text('Paste')),
          ),
        const SizedBox(height: 14),
        FilledButton(onPressed: busy || text.text.trim().isEmpty ? null : save, child: const Text('Add')),
      ],
    ),
  );
}
