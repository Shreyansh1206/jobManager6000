import 'package:material_ui/material_ui.dart';

import 'core/alerts.dart';
import 'core/api.dart';
import 'core/filler.dart';
import 'core/workspace.dart';
import 'core/session.dart';
import 'core/vault.dart';
import 'screens/add.dart';
import 'screens/ask.dart';
import 'screens/conversations.dart';
import 'screens/drafts.dart';
import 'screens/job.dart';
import 'screens/jobs.dart';
import 'screens/pair.dart';
import 'screens/report.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  Filler.current = Filler.find();
  Workspace.current = Workspace.find();
  runApp(JobManagerApp(session: Session(FileStore(), vault: Vault.forDevice())));
}

class JobManagerApp extends StatefulWidget {
  const JobManagerApp({super.key, required this.session});
  final Session session;
  @override
  State<JobManagerApp> createState() => _JobManagerAppState();
}

class _JobManagerAppState extends State<JobManagerApp> with WidgetsBindingObserver {
  final navigator = GlobalKey<NavigatorState>();
  final tab = ValueNotifier(0);
  bool wasPaired = false;
  bool wasBusy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.session.addListener(_changed);
    widget.session.load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.session.removeListener(_changed);
    widget.session.stop();
    super.dispose();
  }

  void _changed() {
    final s = widget.session;
    if (s.paired != wasPaired || s.busy != wasBusy) {
      if (!s.paired) navigator.currentState?.popUntil((r) => r.isFirst);
      if (s.paired && !wasPaired) Alerts.start().then((_) => Alerts.listen(open)).ignore();
      wasPaired = s.paired;
      wasBusy = s.busy;
      s.start();
    }
  }

  /// A tapped notification: go to its tab, and to the role if it's about one.
  void open(Json target) {
    if (!widget.session.paired) return;
    navigator.currentState?.popUntil((r) => r.isFirst);
    if (target['screen'] == 'add') {
      navigator.currentState?.push(MaterialPageRoute<void>(builder: (_) => AddScreen(session: widget.session, shared: target['text'] as String? ?? '', images: Alerts.pictures(target['images']))));
      return;
    }
    tab.value = const {'roles': 0, 'drafts': 1, 'replies': 2, 'report': 3}[target['screen']] ?? 0;
    final id = target['job_id'] as int? ?? 0;
    if (id > 0) navigator.currentState?.push(MaterialPageRoute<void>(builder: (_) => JobScreen(session: widget.session, id: id)));
    if (id > 0 && target['screen'] == 'ask') navigator.currentState?.push(MaterialPageRoute<void>(builder: (_) => AskScreen(session: widget.session, id: id)));
    widget.session.refresh(lists: true).ignore();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      widget.session.refresh();
      widget.session.start();
      widget.session.mailbox.check().ignore();
    } else if (state == AppLifecycleState.paused) {
      widget.session.stop();
    }
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Job Manager',
        debugShowCheckedModeBanner: false,
        theme: buildTheme(),
        navigatorKey: navigator,
        home: ListenableBuilder(
          listenable: widget.session,
          builder: (context, _) {
            if (!widget.session.ready) return const Scaffold();
            return widget.session.paired ? Shell(session: widget.session, tab: tab) : PairScreen(session: widget.session);
          },
        ),
      );
}

class Shell extends StatefulWidget {
  const Shell({super.key, required this.session, required this.tab});
  final ValueNotifier<int> tab;
  final Session session;
  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  int get tab => widget.tab.value;

  @override
  void initState() {
    super.initState();
    widget.tab.addListener(_moved);
  }

  @override
  void dispose() {
    widget.tab.removeListener(_moved);
    super.dispose();
  }

  void _moved() => setState(() {});

  Widget badge(IconData icon, Object? count) =>
      Badge(isLabelVisible: count is int && count > 0, label: Text('$count'), backgroundColor: C.warn, textColor: C.bg, child: Icon(icon));

