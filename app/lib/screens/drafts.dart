import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/alerts.dart';
import '../core/api.dart';
import '../core/browser.dart';
import '../core/session.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'college_mail.dart';

const statusText = {
  'draft': 'Draft, waiting for you',
  'approved': 'Approved, about to send',
  'sending': 'Sending',
  'sent': 'Sent',
  'failed': 'Couldn\'t send',
  'unknown': 'May have been sent. Check your Sent folder',
};

class DraftsScreen extends StatelessWidget {
  const DraftsScreen({super.key, required this.session});
  final Session session;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Messages')),
    body: Loader<List<Json>>(
      session: session,
      load: (api) async => (await api.get('outbox') as List).cast<Json>(),
      builder: (context, items) => ScrollPage(
        empty: 'No messages yet. Open an opportunity and ask for a draft.',
        children: [
          if (session.summary['mail_ready'] == false && session.summary['from_phone'] != true)
            const Padding(padding: EdgeInsets.only(bottom: 10), child: Warn('Gmail isn\'t connected on the server, so emails can\'t be sent yet.')),
          for (final (title, part) in [
            ('Waiting for you', items.where((m) => const {'draft', 'failed', 'unknown'}.contains(m['status']))),
            ('Sent', items.where((m) => !const {'draft', 'failed', 'unknown'}.contains(m['status']))),
          ])
            if (part.isNotEmpty) ...[
              Heading('$title  ${part.length}'),
              for (final row in cardRows(context, [for (final m in part) MessageTile(session: session, message: m)])) row(),
            ],
        ],
      ),
    ),
  );
}

class MessageTile extends StatelessWidget {
  const MessageTile({super.key, required this.session, required this.message});
  final Session session;
  final Json message;

  @override
  Widget build(BuildContext context) {
    final m = message;
    final attention = m['status'] != 'sent' && m['status'] != 'approved' && m['status'] != 'sending';
    return Panel(
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (_) => MessageScreen(session: session, message: m),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(m['channel'] == 'dm' ? 'DM: ${m['title'] ?? ''}' : m['subject'] as String? ?? '', style: T.body.copyWith(fontWeight: FontWeight.w600)),
          Text([m['company'], m['to_addr']].whereType<String>().join(' · '), style: T.small),
          Text(
            '${statusText[m['status']] ?? m['status']}${m['sent_at'] == null ? '' : ', ${when(m['sent_at'] as num)}'}',
            style: T.small.copyWith(color: attention ? C.warn : C.accent),
          ),
        ],
      ),
    );
  }
}

/// Edit, send or discard one message. Text is loaded once, so a background refresh never overwrites your edits.
class MessageScreen extends StatefulWidget {
  const MessageScreen({super.key, required this.session, required this.message});
  final Session session;
  final Json message;
  @override
  State<MessageScreen> createState() => _MessageScreenState();
}

class _MessageScreenState extends State<MessageScreen> {
  late final to = TextEditingController(text: widget.message['to_addr'] as String? ?? '');
  late final subject = TextEditingController(text: widget.message['subject'] as String? ?? '');
  late final body = TextEditingController(text: widget.message['body'] as String);
  late List<dynamic> warnings = widget.message['warnings'] as List;
  late String attached = widget.message['attachment'] as String? ?? '';
  bool busy = false;
  String note = '';
  final corrections = GlobalKey(); // keeps what you typed when the window is resized

  /// What to go back to if a correction isn't what you wanted.
  final earlier = <((String, String, String), List<dynamic>)>[];

  late (String, String, String) saved = texts;

  (String, String, String) get texts => (to.text, subject.text, body.text);
  bool get changed => texts != saved;
  bool get isEmail => widget.message['channel'] == 'email';
  bool get fromPhone => widget.session.summary['from_phone'] == true;
  bool get sendsHere => widget.session.mailbox.connected && !widget.session.mailbox.refused;
  bool get isReply => widget.message['reply'] == true;

  @override
  void dispose() {
    to.dispose();
    subject.dispose();
    body.dispose();
    super.dispose();
  }

  Json bodyFor(String action) => {'action': action, 'to_addr': to.text, 'subject': subject.text, 'body': body.text};

