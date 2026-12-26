import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/alerts.dart';
import '../core/api.dart';
import '../core/browser.dart';
import '../core/session.dart';
import '../ui/role.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'conversations.dart';
import 'job.dart';
import 'jobs.dart';
import 'read_page.dart';

/// Sites the server can't open, so they need the text as well.
const _closedSites = {
  'linkedin.com': 'LinkedIn',
  'lnkd.in': 'LinkedIn',
  'x.com': 'X',
  'twitter.com': 'X',
  'facebook.com': 'Facebook',
  'instagram.com': 'Instagram',
  'unstop.com': 'Unstop',
};

String? closedSite(String url) {
  final host = Uri.tryParse(url.trim())?.host ?? '';
  return _closedSites.entries.where((s) => host == s.key || host.endsWith('.${s.key}')).firstOrNull?.value;
}

/// Adds a role you found, then shows what became of it.
class AddScreen extends StatefulWidget {
  const AddScreen({super.key, required this.session, this.shared = '', this.images = const []});
  final Session session;

  /// Screenshots sent here with another app's Share button.
  final List<Uint8List> images;

  /// Text sent here with another app's Share button.
  final String shared;
  @override
  State<AddScreen> createState() => _AddScreenState();
}

class _AddScreenState extends State<AddScreen> with WidgetsBindingObserver {
  final fields = {
    for (final k in ['company', 'title', 'url', 'email', 'text']) k: TextEditingController(),
  };
  final scroll = ScrollController();
  late bool shared = widget.shared.isNotEmpty;
  late final images = [...widget.images];
  bool busy = false, visible = true;
  bool linked = false;
  List<Json> added = [];
  Timer? timer;