  @override
  Widget build(BuildContext context) {
    final s = widget.session;
    final wide = MediaQuery.sizeOf(context).width >= 840;
    final tabs = [
      (const Icon(Icons.work_outline) as Widget, 'Roles'),
      (badge(Icons.edit_outlined, s.summary['drafts']), 'Drafts'),
      (badge(Icons.forum_outlined, s.summary['replies']), 'Replies'),
      (const Icon(Icons.insights_outlined), 'Report'),
    ];
    final screens = [JobsScreen(session: s), DraftsScreen(session: s), ConversationsScreen(session: s), ReportScreen(session: s)];
    return Scaffold(
      body: Column(children: [
        Expanded(
          child: Row(children: [
            if (wide)
              SideMenu(tabs: tabs, selected: tab, pick: (i) => widget.tab.value = i),
            Expanded(
              // Margins are worked out from the space that's left beside the menu.
              child: LayoutBuilder(
                key: const ValueKey('screens'),
                builder: (context, box) => MediaQuery(
                  data: MediaQuery.of(context).copyWith(size: box.biggest),
                  child: IndexedStack(index: tab, children: screens),
                ),
              ),
            ),
          ]),
        ),
        if (s.problem != null)
          Container(width: double.infinity, color: C.raised, padding: const EdgeInsets.all(10), child: Text(s.problem!, style: T.small.copyWith(color: C.warn)))
        else if (s.busy)
          const LinearProgressIndicator(minHeight: 2),
        UpdateBar(offered: s.summary['app'] as Json?),
      ]),
      bottomNavigationBar: wide ? null : NavigationBar(
        selectedIndex: tab,
        onDestinationSelected: (i) => widget.tab.value = i,
        destinations: [for (final (icon, label) in tabs) NavigationDestination(icon: icon, label: label)],
      ),
    );
  }
}

/// The tabs, down the side of a wide window.
class SideMenu extends StatelessWidget {
  const SideMenu({super.key, required this.tabs, required this.selected, required this.pick});
  final List<(Widget, String)> tabs;
  final int selected;
  final ValueChanged<int> pick;

  @override
  Widget build(BuildContext context) => Material(
        color: C.surface,
        child: SizedBox(
          width: 88,
          height: double.infinity,
          child: ListView(padding: const EdgeInsets.all(8), children: [
            for (final (i, (icon, label)) in tabs.indexed)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Semantics(
                  selected: i == selected,
                  button: true,
                  child: InkWell(
                    mouseCursor: hand,
                    borderRadius: BorderRadius.circular(10),
                    onTap: () => pick(i),
                    child: Ink(
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      decoration: BoxDecoration(color: i == selected ? C.raised : null, borderRadius: BorderRadius.circular(10)),
                      child: Column(children: [
                        IconTheme(data: IconThemeData(color: i == selected ? C.accent : C.muted), child: icon),
                        const SizedBox(height: 4),
                        Text(label, style: T.small.copyWith(color: i == selected ? C.text : C.muted)),
                      ]),
                    ),
                  ),
                ),
              ),
          ]),
        ),
      );
}

/// Shown when your server has a newer version of this app.
class UpdateBar extends StatefulWidget {
  const UpdateBar({super.key, required this.offered});
  final Json? offered;
  @override
  State<UpdateBar> createState() => _UpdateBarState();
}

class _UpdateBarState extends State<UpdateBar> {
  int? build_;
  bool busy = false;

  @override
  void initState() {
    super.initState();
    Alerts.build().then((b) {
      if (mounted) setState(() => build_ = b);
    });
  }

  Future<void> install() async {
    setState(() => busy = true);
    await attempt(context, () => Alerts.update(widget.offered!['sha256'] as String));
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final offered = widget.offered;
    if (!Alerts.supported || offered == null || build_ == null || (offered['build'] as int) <= build_!) return const SizedBox();
    return Container(
      color: C.raised,
      padding: const EdgeInsets.fromLTRB(16, 8, 12, 8),
      child: Row(children: [
        Expanded(child: Text(busy ? 'Getting version ${offered['version']}…' : 'Version ${offered['version']} is ready', style: T.body)),
        FilledButton(onPressed: busy ? null : install, child: const Text('Update')),
      ]),
    );
  }
}