  /// Checks the message on the server, then puts it in your own mail app. Only you can say whether it went out.
  Future<void> handOver() async {
    setState(() => busy = true);
    final now = texts;
    String? byHand;
    final ok = await attempt(context, () async {
      final id = widget.message['id'];
      await widget.session.act('outbox/$id', bodyFor('hand_over'));
      saved = now;
      if (isReply) {
        await Clipboard.setData(ClipboardData(text: body.text)); // pasted into their thread, so it stays one conversation
        return;
      }
      String? file;
      if (attached.isNotEmpty) {
        file = (await keepResume(await widget.session.api!.file('outbox/$id/attachment'), widget.session.summary['my_name'] as String?)).path;
      }
      byHand = await Alerts.compose(to.text.trim(), subject.text, body.text, file);
    });
    if (!mounted) return;
    setState(() => busy = false);
    if (!ok) return;
    final sent = await sure(
      'Did you send it?',
      isReply
          ? 'The reply is copied. Open their email in your mail app, press Reply and paste it.'
          : 'Check that From shows ${widget.session.summary['my_email'] ?? 'your college address'} before you press Send there.${byHand == null ? '' : ' Attach your resume yourself: $byHand'}',
      'Yes, it\'s sent',
      no: 'Not yet',
    );
    if (sent && mounted) await act('sent_by_me', 'Marked as sent');
  }

  /// Sends it from this device, straight through the college mail server.
  Future<void> sendHere() async {
    final box = widget.session.mailbox;
    final details = [
      'From ${widget.session.summary['my_email']} to ${to.text.trim()}${attached.isEmpty ? '' : ', with your resume attached'}.',
      if (isReply && widget.message['threaded'] != true) 'Their email was pasted in, so this will start a new conversation instead of continuing theirs.',
    ];
    if (!await sure('Send this email?', details.join('\n\n'), 'Send') || !mounted) return;
    setState(() => busy = true);
    String? done;
    final now = texts;
    final ok = await attempt(context, () async {
      done = await box.send(widget.message['id'] as int, to: to.text, subject: subject.text, body: body.text);
    });
    if (!mounted) return;
    setState(() => busy = false);
    if (ok) {
      saved = now;
      say(context, done!);
      Navigator.pop(context, true);
    }
  }

  /// Claude changes the text on screen as you ask. Nothing is sent.
  Future<bool> correct(String instruction) async {
    final before = (texts, warnings);
    setState(() => busy = true);
    final ok = await attempt(context, () async {
      final r = await widget.session.act('outbox/${widget.message['id']}/revise', {
        'instruction': instruction,
        'to_addr': to.text,
        'subject': subject.text,
        'body': body.text,
      }, timeout: const Duration(minutes: 4)) as Json;
      if (!mounted) return;
      earlier.add(before);
      subject.text = r['subject'] as String? ?? '';
      body.text = r['body'] as String;
      warnings = r['warnings'] as List;
      attached = r['attachment'] as String? ?? '';
      note = r['note'] as String? ?? '';
      saved = texts;
    });
    if (mounted) setState(() => busy = false);
    return ok;
  }

  void undo() => setState(() {
    final (was, flagged) = earlier.removeLast();
    subject.text = was.$2;
    body.text = was.$3;
    warnings = flagged;
    note = '';
  });

  Future<void> wentOut() async {
    final ok = await attempt(context, () => widget.session.act('outbox/${widget.message['id']}/sent', {'result': 'sent'}), 'Marked as sent');
    if (ok && mounted) Navigator.pop(context, true);
  }

  Future<void> act(String action, String done) async {
    setState(() => busy = true);
    final ok = await attempt(context, () => widget.session.act('outbox/${widget.message['id']}', bodyFor(action)), done);
    if (!mounted) return;
    setState(() => busy = false);
    if (ok) Navigator.pop(context, true);
  }

