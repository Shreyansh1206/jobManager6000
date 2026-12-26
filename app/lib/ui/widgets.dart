import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/api.dart';
import '../core/session.dart';
import 'theme.dart';

void say(BuildContext context, String text) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));
}

/// Runs an action and reports why it was refused. Returns whether it worked.
Future<bool> attempt(BuildContext context, Future<void> Function() action, [String? done]) async {
  try {
    await action();
    if (done != null && context.mounted) say(context, done);
    return true;
  } on ApiError catch (e) {
    if (context.mounted) say(context, e.message);
    return false;
  }
}

Future<void> openLink(BuildContext context, String url) async {
  final uri = Uri.tryParse(url);
  final safe = uri != null && (uri.scheme == 'https' || uri.scheme == 'http');
  var opened = false;
  try {
    opened = safe && await launchUrl(uri, mode: LaunchMode.externalApplication);
  } on Exception {
    // Reported below.
  }
  if (!opened && context.mounted) say(context, 'Couldn\'t open the link');
}

String when(num? seconds) {
  if (seconds == null) return 'never';
  final t = DateTime.fromMillisecondsSinceEpoch((seconds * 1000).round());
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  return '${t.day} ${months[t.month - 1]}, ${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
}

/// How long ago something was found.
String ago(num seconds) {
  final minutes = (DateTime.now().millisecondsSinceEpoch / 1000 - seconds) ~/ 60;
  if (minutes < 60) return minutes < 2 ? 'Just now' : '$minutes min ago';
  return minutes < 1440 ? '${minutes ~/ 60} h ago' : '${minutes ~/ 1440} d ago';
}

/// Loads data, reloads when the session changes, and keeps showing the old data if a reload fails.
class Loader<D> extends StatefulWidget {
  const Loader({super.key, required this.session, required this.load, required this.builder, this.wrap});
  final Session session;
  final Future<D> Function(Api api) load;
  final Widget Function(BuildContext context, D data) builder;

  /// Puts the page frame around it, for screens whose buttons depend on the data.
  final Widget Function(Widget body, D? data)? wrap;

  @override
  State<Loader<D>> createState() => _LoaderState<D>();
}

class _LoaderState<D> extends State<Loader<D>> {
  D? data;
  String? error;
  int seen = 0;
  int request = 0;

  @override
  void initState() {
    super.initState();
    seen = widget.session.version;
    widget.session.addListener(_changed);
    _load();
  }

  @override
  void dispose() {
    widget.session.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (seen != widget.session.version) {
      seen = widget.session.version;
      _load();
    }
  }

  Future<void> _load() async {
    final api = widget.session.api;
    if (api == null) return;
    final mine = ++request; // a slow older answer must not replace a newer one
    try {
      final next = await widget.load(api);
      if (mounted && mine == request) {
        setState(() {
          data = next;
          error = null;
        });
      }
    } on ApiError catch (e) {
      if (mounted && mine == request) setState(() => error = e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final body = _body(context);
    return widget.wrap?.call(body, data) ?? body;
  }

  Widget _body(BuildContext context) {
    final shown = data;
    if (shown == null) {
      if (error == null) return const Center(child: CircularProgressIndicator());
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(error!, style: T.body),
            const SizedBox(height: 12),
            OutlinedButton(onPressed: _load, child: const Text('Try again')),
          ],
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: () async {
        await widget.session.refresh();
        await _load();
      },
      child: widget.builder(context, shown),
    );
  }
}

/// Whether there's room to put things side by side.
bool isWide(BuildContext context) => MediaQuery.sizeOf(context).width >= 840;

/// The margin at the sides of a page. A narrow page is one column of text or fields, which gets hard to read when it's wide.
double pageSide(BuildContext context, {bool narrow = false}) {
  final width = MediaQuery.sizeOf(context).width;
  return ((width - (narrow ? 760 : 1480)) / 2).clamp(isWide(context) ? 28.0 : 16.0, double.infinity);
}

/// Parts of a page next to each other in a wide window, and one after another on a phone. Empty parts take no room.
class Columns extends StatelessWidget {
  const Columns(this.parts, {super.key, this.flex = const []});
  final List<List<Widget>> parts;

  /// How the width is shared, in the order of [parts]. Equal if left out.
  final List<int> flex;

  @override
  Widget build(BuildContext context) {
    final shown = [
      for (final (i, p) in parts.indexed)
        if (p.isNotEmpty) (i < flex.length ? flex[i] : 1, p),
    ];
    Widget column(List<Widget> children) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children);
    if (!isWide(context)) return column([for (final (_, p) in shown) ...p]);
    if (shown.length == 1) {
      return Align(
        alignment: Alignment.centerLeft,
        child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 860), child: column(shown.first.$2)),
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final (i, (share, p)) in shown.indexed) ...[if (i > 0) const SizedBox(width: 32), Expanded(flex: share, child: column(p))],
      ],
    );
  }
}