  bool get reading => added.any((a) => a['status'] == 'reading');
  bool get unsettled => reading || added.any((a) => a['status'] == 'added' && (a['job'] as Json?)?['score'] == null);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final (url, text) = splitShared(widget.shared);
    fields['url']!.text = url;
    fields['text']!.text = text;
    load();
    if (shared && opens) WidgetsBinding.instance.addPostFrameCallback((_) => save());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    timer?.cancel();
    if (reading) Alerts.check().ignore(); // the result comes as a notification instead
    scroll.dispose();
    for (final c in fields.values) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      visible = true;
      load();
    } else if (state == AppLifecycleState.paused) {
      visible = false;
      timer?.cancel();
      if (reading) Alerts.check().ignore();
    }
  }

  /// Loading the list counts as seeing it on the server, so it only happens while this screen is showing.
  Future<void> load() async {
    timer?.cancel();
    final api = widget.session.api;
    if (api == null || !visible) return;
    final before = reading;
    try {
      final next = (await api.get('additions') as List).cast<Json>();
      if (!mounted) return;
      setState(() {
        added = next;
        if (images.isNotEmpty && !linked) suggestLink();
      });
      if (before && !reading) widget.session.refresh(lists: true).ignore();
    } on ApiError {
      if (!mounted) return; // the line at the bottom of the app already says the server can't be reached
    }
    timer?.cancel();
    if (visible && unsettled) timer = Timer(Duration(seconds: reading ? 1 : 4), load);
  }

  /// The server can't open this link, but this phone can.
  bool get opens =>
      FormBrowser.available && images.isEmpty && fields['text']!.text.trim().length < 200 && fields['url']!.text.trim().startsWith('https://') && closedSite(fields['url']!.text) != null;

  Future<PageText?> readPage(String url) => Navigator.push(context, MaterialPageRoute<PageText>(builder: (_) => ReadPageScreen(url: url)));

  Future<void> openFor(Json a) async {
    final page = await readPage(a['url'] as String);
    if (page != null && mounted) await change(a, 'text', page.text);
  }

  /// Screenshots taken after sharing a link most likely belong to it. It's shown in the box, so you can clear it.
  void suggestLink() {
    linked = true;
    if (fields['url']!.text.isNotEmpty) return;
    final recent = DateTime.now().millisecondsSinceEpoch / 1000 - 1800;
    final waiting = added.where((a) => a['status'] == 'needs_text' && (a['created_at'] as num) > recent).firstOrNull;
    fields['url']!.text = waiting?['url'] as String? ?? '';
  }

  Future<void> pick([Json? a]) async {
    List<Uint8List> found = const [];
    if (!await attempt(context, () async => found = await Alerts.pick()) || !mounted || found.isEmpty) return;
    setState(() {
      images.addAll(found);
      linked = true;
      if (a != null) fields['url']!.text = a['url'] as String? ?? '';
    });
    if (a != null) await save();
  }

  Future<void> change(Json a, String action, [String text = '']) async {
    await attempt(context, () => widget.session.act('additions/${a['id']}', {'action': action, 'text': text}));
    await load();
  }

  Future<void> giveText(Json a) async {
    final clip = (await Clipboard.getData(Clipboard.kTextPlain))?.text ?? '';
    if (!mounted) return;
    final text = await showDialog<String>(context: context, builder: (_) => _TextDialog(clip.length > 60 ? clip : ''));
    if (text != null && text.trim().isNotEmpty && mounted) await change(a, 'text', text);
  }

  Future<void> paste(String key) async {
    final clip = ((await Clipboard.getData(Clipboard.kTextPlain))?.text ?? '').trim();
    if (clip.isEmpty || !mounted) return;
    final (url, text) = splitShared(clip);
    setState(() {
      if (key == 'url') {
        if (url.isNotEmpty) fields['url']!.text = url;
        if (text.isNotEmpty) fields['text']!.text = text;
      } else {
        fields['text']!.text = [fields['text']!.text.trim(), clip].where((t) => t.isNotEmpty).join('\n\n');
      }
    });
  }

  Future<void> save() async {
    if (opens) {
      final short = Uri.parse(fields['url']!.text.trim()).host == 'lnkd.in';
      final page = await readPage(fields['url']!.text.trim());
      if (page == null || !mounted) return;
      fields['text']!.text = page.text;
      if (short) fields['url']!.text = page.url;
    }
    setState(() => busy = true);
    final ok = await attempt(context, () => widget.session.act('jobs', {
      for (final f in fields.entries) f.key: f.value.text.trim(),
      if (images.isNotEmpty) 'images': [for (final i in images) base64Encode(i)],
    }, timeout: const Duration(seconds: 90)));
    if (!mounted) return;
    setState(() {
      busy = false;
      if (!ok) return;
      shared = false;
      images.clear();
      linked = false;
      for (final c in fields.values) {
        c.clear();
      }
    });
    if (!ok) return;
    FocusScope.of(context).unfocus();
    if (scroll.hasClients) scroll.jumpTo(0);
    await load();
  }

  Widget field(String key, String label, {int lines = 1, String? hint}) => Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: TextField(
      controller: fields[key],
      minLines: lines,
      maxLines: lines == 1 ? 1 : 16,
      keyboardType: key == 'url' ? TextInputType.url : null,
      onChanged: (_) => setState(() {}),
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        alignLabelWithHint: true,
        suffixIcon: key == 'url' ? IconButton(tooltip: 'Paste link', icon: const Icon(Icons.content_paste, size: 18), onPressed: () => paste('url')) : null,
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final text = fields['text']!.text.trim(), url = fields['url']!.text.trim();
    final site = text.length < 60 && images.isEmpty ? closedSite(url) : null;
    final wide = isWide(context);
    final lately = [
      if (added.isNotEmpty && images.isEmpty) ...[
        const Heading('Added lately'),
        for (final a in added.take(shared ? 1 : 5)) AdditionTile(session: widget.session, item: a, change: change, giveText: giveText, givePictures: pick, open: openFor),
      ],
    ];
    final form = [
      if (shared)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () => Navigator.pushReplacement(
              context,
              MaterialPageRoute<void>(
                builder: (_) => AddReplyScreen(session: widget.session, shared: widget.shared),
              ),
            ),
            icon: const Icon(Icons.reply, size: 18),
            label: const Text('This is a company\'s reply to me'),
          ),
        ),
      if (images.isNotEmpty) ...[
        Text(images.length == 1 ? '1 picture of the listing' : '${images.length} pictures of the listing', style: T.strong),
        const SizedBox(height: 8),
        SizedBox(
          height: 150,
          child: ListView(
            scrollDirection: Axis.horizontal,
            children: [
              for (final i in images)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: Stack(
                    children: [
                      ClipRRect(borderRadius: BorderRadius.circular(8), child: Image.memory(i, width: 96, height: 150, fit: BoxFit.cover, alignment: Alignment.topCenter, gaplessPlayback: true, semanticLabel: 'Screenshot')),
                      Positioned(
                        right: 0,
                        child: IconButton.filledTonal(
                          tooltip: 'Leave this one out',
                          visualDensity: VisualDensity.compact,
                          icon: const Icon(Icons.close, size: 16),
                          onPressed: busy ? null : () => setState(() => images.remove(i)),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 18),
      ],
      field('url', images.isEmpty ? 'Link' : 'Link to the listing (optional)'),
      if (site != null && !opens)
        Padding(
          padding: const EdgeInsets.only(bottom: 14),
          child: Warn('$site doesn\'t let the server open its pages. ${Alerts.supported ? 'Add screenshots of the listing, or its text.' : 'Copy the listing\'s text there and paste it below too.'}'),
        ),
      field('text', site == null && url.isNotEmpty ? 'Listing text (optional with this link)' : 'Post, message or listing text', lines: 5),
      Align(
        alignment: Alignment.centerLeft,
        child: Wrap(
          children: [
            if (Alerts.supported) TextButton.icon(onPressed: busy ? null : pick, icon: const Icon(Icons.image_outlined, size: 18), label: const Text('Add screenshots')),
            TextButton.icon(onPressed: () => paste('text'), icon: const Icon(Icons.content_paste, size: 18), label: const Text('Paste text')),
          ],
        ),
      ),
      Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          title: const Text('Fill in the details yourself', style: T.body),
          tilePadding: EdgeInsets.zero,
          childrenPadding: const EdgeInsets.only(top: 8),
          iconColor: C.muted,
          collapsedIconColor: C.muted,
          children: [field('company', 'Company or person'), field('title', 'Role'), field('email', 'Contact email')],
        ),
      ),
      const SizedBox(height: 8),
      FilledButton(onPressed: busy || (text.isEmpty && url.isEmpty && images.isEmpty) ? null : save, child: Text(busy ? 'Adding…' : opens ? 'Open and add' : 'Add')),
    ];
    return Scaffold(
      appBar: AppBar(title: const Text('Add a role')),
      body: ScrollPage(
        controller: scroll,
        children: [
          Columns(
            wide
                ? [form, lately]
                : [
                    lately,
                    if (lately.isNotEmpty) const [Heading('Add another'), SizedBox(height: 6)],
                    form,
                  ],
            flex: const [3, 2],
          ),
        ],
      ),
    );
  }
}

/// One thing you added: what happened to it, and what it needs from you.
class AdditionTile extends StatelessWidget {
  const AdditionTile({super.key, required this.session, required this.item, required this.change, required this.giveText, required this.givePictures, required this.open});
  final Session session;
  final Json item;
  final Future<void> Function(Json a, String action) change;
  final Future<void> Function(Json a) giveText, givePictures, open;

  @override
  Widget build(BuildContext context) {
    final a = item;
    final job = a['job'] as Json?;
    final status = a['status'] as String, note = a['note'] as String? ?? '', url = a['url'] as String? ?? '';
    final place = job == null ? null : stages.entries.where((s) => s.value.contains(job['status'])).firstOrNull?.key;
    final reason = job?['filter_reason'] as String? ?? '';
    final score = job?['score'] as int?;
    final source = Uri.tryParse(url)?.host.replaceFirst('www.', '') ?? '';
    final inApp = FormBrowser.available && url.startsWith('https://');
    final waiting = status == 'reading' && note.isNotEmpty;
    final (IconData icon, Color color, String title, String detail) = switch (status) {
      'reading' => (Icons.schedule, C.muted, waiting ? 'Waiting to be read' : 'Reading it now', waiting ? note : 'This usually takes a few seconds.'),
      'added' => (
        Icons.check_circle_outline,
        C.accent,
        place == null ? 'Added' : 'Added, under $place',
        score == null ? 'Working out how well it fits.' : 'Fit $score. ${job?['why'] ?? ''}',
      ),
      'known' => (
        Icons.playlist_add_check,
        C.accent,
        'Already on your list',
        'It\'s under ${place ?? 'Roles'}${place == 'Put away' && reason.isNotEmpty ? ': $reason' : ''}.',
      ),
      'needs_text' => (Icons.content_paste, C.warn, 'Not added yet: needs the listing', note),
      'not_a_role' => (Icons.help_outline, C.warn, 'Not added: no role found', note),
      _ => (Icons.error_outline, C.warn, 'Not added: couldn\'t be read', note),
    };
    final stuck = const {'needs_text', 'not_a_role', 'failed'}.contains(status);
    final about = job != null ? '${roleTitle(job)} at ${job['company']}' : [source, a['text'] as String? ?? '', 'Your screenshots'].firstWhere((t) => t.isNotEmpty);
    return Panel(
      onTap: job == null
          ? null
          : () => Navigator.push(
              context,
              MaterialPageRoute<void>(
                builder: (_) => JobScreen(session: session, id: job['id'] as int),
              ),
            ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1, right: 12),
            child: status == 'reading' && !waiting
                ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : Icon(icon, size: 20, color: color),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: T.strong.copyWith(color: stuck ? C.warn : C.text)),
                Text(
                  [about, when(a['created_at'] as num?)].where((t) => t.isNotEmpty).join(' · '),
                  style: T.small,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                if (detail.trim().isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(detail.trim(), style: T.small.copyWith(color: C.text2)),
                  ),
                if (stuck)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        if (inApp) FilledButton(onPressed: () => open(a), child: const Text('Open and add')),
                        if (Alerts.supported) OutlinedButton(onPressed: () => givePictures(a), child: const Text('Add screenshots')),
                        if (inApp || Alerts.supported)
                          OutlinedButton(onPressed: () => giveText(a), child: const Text('Paste text'))
                        else
                          FilledButton(onPressed: () => giveText(a), child: const Text('Paste text')),
                        if (status == 'failed') OutlinedButton(onPressed: () => change(a, 'again'), child: const Text('Try again')),
                        if (url.isNotEmpty && !inApp) OutlinedButton(onPressed: () => openLink(context, url), child: const Text('Open link')),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          if (job != null)
            const Icon(Icons.chevron_right, color: C.muted)
          else if (stuck)
            IconButton(
              tooltip: 'Remove',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.close, size: 18, color: C.muted),
              onPressed: () => change(a, 'remove'),
            ),
        ],
      ),
    );
  }
}