  Future<bool> sure(String title, String text, String yes, {String no = 'Cancel'}) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title, style: T.h2),
          content: Text(text, style: T.body),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: Text(no)),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(yes)),
          ],
        ),
      ) ??
      false;

  @override
  Widget build(BuildContext context) {
    final m = widget.message;
    final draft = m['status'] == 'draft';
    final paused = widget.session.summary['paused'] == true;
    final attachment = attached.split('/').last;
    return PopScope(
      canPop: !draft || !changed || busy,
      onPopInvokedWithResult: (popped, _) async {
        if (popped) return;
        if (await sure('Leave without saving?', 'Your changes to this draft will be lost.', 'Leave') && context.mounted) {
          Navigator.of(context).pop(true);
        }
      },
      child: Scaffold(
        appBar: AppBar(title: Text(isEmail ? 'Email' : 'Direct message')),
        body: ScrollPage(
          children: [
            Text([m['company'], m['title']].whereType<String>().join(': '), style: T.small),
            if (!draft)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(statusText[m['status']] ?? '${m['status']}', style: T.body),
              ),
            if (m['error'] != null) Warn(m['error'] as String),
            for (final w in warnings) Warn('Check this: $w'),
            const SizedBox(height: 14),
            Columns(
              [
                [
                  if (isEmail) ...[
                    TextField(
                      controller: to,
                      readOnly: !draft || busy,
                      onChanged: (_) => setState(() {}),
                      keyboardType: TextInputType.emailAddress,
                      autocorrect: false,
                      decoration: const InputDecoration(labelText: 'To'),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: subject,
                      readOnly: !draft || busy,
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(labelText: 'Subject'),
                    ),
                    const SizedBox(height: 12),
                  ],
                  TextField(
                    controller: body,
                    readOnly: !draft || busy,
                    onChanged: (_) => setState(() {}),
                    minLines: isWide(context) ? 16 : 8,
                    maxLines: null,
                    decoration: const InputDecoration(labelText: 'Message', alignLabelWithHint: true),
                  ),
                ],
                [
                  if (attachment.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text('Attaches $attachment', style: T.small),
                    ),
                  if (draft && '${subject.text}${body.text}'.contains('[[')) const Warn('Fill in the [[placeholders]] before sending.'),
                  if (draft && isEmail && paused)
                    Warn(fromPhone ? 'Sending is paused. Resume it under Report first.' : 'Sending is paused. This will wait until you resume.'),
                  if (draft) ...[
                    if (!isWide(context) || attachment.isNotEmpty) const SizedBox(height: 16),
                    CorrectionBox(
                      key: corrections,
                      ask: correct,
                      enabled: !busy && body.text.trim().isNotEmpty,
                      note: note,
                      undo: earlier.isEmpty ? null : undo,
                    ),
                  ],
                  const SizedBox(height: 16),
                  if (draft)
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        if (isEmail && fromPhone && sendsHere) ...[
                          FilledButton(onPressed: busy ? null : sendHere, child: Text(busy ? 'Working…' : 'Send')),
                          OutlinedButton(onPressed: busy ? null : handOver, child: Text(isReply ? 'Copy reply' : 'Open in mail app')),
                        ] else if (isEmail && fromPhone) ...[
                          if (widget.session.mailbox.available)
                            OutlinedButton(
                              onPressed: busy
                                  ? null
                                  : () async {
                                      if (await signInToCollegeMail(context, widget.session) && mounted) setState(() {});
                                    },
                              child: const Text('Send from here'),
                            ),
                          FilledButton.icon(
                            onPressed: busy ? null : handOver,
                            icon: Icon(isReply ? Icons.copy : Icons.outgoing_mail, size: 18),
                            label: Text(isReply ? 'Copy reply' : 'Open in mail app'),
                          ),
                          OutlinedButton(onPressed: busy ? null : () => act('sent_by_me', 'Marked as sent'), child: const Text('I\'ve sent it')),
                        ] else if (isEmail)
                          FilledButton(
                            onPressed: busy
                                ? null
                                : () async {
                                    if (await sure('Send this email?', 'To ${to.text}', 'Send')) await act('send', 'Approved. It will go out shortly.');
                                  },
                            child: const Text('Send'),
                          )
                        else ...[
                          FilledButton(
                            onPressed: () {
                              Clipboard.setData(ClipboardData(text: body.text));
                              say(context, 'Copied. Paste it into the chat.');
                            },
                            child: const Text('Copy'),
                          ),
                          OutlinedButton(onPressed: busy ? null : () => act('sent_by_me', 'Marked as sent'), child: const Text('I\'ve sent it')),
                        ],
                        OutlinedButton(onPressed: busy ? null : () => act('save', 'Saved'), child: const Text('Save')),
                        OutlinedButton(
                          onPressed: busy
                              ? null
                              : () async {
                                  if (await sure('Discard this draft?', 'You can ask for a new one later.', 'Discard')) await act('discard', 'Discarded');
                                },
                          child: const Text('Discard'),
                        ),
                      ],
                    )
                  else if (m['status'] == 'failed')
                    Align(
                      alignment: Alignment.centerLeft,
                      child: OutlinedButton(onPressed: busy ? null : () => act('retry', 'Back in drafts'), child: const Text('Back to draft')),
                    )
                  else if (m['status'] == 'unknown')
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          OutlinedButton(onPressed: busy ? null : wentOut, child: const Text('It was sent')),
                          OutlinedButton(onPressed: busy ? null : () => act('discard', 'Dismissed'), child: const Text('Dismiss')),
                        ],
                      ),
                    ),
                ],
              ],
              flex: const [3, 2],
            ),
          ],
        ),
      ),
    );
  }
}
