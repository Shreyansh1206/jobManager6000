import 'package:material_ui/material_ui.dart';

import '../core/session.dart';
import '../core/api.dart';
import '../core/workspace.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';

const _start = 'Read CLAUDE.md and TASK.md, see what is here already, and carry on with the task. Ask me what you need.';

/// Makes a folder for an assignment and opens Claude Code in it, or goes back to the one made before.
Future<void> workOn(BuildContext context, Session session, Json job, [Json? step]) async {
  final work = Workspace.current!, id = job['id'] as int, stepId = step?['id'] as int?;
  final before = work.made(id, stepId);
  if (before != null) {
    await attempt(context, () => work.open(before, _start), 'Opened in a terminal');
    return;
  }
  final text = await showDialog<String>(context: context, builder: (_) => _Assignment(step));
  if (text == null || !context.mounted) return;
  await attempt(context, () async {
    final brief = await session.api!.post('jobs/$id/work', {'step_id': stepId, 'text': text}) as Json;
    await work.open(work.create(brief, wholeRole: stepId == null), brief['start'] as String);
  }, 'Claude is starting in a terminal');
}

class _Assignment extends StatefulWidget {
  const _Assignment(this.step);
  final Json? step;
  @override
  State<_Assignment> createState() => _AssignmentState();
}

class _AssignmentState extends State<_Assignment> {
  final text = TextEditingController();
  String? problem;

  @override
  void dispose() {
    text.dispose();
    super.dispose();
  }

  void go() {
    if (widget.step == null && text.text.trim().isEmpty) return setState(() => problem = 'Paste the assignment first');
    Navigator.pop(context, text.text.trim());
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Work on it with Claude', style: T.h2),
        content: SizedBox(
          width: 520,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('This makes a folder in JobManager/work and opens Claude Code there. It plans, asks what it needs from you, and makes a first draft. Then you carry on in the same chat.',
                  style: T.body),
              const SizedBox(height: 14),
              TextField(
                controller: text,
                minLines: 5,
                maxLines: 12,
                decoration: InputDecoration(
                    labelText: 'The assignment',
                    alignLabelWithHint: true,
                    floatingLabelBehavior: FloatingLabelBehavior.always,
                    hintMaxLines: 3,
                    hintText: widget.step == null ? 'Paste all of it' : 'Paste all of it, or leave this empty if it was in their email'),
              ),
              if (problem != null) Warn(problem!),
            ]),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: go, child: const Text('Start')),
        ],
      );
}
