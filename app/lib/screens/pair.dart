import 'package:material_ui/material_ui.dart';

import '../core/session.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';

class PairScreen extends StatefulWidget {
  const PairScreen({super.key, required this.session});
  final Session session;
  @override
  State<PairScreen> createState() => _PairScreenState();
}

class _PairScreenState extends State<PairScreen> {
  final address = TextEditingController();
  final code = TextEditingController();
  bool busy = false;

  @override
  void dispose() {
    address.dispose();
    code.dispose();
    super.dispose();
  }

  Future<void> connect() async {
    setState(() => busy = true);
    await attempt(context, () => widget.session.pair(address.text, code.text));
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        body: SafeArea(
          child: ScrollPage(children: [
            const SizedBox(height: 40),
            const Text('Connect to your server', style: T.h1),
            const SizedBox(height: 8),
            const Text('On the computer running Job Manager, run "jobs pair" to get a code.', style: T.body),
            const SizedBox(height: 24),
            TextField(
              controller: address,
              keyboardType: TextInputType.url,
              autocorrect: false,
              decoration: const InputDecoration(labelText: 'Server address', hintText: 'https://my-pc.example.ts.net'),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: code,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Pairing code', hintText: '8 digits'),
            ),
            const SizedBox(height: 20),
            FilledButton(onPressed: busy ? null : connect, child: Text(busy ? 'Connecting…' : 'Connect')),
          ]),
        ),
      );
}
