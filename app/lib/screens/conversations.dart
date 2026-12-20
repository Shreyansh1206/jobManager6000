import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/api.dart';
import '../core/session.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'drafts.dart';
import 'job.dart';

class ConversationsScreen extends StatelessWidget {
  const ConversationsScreen({super.key, required this.session});
  final Session session;

  Widget tile(BuildContext context, Json m) => Panel(
    onTap: () => Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => ReplyScreen(session: session, message: m),
      ),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(m['subject'] as String? ?? '', style: T.body.copyWith(fontWeight: FontWeight.w600)),
        Text([m['company'], m['from_addr'], when(m['received_at'] as num?)].whereType<String>().join(' · '), style: T.small),
        const SizedBox(height: 4),
        Text(
          m['body'] as String? ?? '',
          style: T.small.copyWith(color: C.text2),
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Replies'),
      actions: [
        TextButton.icon(
          onPressed: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => AddReplyScreen(session: session))),
          icon: const Icon(Icons.add, size: 18),
          label: const Text('Add reply'),
        ),
        const SizedBox(width: 8),
      ],
    ),
    body: Loader<List<Json>>(
      session: session,
      load: (api) async => (await api.get('conversations') as List).cast<Json>(),
      builder: (context, items) => ScrollPage(
        empty: session.mailbox.connected
                ? 'When a company answers, their reply shows up here by itself.'
                : 'When a company answers your email, tap Add reply and paste what they wrote. To have replies picked up for you, sign in to your college mail under Report.',
        children: [
          for (final (title, part) in [('Waiting for you', items.where((m) => m['handled'] == 0)), ('Dealt with', items.where((m) => m['handled'] != 0))])
            if (part.isNotEmpty) ...[
              Heading('$title  ${part.length}'),
              for (final row in cardRows(context, [for (final m in part) tile(context, m)])) row(),
            ],
        ],
      ),
    ),
  );
}

class ReplyScreen extends StatefulWidget {
  const ReplyScreen({super.key, required this.session, required this.message});
  final Session session;
  final Json message;
  @override
  State<ReplyScreen> createState() => _ReplyScreenState();
}

class _ReplyScreenState extends State<ReplyScreen> {
  final text = TextEditingController();
  bool busy = false;

  @override
  void dispose() {
    text.dispose();
    super.dispose();
  }

  /// Turns your exact words into a message and opens it, ready to copy into your mail app.
  Future<void> useExact() async {
    setState(() => busy = true);
    Json? made;
    await attempt(context, () async {
      final id = (await widget.session.act('conversations/${widget.message['id']}', {'action': 'exact', 'text': text.text}) as Json)['outbox_id'];
      made = (await widget.session.api!.get('outbox') as List).cast<Json>().where((m) => m['id'] == id).firstOrNull;
    });
    if (!mounted) return;
    setState(() => busy = false);
    if (made != null) {
      await Navigator.pushReplacement(
        context,
        MaterialPageRoute<void>(
          builder: (_) => MessageScreen(session: widget.session, message: made!),
        ),
      );
    }
  }

  Future<void> act(String action, String done) async {
    setState(() => busy = true);
    final ok = await attempt(context, () => widget.session.act('conversations/${widget.message['id']}', {'action': action, 'text': text.text}), done);
    if (!mounted) return;
    setState(() => busy = false);
    if (ok) Navigator.pop(context);
  }

