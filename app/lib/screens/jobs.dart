import 'package:material_ui/material_ui.dart';

import '../core/api.dart';
import '../core/session.dart';
import '../ui/role.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'add.dart';
import 'job.dart';
import 'linkedin.dart';

/// The four places a role can be, and the server states each one covers.
const stages = {
  'To review': ['new'],
  'Working on': ['preparing', 'doing myself'],
  'Applied': ['applied', 'in conversation'],
  'Put away': ['skipped', 'filtered'],
};
const sorts = {'fit': 'Best fit', 'deadline': 'Closing soonest', 'pay': 'Highest fixed pay', 'newest': 'Newest'};
const trackNames = {'sde': 'Software', 'data': 'Data', 'ml': 'ML and AI', 'mobile': 'Mobile'};
const pageSize = 200;

typedef Section = ({String title, String? hint, List<Json> roles});

List<Section> sectionsFor(String stage, String sort, List<Json> roles) {
  Section part(String title, String? hint, bool Function(Json j) test) => (title: title, hint: hint, roles: roles.where(test).toList());
  final List<Section> all;
  if (stage == 'Working on') {
    all = [part('Being prepared', null, (j) => j['status'] == 'preparing'), part('Doing myself', null, (j) => j['status'] == 'doing myself')];
  } else if (stage == 'Applied') {
    bool next(Json j) => yourMove(j) && j['stage'] != 'rejected';
    bool over(Json j) => j['stage'] == 'rejected';
    all = [
      part('Your move', null, next),
      part('Talking', null, (j) => !next(j) && !over(j) && j['status'] == 'in conversation'),
      part('Waiting to hear back', null, (j) => !next(j) && !over(j) && j['status'] == 'applied'),
      part('Turned down', null, over),
    ];
  } else if (stage == 'Put away') {
    all = [part('Skipped by you', null, (j) => j['status'] == 'skipped'), part('Filtered out', 'Didn\'t meet your rules', (j) => j['status'] == 'filtered')];
  } else {
    bool lead(Json j) => j['channel'] == 'outreach';
    bool risky(Json j) => !lead(j) && j['trust'] == 'caution';
    bool plain(Json j) => !lead(j) && !risky(j);
    int? score(Json j) => j['score'] as int?;
    all = [
      if (sort == 'fit') ...[
        part('Strong fit', null, (j) => plain(j) && (score(j) ?? 0) >= 75),
        part('Good fit', null, (j) => plain(j) && (score(j) ?? 0) >= 60 && score(j)! < 75),
        part('Long shots', null, (j) => plain(j) && score(j) != null && score(j)! < 60),
        part('Not scored yet', null, (j) => plain(j) && score(j) == null),
      ] else
        part('Internships', null, plain),
      part('Founders to write to', 'Hiring, but no internship advertised', lead),
      part('Check the company first', 'Mass posting, nothing independent found', risky),
    ];
  }
  return all.where((s) => s.roles.isNotEmpty).toList();
}

class JobsScreen extends StatefulWidget {
  const JobsScreen({super.key, required this.session});
  final Session session;
  @override
  State<JobsScreen> createState() => _JobsScreenState();
}

class _JobsScreenState extends State<JobsScreen> {
  String stage = 'To review';
  String channel = '';
  String track = '';
  String sort = 'fit';
  String query = '';
  bool searching = false;
  final closed = {'Check the company first'};

  Future<List<Json>> load(Api api) async {
    final all = <Json>[];
    for (var page = 0; page < 5; page++) {
      final part = await api.get('jobs', {'view': stages[stage]!.join(','), 'offset': '${page * pageSize}', 'limit': '$pageSize'}) as List;
      all.addAll(part.cast<Json>());
      if (part.length < pageSize) break;
    }
    return all;
  }

  List<Json> arrange(List<Json> all) {
    final words = query.toLowerCase().trim();
    final shown = all
        .where(
          (j) =>
              (channel.isEmpty || j['channel'] == channel) &&
              (track.isEmpty || j['track'] == track) &&
              (words.isEmpty || '${j['company']} ${j['title']} ${j['summary']}'.toLowerCase().contains(words)),
        )
        .toList();
    int by(Comparable<Object> a, Comparable<Object> b) => a.compareTo(b);
    switch (sort) {
      case 'deadline':
        shown.sort((a, b) => by(a['apply_by'] as String? ?? '9999', b['apply_by'] as String? ?? '9999'));
      case 'pay':
        shown.sort((a, b) => by(topPay(b), topPay(a)));
      case 'newest':
        shown.sort((a, b) => by(b['found_at'] as num? ?? 0, a['found_at'] as num? ?? 0));
    }
    return shown;
  }