/// Cards in rows of as many as fit: one on a phone, two or three on a laptop.
List<Widget Function()> cardRows(BuildContext context, List<Widget> cards) {
  final fit = ((MediaQuery.sizeOf(context).width - 2 * pageSide(context)) / 400).floor().clamp(1, 3);
  if (fit == 1) return [for (final c in cards) () => c];
  return [
    for (var i = 0; i < cards.length; i += fit)
      () => IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var k = i; k < i + fit; k++) ...[if (k > i) const SizedBox(width: 12), Expanded(child: k < cards.length ? cards[k] : const SizedBox())],
          ],
        ),
      ),
  ];
}

/// A scrolling page that can always be pulled to refresh.

class ScrollPage extends StatelessWidget {
  const ScrollPage({super.key, required this.children, this.empty, this.controller, this.narrow = false});
  final bool narrow;
  final ScrollController? controller;
  final List<Widget> children;
  final String? empty;

  @override
  Widget build(BuildContext context) {
    final side = pageSide(context, narrow: narrow);
    return ListView(
      controller: controller,
      physics: const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.fromLTRB(side, 8, side, 40),
      children: children.isEmpty && empty != null
          ? [
              Padding(
                padding: const EdgeInsets.only(top: 60),
                child: Text(empty!, style: T.small, textAlign: TextAlign.center),
              ),
            ]
          : children,
    );
  }
}

class Panel extends StatelessWidget {
  const Panel({super.key, required this.child, this.onTap});
  final Widget child;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Material(
      color: C.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        mouseCursor: hand,
        onTap: onTap,
        child: Padding(padding: const EdgeInsets.all(14), child: child),
      ),
    ),
  );
}

class Warn extends StatelessWidget {
  const Warn(this.text, {super.key});
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 4),
    child: Text(text, style: T.small.copyWith(color: C.warn)),
  );
}

/// An icon with a short fact next to it.
class Fact extends StatelessWidget {
  const Fact(this.icon, this.text, {super.key, this.color = C.text2});
  final IconData icon;
  final String text;
  final Color color;
  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(icon, size: 15, color: color == C.text2 ? C.muted : color),
      const SizedBox(width: 5),
      Flexible(
        child: Text(
          text,
          style: T.small.copyWith(color: color),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
    ],
  );
}

class Heading extends StatelessWidget {
  const Heading(this.text, {super.key});
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(0, 20, 0, 8),
    child: Text(text, style: T.h2),
  );
}

/// Asks Claude to change something it wrote. [ask] returns whether it worked, so a failed request keeps your words.
class CorrectionBox extends StatefulWidget {
  const CorrectionBox({super.key, required this.ask, this.enabled = true, this.note = '', this.undo});
  final Future<bool> Function(String instruction) ask;
  final bool enabled;

  /// What the last correction changed.
  final String note;
  final VoidCallback? undo;
  @override
  State<CorrectionBox> createState() => _CorrectionBoxState();
}

class _CorrectionBoxState extends State<CorrectionBox> {
  final text = TextEditingController();
  bool working = false;

  @override
  void dispose() {
    text.dispose();
    super.dispose();
  }

  Future<void> send() async {
    FocusScope.of(context).unfocus();
    setState(() => working = true);
    final ok = await widget.ask(text.text.trim());
    if (!mounted) return;
    setState(() {
      working = false;
      if (ok) text.clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    final free = widget.enabled && !working;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          controller: text,
          readOnly: !free,
          onChanged: (_) => setState(() {}),
          minLines: 1,
          maxLines: 5,
          decoration: InputDecoration(
            labelText: 'Ask for a correction',
            hintText: 'Make it shorter, mention my SQL work',
            suffixIcon: working
                ? const Padding(
                    padding: EdgeInsets.all(14),
                    child: SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                  )
                : IconButton(
                    tooltip: 'Correct the draft',
                    icon: const Icon(Icons.auto_awesome, size: 20),
                    onPressed: free && text.text.trim().isNotEmpty ? send : null,
                  ),
          ),
        ),
        if (working)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text('Correcting it. This usually takes a few seconds.', style: T.small),
          )
        else if (widget.undo != null)
          Row(
            children: [
              Expanded(child: Text(widget.note, style: T.small)),
              TextButton(onPressed: free ? widget.undo : null, child: const Text('Undo')),
            ],
          ),
      ],
    );
  }
}