/// A line above the roles while something you added is being read or needs you.
class AddingBar extends StatelessWidget {
  const AddingBar({super.key, required this.session});
  final Session session;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: session,
    builder: (context, _) {
      final reading = session.summary['adding'] as int? ?? 0, stuck = session.summary['adding_stuck'] as int? ?? 0;
      if (reading + stuck == 0) return const SizedBox();
      final text = stuck > 0
          ? (stuck == 1 ? 'A role you added needs something from you' : '$stuck roles you added need something from you')
          : (reading == 1 ? 'Reading the role you added' : 'Reading $reading roles you added');
      return Material(
        color: C.raised,
        child: InkWell(
          mouseCursor: hand,
          onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => AddScreen(session: session))),
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: pageSide(context), vertical: 12),
            child: Row(
              children: [
                Expanded(
                  child: Text(text, style: T.small.copyWith(color: stuck > 0 ? C.warn : C.text2)),
                ),
                const Icon(Icons.chevron_right, size: 18, color: C.muted),
              ],
            ),
          ),
        ),
      );
    },
  );
}

class _TextDialog extends StatefulWidget {
  const _TextDialog(this.start);
  final String start;
  @override
  State<_TextDialog> createState() => _TextDialogState();
}

class _TextDialogState extends State<_TextDialog> {
  late final text = TextEditingController(text: widget.start);

  @override
  void dispose() {
    text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('The listing\'s text', style: T.h2),
    content: SizedBox(
      width: 520,
      child: TextField(
        controller: text,
        autofocus: true,
        minLines: 6,
        maxLines: 12,
        decoration: const InputDecoration(hintText: 'Company, role and description'),
      ),
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
      FilledButton(onPressed: () => Navigator.pop(context, text.text), child: const Text('Read it')),
    ],
  );
}