  Widget stageTab(String name, int count) {
    final on = stage == name;
    return Expanded(
      child: InkWell(
        mouseCursor: hand,
        onTap: () => setState(() {
          stage = name;
          channel = '';
        }),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 10),
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(color: on ? C.accent : C.line, width: on ? 2 : 1),
            ),
          ),
          child: Column(
            children: [
              Text('$count', style: T.strong.copyWith(color: on ? C.text : C.muted)),
              Text(
                name,
                style: T.small.copyWith(color: on ? C.text : C.muted),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget chip(String label, bool on, VoidCallback tap, {IconData? icon, Color back = C.surface}) => ChoiceChip(
    mouseCursor: hand,
    avatar: icon == null ? null : Icon(icon, size: 16, color: on ? C.bg : C.muted),
    label: Text(label, style: T.small.copyWith(color: on ? C.bg : C.text2)),
    selected: on,
    showCheckmark: false,
    selectedColor: C.accent,
    backgroundColor: back,
    side: BorderSide.none,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
    onSelected: (_) => tap(),
  );

  Future<void> filters() => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (context) => StatefulBuilder(
      builder: (context, redraw) {
        void pick(VoidCallback change) {
          setState(change);
          redraw(() {});
        }

        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Heading('Sort by'),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [for (final s in sorts.entries) chip(s.value, sort == s.key, () => pick(() => sort = s.key), back: C.raised)],
                ),
                const Heading('Kind of work'),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    chip('Any', track.isEmpty, () => pick(() => track = ''), back: C.raised),
                    for (final t in trackNames.entries) chip(t.value, track == t.key, () => pick(() => track = t.key), back: C.raised),
                  ],
                ),
                const SizedBox(height: 20),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Done')),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );

  Widget sectionHeader(Section s) {
    final open = !closed.contains(s.title);
    return InkWell(
      mouseCursor: hand,
      onTap: () => setState(() => open ? closed.add(s.title) : closed.remove(s.title)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(2, 18, 2, 10),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text.rich(
                    TextSpan(
                      text: s.title,
                      style: T.h2,
                      children: [
                        TextSpan(
                          text: '  ${s.roles.length}',
                          style: T.body.copyWith(color: C.muted),
                        ),
                      ],
                    ),
                  ),
                  if (s.hint != null) Text(s.hint!, style: T.small),
                ],
              ),
            ),
            Icon(open ? Icons.expand_less : Icons.expand_more, color: C.muted, semanticLabel: open ? 'Hide' : 'Show'),
          ],
        ),
      ),
    );
  }

  Widget list(List<Json> all) {
    final shown = arrange(all);
    final sections = sectionsFor(stage, sort, shown);
    final counts = <String, int>{};
    for (final j in all) {
      counts.update(j['channel'] as String? ?? 'site', (n) => n + 1, ifAbsent: () => 1);
    }
    final left = widget.session.summary['briefs_left'] as int? ?? 0;
    final rows = <Widget Function()>[
      for (final s in sections) ...[
        () => sectionHeader(s),
        if (!closed.contains(s.title) || query.isNotEmpty)
          ...cardRows(context, [for (final j in s.roles) JobTile(key: ValueKey(j['id']), session: widget.session, job: j)]),
      ],
    ];
    final side = pageSide(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (counts.length > 1)
          SizedBox(
            height: 52,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: EdgeInsets.symmetric(horizontal: side),
              children: [
                for (final (key, label, icon) in [('', 'All', null), for (final c in channels.entries) (c.key, c.value.$1, c.value.$2)])
                  if (key.isEmpty || counts.containsKey(key))
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: Center(
                        child: chip('$label ${key.isEmpty ? all.length : counts[key]}', channel == key, () => setState(() => channel = key), icon: icon),
                      ),
                    ),
              ],
            ),
          ),
        if (left > 0 && stage == 'To review')
          Padding(
            padding: EdgeInsets.fromLTRB(side, 4, side, 0),
            child: Fact(Icons.auto_awesome_outlined, 'Researching companies and writing briefs, $left to go'),
          ),
        Expanded(
          child: rows.isEmpty
              ? ScrollPage(empty: all.isEmpty ? 'Nothing here yet.' : 'Nothing matches those filters.', children: const [])
              : ListView.builder(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: EdgeInsets.fromLTRB(side, 0, side, 40),
                  itemCount: rows.length,
                  itemBuilder: (_, i) => rows[i](),
                ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final counts = widget.session.summary['counts'] as Json? ?? const {};
    final filtered = track.isNotEmpty || sort != 'fit';
    return Scaffold(
      appBar: AppBar(
        title: searching
            ? TextField(
                autofocus: true,
                onChanged: (v) => setState(() => query = v),
                decoration: const InputDecoration(hintText: 'Company, role or skill'),
              )
            : const Text('Roles'),
        actions: [
          IconButton(
            tooltip: searching ? 'Close search' : 'Search',
            icon: Icon(searching ? Icons.close : Icons.search),
            onPressed: () => setState(() {
              searching = !searching;
              query = '';
            }),
          ),
          IconButton(
            tooltip: 'Newest on LinkedIn',
            icon: const Icon(Icons.bolt_outlined),
            onPressed: () => showModalBottomSheet<void>(
              context: context,
              isScrollControlled: true,
              builder: (_) => LinkedInSheet(session: widget.session),
            ),
          ),
          IconButton(
            tooltip: 'Sort and filter',
            icon: Badge(isLabelVisible: filtered, backgroundColor: C.accent, child: const Icon(Icons.tune)),
            onPressed: filters,
          ),
          IconButton(
            tooltip: 'Add something you found',
            icon: const Icon(Icons.add),
            onPressed: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => AddScreen(session: widget.session))),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: EdgeInsets.symmetric(horizontal: isWide(context) ? pageSide(context) : 0),
            child: Row(children: [for (final s in stages.entries) stageTab(s.key, s.value.fold(0, (n, status) => n + (counts[status] as int? ?? 0)))]),
          ),
          AddingBar(session: widget.session),
          Expanded(
            child: Loader<List<Json>>(key: ValueKey(stage), session: widget.session, load: load, builder: (context, all) => list(all)),
          ),
        ],
      ),
    );
  }
}

