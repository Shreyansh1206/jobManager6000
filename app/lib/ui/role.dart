import 'package:material_ui/material_ui.dart';

import '../core/api.dart';
import 'theme.dart';

/// How you'd apply: the label and icon used everywhere.
const channels = {
  'internshala': ('Internshala', Icons.school_outlined),
  'unstop': ('Unstop', Icons.emoji_events_outlined),
  'linkedin': ('LinkedIn', Icons.work_outline),
  'email': ('Email', Icons.mail_outlined),
  'site': ('Other sites', Icons.language),
  'outreach': ('Founders', Icons.handshake_outlined),
};

/// Hiring posts put everything in one line ("Remote | Engineer | https://..."); keep the part that names the role.
/// Where an application stands, as the server names it.
const statuses = {
  'applied': 'Applied',
  'received': 'Application received',
  'task': 'Task or test to do',
  'interview': 'Interview',
  'waiting': 'Waiting for their answer',
  'offer': 'Offer',
  'rejected': 'Turned down',
};
bool yourMove(Json j) => j['next'] != null || j['stage'] == 'offer';

String roleTitle(Json j) {
  final parts = (j['title'] as String? ?? '').split('|').map((p) => p.trim()).where((p) => p.isNotEmpty);
  final noise = RegExp(r'^(https?:|remote|onsite|on-site|hybrid|full.?time|part.?time|contract)', caseSensitive: false);
  final title = parts.firstWhere((p) => !noise.hasMatch(p), orElse: () => parts.isEmpty ? 'Hiring post' : 'Open to several roles');
  return title.replaceFirst(RegExp(r' internship$', caseSensitive: false), '');
}

List<int> _amounts(String text) => RegExp(r'\d[\d,]*').allMatches(text).map((m) => int.parse(m[0]!.replaceAll(',', ''))).toList();

/// "₹ 15,000 - 20,000 /month" -> "₹15–20k a month".
String shortPay(String text) {
  final n = _amounts(text);
  if (!text.contains('₹') || !text.contains('month') || n.isEmpty || n.length > 2 || n.any((v) => v < 1000)) return text;
  String k(int v) => v % 1000 == 0 ? '${v ~/ 1000}' : (v / 1000).toStringAsFixed(1);
  return '₹${n.map(k).join('–')}k a month';
}

/// The part you can count on comes first: fixed pay when some of the stipend is incentive.
String payText(Json j) {
  final fixed = (j['facts'] as Json?)?['fixed_pay'] as String?;
  return fixed != null ? '${shortPay(fixed)} fixed' : shortPay(j['pay'] as String? ?? '');
}

int topPay(Json j) {
  final text = (j['facts'] as Json?)?['fixed_pay'] as String? ?? j['pay'] as String? ?? '';
  final n = text.contains('₹') && text.contains('month') ? _amounts(text) : const <int>[];
  return n.isEmpty ? 0 : n.last;
}

String? dayText(String? iso) {
  final d = iso == null ? null : DateTime.tryParse(iso);
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  return d == null ? null : '${d.day} ${months[d.month - 1]}';
}

/// The closing date, and whether it's within a week.
(String, bool)? closesText(String? iso) {
  final day = dayText(iso);
  if (day == null) return null;
  final days = DateTime.parse(iso!).difference(DateTime.now()).inHours / 24;
  return ('Closes $day', days < 7);
}

class ScoreBadge extends StatelessWidget {
  const ScoreBadge(this.score, {super.key});
  final int? score;

  @override
  Widget build(BuildContext context) {
    final s = score;
    final color = s == null ? C.faint : (s >= 75 ? C.accent : (s >= 60 ? C.text : C.muted));
    return Semantics(
      label: s == null ? 'Not scored yet' : 'Fit $s out of 100',
      excludeSemantics: true,
      child: Container(
        width: 40,
        height: 32,
        alignment: Alignment.center,
        decoration: BoxDecoration(color: C.raised, borderRadius: BorderRadius.circular(8)),
        child: Text(s?.toString() ?? '–', style: T.strong.copyWith(color: color)),
      ),
    );
  }
}
