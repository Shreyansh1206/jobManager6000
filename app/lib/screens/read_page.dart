import 'package:material_ui/material_ui.dart';

import '../core/browser.dart';
import '../ui/widgets.dart';

typedef PageText = ({String url, String text});

/// Shows one listing in the app's own browser. Its text is taken only when you press the button.
class ReadPageScreen extends StatefulWidget {
  const ReadPageScreen({super.key, required this.url});
  final String url;
  @override
  State<ReadPageScreen> createState() => _ReadPageScreenState();
}

class _ReadPageScreenState extends State<ReadPageScreen> {
  final browser = FormBrowser.make();
  bool busy = false;
  String? problem;

  @override
  void initState() {
    super.initState();
    browser.open(widget.url).ignore();
  }

  Future<void> take() async {
    setState(() {
      busy = true;
      problem = null;
    });
    var text = '', url = '';
    try {
      text = '${await browser.eval("(document.querySelector('main') || document.body).innerText")}'.trim();
      url = await browser.address();
    } on Exception {
      // Still loading, or the page went away.
    }
    if (!mounted) return;
    final signIn = RegExp(r'/(login|authwall|signup|checkpoint|uas)\b').hasMatch(url);
    if (text.length >= 200 && !signIn) return Navigator.pop<PageText>(context, (url: url, text: text.length > 30000 ? text.substring(0, 30000) : text));
    setState(() {
      busy = false;
      problem = signIn ? 'This is a sign-in page. Close it, or sign in here with your email and password, then try again.' : 'The listing isn\'t showing yet. Wait for it to load, then try again.';
    });
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Is this the role?')),
    body: Column(
      children: [
        Expanded(child: browser.view()),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (problem != null) Padding(padding: const EdgeInsets.only(bottom: 10), child: Warn(problem!)),
                FilledButton(onPressed: busy ? null : take, child: const Text('Add this role')),
              ],
            ),
          ),
        ),
      ],
    ),
  );
}
