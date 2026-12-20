import 'package:material_ui/material_ui.dart';

import '../core/api.dart';
import '../core/session.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';

/// Returns whether you signed in.
Future<bool> signInToCollegeMail(BuildContext context, Session session) async =>
    await showDialog<bool>(context: context, builder: (_) => _SignIn(session)) ?? false;

class CollegeMailPanel extends StatelessWidget {
  const CollegeMailPanel({super.key, required this.session});
  final Session session;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([session, session.mailbox]),
        builder: (context, _) {
          final box = session.mailbox;
          final checked = session.summary['college_checked'] as num?;
          final problem = box.refused ? 'Your college mail no longer accepts the saved password. Sign in again.' : box.problem;
          return Panel(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(
                  box.connected
                      ? 'Signed in on this device as ${session.summary['my_email'] ?? 'your college address'}. Emails go out from here, and replies from companies update your applications.'
                      : 'Sign in to send emails from this device and have companies\' replies update your applications.',
                  style: T.small.copyWith(color: C.text2)),
              if (checked != null) Text('Inbox last checked ${when(checked)}', style: T.small),
              if (problem != null) Warn(problem),
              const SizedBox(height: 12),
              Wrap(spacing: 8, runSpacing: 8, children: [
                if (!box.connected || box.refused) FilledButton(onPressed: () => signInToCollegeMail(context, session), child: const Text('Sign in')),
                if (box.connected && !box.refused)
                  OutlinedButton(onPressed: box.checking ? null : box.check, child: Text(box.checking ? 'Checking…' : 'Check now')),
                if (box.connected) OutlinedButton(onPressed: () => attempt(context, box.signOut, 'Password removed from this device'), child: const Text('Sign out')),
              ]),
            ]),
          );
        },
      );
}

class _SignIn extends StatefulWidget {
  const _SignIn(this.session);
  final Session session;
  @override
  State<_SignIn> createState() => _SignInState();
}

class _SignInState extends State<_SignIn> {
  final password = TextEditingController();
  bool busy = false, hidden = true;
  String? problem;

  String get address => widget.session.summary['my_email'] as String? ?? '';

  @override
  void dispose() {
    password.dispose();
    super.dispose();
  }

  Future<void> go() async {
    if (busy || password.text.isEmpty) return;
    setState(() {
      busy = true;
      problem = null;
    });
    try {
      await widget.session.mailbox.signIn(address, password.text);
      if (mounted) Navigator.pop(context, true);
    } on ApiError catch (e) {
      if (mounted) {
        setState(() {
          busy = false;
          problem = e.message;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Sign in to your college mail', style: T.h2),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(address, style: T.body),
              const SizedBox(height: 12),
              TextField(
                  controller: password,
                  autofocus: true,
                  obscureText: hidden,
                  autocorrect: false,
                  enableSuggestions: false,
                  readOnly: busy,
                  onChanged: (_) => setState(() {}),
                  onSubmitted: (_) => go(),
                  decoration: InputDecoration(
                      labelText: 'CC password',
                      suffixIcon: IconButton(
                          tooltip: hidden ? 'Show password' : 'Hide password',
                          icon: Icon(hidden ? Icons.visibility_outlined : Icons.visibility_off_outlined, size: 20),
                          onPressed: () => setState(() => hidden = !hidden)))),
              if (problem != null) Warn(problem!),
              const SizedBox(height: 12),
              const Text(
                  'The password is kept in this device\'s secure storage and goes only to the IITK mail servers. Emails that match your applications are copied to your Job Manager server and read by Claude. The rest of your inbox stays where it is.',
                  style: T.small),
            ]),
          ),
        ),
        actions: [
          TextButton(onPressed: busy ? null : () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: busy || password.text.isEmpty ? null : go, child: Text(busy ? 'Signing in…' : 'Sign in')),
        ],
      );
}