class JobTile extends StatelessWidget {
  const JobTile({super.key, required this.session, required this.job});
  final Session session;
  final Json job;

  Future<void> skip(BuildContext context) async {
    final path = 'jobs/${job['id']}/decide';
    final messenger = ScaffoldMessenger.of(context);
    if (!await attempt(context, () => session.act(path, {'action': 'skip'}))) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text('Skipped ${job['company']}'),
          action: SnackBarAction(label: 'Undo', textColor: C.accent, onPressed: () => session.act(path, {'action': 'new'}).ignore()),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final j = job;
    final facts = j['facts'] as Json? ?? const {};
    final pay = payText(j);
    final closes = closesText(j['apply_by'] as String?);
    final about = j['summary'] as String? ?? j['why'] as String? ?? '';
    final (channelName, channelIcon) = channels[j['channel']] ?? channels['site']!;
    return Panel(
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (_) => JobScreen(session: session, id: j['id'] as int),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(roleTitle(j), style: T.strong, maxLines: 2, overflow: TextOverflow.ellipsis),
                    const SizedBox(height: 2),
                    Text(
                      j['company'] as String? ?? '',
                      style: T.small.copyWith(color: C.text2),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              ScoreBadge(j['score'] as int?),
            ],
          ),
          if (about.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                about,
                style: T.small.copyWith(color: C.text2),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          if (j['next'] case final Json n)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Fact(Icons.arrow_forward, '${n['title']}${n['due'] == null ? '' : ', by ${dayText(n['due'] as String)}'}', color: C.warn),
            ),
          const SizedBox(height: 10),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: Wrap(
                  spacing: 14,
                  runSpacing: 6,
                  children: [
                    if (j['stage'] != null) Fact(Icons.flag_outlined, statuses[j['stage']] ?? '', color: C.accent),
                    if (pay.isNotEmpty) Fact(Icons.payments_outlined, pay),
                    if (facts['duration'] != null) Fact(Icons.schedule, facts['duration'] as String),
                    if (closes != null) Fact(Icons.event_outlined, closes.$1, color: closes.$2 ? C.warn : C.text2),
                    Fact(channelIcon, channelName),
                    if (j['status'] == 'new' && j['found_at'] != null) Fact(Icons.fiber_new_outlined, ago(j['found_at'] as num)),
                    if ((j['unusual'] as List).isNotEmpty) const Fact(Icons.assignment_outlined, 'Extra task', color: C.warn),
                    if (j['filter_reason'] != null) Fact(Icons.filter_alt_outlined, '${j['filter_reason']}'),
                  ],
                ),
              ),
              if (j['status'] == 'new')
                SizedBox(
                  height: 32,
                  child: IconButton(
                    tooltip: 'Skip',
                    padding: EdgeInsets.zero,
                    icon: const Icon(Icons.close, size: 20, color: C.muted),
                    onPressed: () => skip(context),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Splits shared text into its link and the words around it.
(String url, String text) splitShared(String shared) {
  final url = RegExp(r'https?://[^\s<>"]+').firstMatch(shared)?.group(0) ?? '';
  return (url, shared.replaceFirst(url, '').trim());
}
