import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/alerts.dart';
import '../core/api.dart';
import '../core/session.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';

const _ideas = ['Is the stipend stated?', 'Am I eligible?', 'Would it clash with my classes?', 'What is the selection process?', 'Is this company genuine?'];

/// Questions about one role, answered by Claude on your server. Nothing here goes to the company.
class AskScreen extends StatefulWidget {
  const AskScreen({super.key, required this.session, required this.id, this.company = ''});
  final Session session;
  final int id;
  final String company;
  @override
  State<AskScreen> createState() => _AskScreenState();
}

class _AskScreenState extends State<AskScreen> with WidgetsBindingObserver {
  final text = TextEditingController();
  List<Json>? asked;
  String? problem;
  bool sending = false, visible = true;
  Timer? timer;

  bool get open => asked?.any((q) => _open(q)) ?? false;
  static bool _open(Json q) => q['status'] == 'thinking' || q['status'] == 'searching';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    timer?.cancel();
    if (open) Alerts.check().ignore(); // the answer comes as a notification instead
    text.dispose();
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
      if (open) Alerts.check().ignore();
    }
  }

  /// Reading marks answers as seen on the server, so it only happens while this screen is showing.
  Future<void> load() async {
    timer?.cancel();
    final api = widget.session.api;
    if (api == null || !visible) return;
    try {
      final next = (await api.get('jobs/${widget.id}/questions') as List).cast<Json>();
      if (!mounted) return;
      setState(() {
        asked = next;
        problem = null;
      });
    } on ApiError catch (e) {
      if (!mounted) return;
      setState(() => problem = e.message);
    }
    timer?.cancel();
    if (visible && (open || problem != null)) timer = Timer(Duration(milliseconds: problem == null ? 1200 : 5000), load);
  }

  Future<void> ask(String question) async {
    if (question.trim().isEmpty || sending) return;
    setState(() => sending = true);
    final ok = await attempt(context, () => widget.session.act('jobs/${widget.id}/questions', {'question': question.trim()}));
    if (!mounted) return;
    setState(() => sending = false);
    if (!ok) return;
    if (text.text == question) text.clear();
    await load();
  }

  Widget entry(Json q) {
    final answer = q['answer'] as String? ?? '';
    final quote = q['quote'] as String? ?? '';
    return Padding(
      padding: const EdgeInsets.only(bottom: 22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(q['question'] as String, style: T.h2),
          if (answer.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: SelectableText(answer, style: T.body.copyWith(color: C.text2)),
            ),
          if (quote.isNotEmpty)
            Container(
              margin: const EdgeInsets.only(top: 10),
              padding: const EdgeInsets.only(left: 12),
              decoration: const BoxDecoration(
                border: Border(left: BorderSide(color: C.accent, width: 2)),
              ),
              child: Text('“$quote”', style: T.small),
            ),
          if ((q['sources'] as List).isNotEmpty)
            Wrap(
              children: [
                for (final s in (q['sources'] as List).cast<String>())
                  TextButton(
                    style: TextButton.styleFrom(padding: const EdgeInsets.only(right: 12), textStyle: T.small),
                    onPressed: () => openLink(context, s),
                    child: Text((Uri.tryParse(s)?.host ?? s).replaceFirst('www.', '')),
                  ),
              ],
            ),
          if (_open(q))
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: q['delayed'] == true
                  ? const Text('Claude\'s usage limit is reached. You\'ll get a notification when this is answered.', style: T.small)
                  : Row(
                      children: [
                        const SizedBox.square(dimension: 14, child: CircularProgressIndicator(strokeWidth: 2)),
                        const SizedBox(width: 10),
                        Text(q['status'] == 'searching' ? 'Searching the web too' : 'Checking the listing and research', style: T.small),
                      ],
                    ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final list = asked;
    return Scaffold(
      appBar: AppBar(title: Text(widget.company.isEmpty ? 'Ask about this role' : 'Ask about ${widget.company}')),
      body: Column(
        children: [
          Expanded(
            child: list == null
                ? Center(child: problem == null ? const CircularProgressIndicator() : Text(problem!, style: T.small))
                : ScrollPage(
                    children: [
                      Columns(
                        [
                          [
                            if (problem != null) Warn(problem!),
                            if (list.isEmpty)
                              const Padding(
                                padding: EdgeInsets.only(bottom: 16),
                                child: Text(
                                  'Answers come from the listing, the research on file and, if needed, a web search. Nothing is sent to the company.',
                                  style: T.small,
                                ),
                              ),
                            for (final q in list.reversed) entry(q),
                          ],
                          [
                            Wrap(
                              spacing: 8,
                              runSpacing: 4,
                              children: [
                                for (final idea in _ideas)
                                  if (!list.any((q) => q['question'] == idea))
                                    ActionChip(
                                      mouseCursor: hand,
                                      label: Text(idea),
                                      side: const BorderSide(color: C.line),
                                      backgroundColor: C.surface,
                                      onPressed: sending ? null : () => ask(idea),
                                    ),
                              ],
                            ),
                          ],
                        ],
                        flex: const [3, 2],
                      ),
                    ],
                  ),
          ),
          Container(
            decoration: const BoxDecoration(
              color: C.surface,
              border: Border(top: BorderSide(color: C.line)),
            ),
            child: SafeArea(
              top: false,
              child: Padding(
                padding: EdgeInsets.fromLTRB(pageSide(context), 10, pageSide(context) - 8, 10),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Expanded(
                      child: TextField(
                        controller: text,
                        minLines: 1,
                        maxLines: 4,
                        maxLength: 1000,
                        textInputAction: TextInputAction.send,
                        onSubmitted: ask,
                        decoration: const InputDecoration(hintText: 'Ask anything about this role', counterText: ''),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Ask',
                      icon: const Icon(Icons.send, color: C.accent),
                      onPressed: sending ? null : () => ask(text.text),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