  Future<void> sendExact() async {
    if (widget.session.summary['from_phone'] == true) return useExact();
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Send exactly this?', style: T.h2),
        content: SingleChildScrollView(child: Text(text.text, style: T.body)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Send')),
        ],
      ),
    );
    if (yes == true) await act('exact', 'Approved. It will go out shortly.');
  }

  @override
  Widget build(BuildContext context) {
    final m = widget.message;
    return Scaffold(
      appBar: AppBar(title: const Text('Reply')),
      body: ScrollPage(
        children: [
          Columns([
            [
              Text(m['subject'] as String? ?? '', style: T.h2),
              Text([m['from_addr'], when(m['received_at'] as num?)].whereType<String>().join(' · '), style: T.small),
              const SizedBox(height: 12),
              SelectableText(m['body'] as String? ?? '', style: T.body),
              const SizedBox(height: 20),
            ],
            [
              if (m['draft_id'] != null || m['job_id'] != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: OutlinedButton(
                    onPressed: () => Navigator.pushReplacement(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) => JobScreen(session: widget.session, id: m['job_id'] as int),
                      ),
                    ),
                    child: Text(m['draft_id'] != null ? 'A reply is drafted. See the next steps' : 'See the next steps'),
                  ),
                ),
              TextField(
                controller: text,
                minLines: 4,
                maxLines: null,
                decoration: const InputDecoration(labelText: 'Say what to tell them, or write the exact reply', alignLabelWithHint: true),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton(onPressed: busy ? null : () => act('draft', 'Writing a draft for you to check'), child: const Text('Draft it, show me first')),
                  OutlinedButton(
                    onPressed: busy ? null : sendExact,
                    child: Text(widget.session.summary['from_phone'] == true ? 'Use exactly this' : 'Send exactly this'),
                  ),
                  if (m['handled'] == 0) OutlinedButton(onPressed: busy ? null : () => act('done', 'Done'), child: const Text('No reply needed')),
                ],
              ),
            ],
          ]),
        ],
      ),
    );
  }
}

/// A company's reply from a mailbox the server can't read, pasted or shared from your mail app.
class AddReplyScreen extends StatefulWidget {
  const AddReplyScreen({super.key, required this.session, this.shared = '', this.job});
  final Session session;
  final String shared;
  final int? job;
  @override
  State<AddReplyScreen> createState() => _AddReplyScreenState();
}

class _AddReplyScreenState extends State<AddReplyScreen> {
  late final text = TextEditingController(text: widget.shared);
  late int? job = widget.job;
  bool busy = false;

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
    final ok = await attempt(context, () => widget.session.act('conversations', {'job_id': job, 'text': text.text}), 'Got it. Working out the next step.');
    if (!mounted) return;
    setState(() => busy = false);
    if (ok) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Add their reply')),
    body: Loader<List<Json>>(
      session: widget.session,
      load: (api) async => (await api.get('jobs', {'view': 'applied,in conversation,doing myself,preparing', 'limit': '200'}) as List).cast<Json>(),
      builder: (context, jobs) => ScrollPage(
        narrow: true,
        children: [
          if (widget.job == null) ...[
            if (jobs.isEmpty)
              const Warn('You haven\'t applied anywhere yet. Open the role, mark it as applied, then add an update there.')
            else
              DropdownButtonFormField<int>(
                initialValue: jobs.any((j) => j['id'] == job) ? job : null,
                isExpanded: true,
                mouseCursor: hand,
                dropdownMenuItemMouseCursor: hand,
                decoration: const InputDecoration(labelText: 'Which role is it about?'),
                items: [
                  for (final j in jobs)
                    DropdownMenuItem(
                      value: j['id'] as int,
                      child: Text('${j['company']}: ${j['title']}', maxLines: 1, overflow: TextOverflow.ellipsis),
                    ),
                ],
                onChanged: (v) => setState(() => job = v),
              ),
            const SizedBox(height: 14),
          ],
          TextField(
            controller: text,
            minLines: 8,
            maxLines: null,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(labelText: 'What they wrote', alignLabelWithHint: true),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(onPressed: paste, icon: const Icon(Icons.content_paste, size: 18), label: const Text('Paste')),
          ),
          const SizedBox(height: 6),
          FilledButton(onPressed: busy || job == null || text.text.trim().isEmpty ? null : save, child: const Text('Add')),
        ],
      ),
    ),
  );
}
