import 'package:material_ui/material_ui.dart';

import '../core/alerts.dart';
import '../core/api.dart';
import '../core/session.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'college_mail.dart';

class ReportScreen extends StatelessWidget {
  const ReportScreen({super.key, required this.session});
  final Session session;

  @override
  Widget build(BuildContext context) {
    final s = session.summary;
    final paused = s['paused'] == true;
    final counts = s['counts'] as Json? ?? const {};
    return Scaffold(
      appBar: AppBar(title: const Text('Report')),
      body: Loader<Json>(
        session: session,
        load: (api) async => await api.get('report') as Json,
        builder: (context, r) => ScrollPage(
          children: [
            Columns(
              [
                [
                  if (isWide(context)) const Heading('Today'),
                  Panel(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            for (final (label, n) in [
                              ('To review', counts['new']),
                              ('Applied', counts['applied']),
                              ('Talking', counts['in conversation']),
                              ('Sent today', s['sent_today']),
                            ])
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text('${n ?? 0}', style: T.h1),
                                    Text(label, style: T.small, maxLines: 1, overflow: TextOverflow.ellipsis),
                                  ],
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Text('Last search ${when(s['last_search'] as num?)}', style: T.small),
                        if ((s['briefs_left'] as int? ?? 0) > 0) Text('${s['briefs_left']} briefs still to write', style: T.small),
                        if (s['mail_ready'] == false) const Warn('Gmail isn\'t connected on the server.'),
                        for (final f in s['failed_sources'] as List? ?? const []) Warn('Source failed: $f'),
                        for (final f in (r['failed_tasks'] as List).cast<Json>()) Warn('${f['kind']} failed: ${f['error']}'),
                      ],
                    ),
                  ),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      FilledButton(
                        onPressed: () => attempt(context, () => session.act('control', {'action': 'search'}), 'Searching'),
                        child: const Text('Search now'),
                      ),
                      OutlinedButton(
                        onPressed: () => attempt(
                          context,
                          () => session.act('control', {'action': paused ? 'resume' : 'pause'}),
                          paused ? 'Sending resumed' : 'Sending paused',
                        ),
                        child: Text(paused ? 'Resume sending' : 'Pause sending'),
                      ),
                      OutlinedButton(onPressed: session.forget, child: const Text('Disconnect this device')),
                    ],
                  ),
                  if (session.mailbox.available) ...[const Heading('College mail'), CollegeMailPanel(session: session)],
                  if (Alerts.supported) ...[const Heading('Notifications'), AlertsPanel(session: session)],
                ],
                [
                  const Heading('Activity'),
                  for (final e in (r['events'] as List).cast<Json>())
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(
                        [when(e['ts'] as num), if (e['company'] != null) e['company'], e['detail']].join(' · '),
                        style: T.small.copyWith(color: C.text2),
                      ),
                    ),
                ],
              ],
              flex: const [2, 3],
            ),
          ],
        ),
      ),
    );
  }
}

class AlertsPanel extends StatefulWidget {
  const AlertsPanel({super.key, required this.session});
  final Session session;
  @override
  State<AlertsPanel> createState() => _AlertsPanelState();
}

class _AlertsPanelState extends State<AlertsPanel> with WidgetsBindingObserver {
  bool? allowed;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    read();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) read(); // you may be coming back from the phone's settings
  }

  Future<void> read() async {
    final now = await Alerts.allowed();
    if (mounted) setState(() => allowed = now);
  }

  Future<void> test() async {
    final sent = await attempt(context, () => widget.session.act('control', {'action': 'test_notice'}), 'It should appear in a few seconds');
    if (sent) await Alerts.check();
  }

  @override
  Widget build(BuildContext context) => Panel(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          allowed == false
              ? 'Off. Allow notifications for Job Manager in your phone\'s settings.'
              : 'On, for replies, strong matches and emails that fail. Checked about every 15 minutes while Tailscale is connected.',
          style: T.small.copyWith(color: allowed == false ? C.warn : C.text2),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            if (allowed != false) OutlinedButton(onPressed: test, child: const Text('Send a test')),
            OutlinedButton(onPressed: Alerts.settings, child: const Text('Phone settings')),
          ],
        ),
      ],
    ),
  );
}
