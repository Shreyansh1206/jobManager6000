import 'package:material_ui/material_ui.dart';

import '../core/api.dart';
import '../core/session.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';

const _windows = {1: 'Past hour', 3: '3 hours', 6: '6 hours', 24: '24 hours'};

/// Opens LinkedIn's own search, limited to posts from the last few hours. You browse there; nothing is read by the app.
class LinkedInSheet extends StatefulWidget {
  const LinkedInSheet({super.key, required this.session});
  final Session session;
  @override
  State<LinkedInSheet> createState() => _LinkedInSheetState();
}

class _LinkedInSheetState extends State<LinkedInSheet> {
  static int hours = 1;

  @override
  Widget build(BuildContext context) => SafeArea(
    child: SizedBox(
      height: MediaQuery.sizeOf(context).height * 0.7,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Heading('Newest on LinkedIn'),
            Text('Remote, newest first. Found one? Share it to Job Manager.', style: T.small),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final w in _windows.entries)
                  ChoiceChip(
                    label: Text(w.value, style: T.small.copyWith(color: hours == w.key ? C.bg : C.text2)),
                    selected: hours == w.key,
                    showCheckmark: false,
                    selectedColor: C.accent,
                    backgroundColor: C.raised,
                    side: BorderSide.none,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
                    onSelected: (_) => setState(() => hours = w.key),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Expanded(
              child: Loader<List<Json>>(
                session: widget.session,
                load: (api) async => (await api.get('linkedin') as List).cast<Json>(),
                builder: (context, searches) => ListView(
                  children: [
                    for (final s in searches)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(s['name'] as String, style: T.body),
                        trailing: const Icon(Icons.open_in_new, size: 18, color: C.muted),
                        onTap: () => openLink(context, '${s['url']}&f_TPR=r${hours * 3600}'),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
