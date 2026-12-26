import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jobmanager_app/core/alerts.dart';
import 'package:jobmanager_app/core/api.dart';
import 'package:jobmanager_app/core/browser.dart';
import 'package:jobmanager_app/core/filler.dart';
import 'package:jobmanager_app/core/workspace.dart';
import 'package:jobmanager_app/core/session.dart';

import 'package:jobmanager_app/main.dart';
import 'package:jobmanager_app/screens/add.dart';
import 'package:jobmanager_app/screens/ask.dart';
import 'package:jobmanager_app/screens/conversations.dart';
import 'package:jobmanager_app/screens/drafts.dart';
import 'package:jobmanager_app/screens/job.dart';
import 'package:jobmanager_app/screens/jobs.dart';
import 'package:material_ui/material_ui.dart';

import 'mailbox_test.dart' show MemoryVault;

class MemoryStore implements Store {
  MemoryStore([this.value]);
  Json? value;
  @override
  Future<Json?> read() async => value;
  @override
  Future<void> write(Json? v) async => value = v;
}

final job = {
  'id': 1, 'kind': 'posting', 'source': 'x', 'url': 'https://a.b/c', 'company': 'Taskdesk', 'title': 'Student Software Engineer',
  'location': 'Remote: Worldwide', 'pay': '₹ 20,000 /month', 'contact_email': 'hiring@example.com', 'posted_at': '', 'status': 'new',
  'filter_reason': null, 'track': 'sde', 'score': 62, 'why': 'Remote part-time role that fits the semester and the stack.',
  'red_flags': ['small startup'], 'unusual': ['List 2 flaws in our app'], 'channel': 'email', 'trust': 'confirmed', 'apply_by': '2099-01-16',
  'found_at': 1797688810, 'facts': <String, dynamic>{}, 'summary': 'Open source helpdesk; you would work on its TypeScript web app.',
};
Json move(String key, String label, [Json more = const {}]) => {'key': key, 'label': label, 'hint': '', ...more};
final before = [move('email', 'Draft email'), move('prepare', 'Prepare application'), move('applied', 'I\'ve already applied'), move('skip', 'Skip')];
final bulk = {
  ...job, 'id': 2, 'company': 'OpalCode', 'title': 'Data Analytics internship', 'score': 80, 'channel': 'internshala', 'trust': 'caution',
  'contact_email': null, 'unusual': <String>[], 'track': 'data', 'pay': '₹ 20,000 - 30,000 /month',
  'facts': {'duration': '2 Months', 'fixed_pay': '₹ 15,000 - 20,000 /month', 'incentive_pay': '₹ 5,000 - 10,000 /month', 'applicants': '1000+', 'openings': '10', 'part_time': true, 'website': 'https://opalcode.in/', 'roles_posted': '150'},
  'summary': 'Remote analytics projects: cleaning data and building dashboards.',
};
final brief = {
  'summary': 'Remote analytics projects: cleaning data and building dashboards.', 'company': 'Describes itself as a Bangalore technology company. Nothing independent could be found.',
  'role': ['Clean datasets in Excel, SQL and Python.', 'Build dashboards and reports.'], 'wants': ['Must: 2 months, starting by 21 Jan 2027.', 'Nice to have: Power BI.'],
  'apply': ['Update the resume in your Internshala profile.', 'Open the role, sign in and press Apply now.', 'Say specifically why you should be hired, and confirm your availability.', 'Apply by 16 Jan 2027.'],
  'watch': ['Only ₹15,000–20,000 of the stipend is fixed.', '150 openings posted in about 3 months.'],
};
final draft = {
  'id': 7, 'job_id': 1, 'channel': 'email', 'to_addr': 'hiring@example.com', 'subject': 'Remote internship', 'body': 'Hi team,\n\nHello.',
  'attachment': 'docs/Resume_SDE.pdf', 'status': 'draft', 'error': null, 'sent_at': null, 'warnings': <String>[], 'company': 'Taskdesk',
  'title': 'Student Software Engineer',
};

/// Stands in for a company's page: two fields, one question for Claude and one only you can answer.
class FakeWorkspace extends Workspace {
  FakeWorkspace(String home) : super(claude: 'claude', home: home);
  final opened = <(String, String)>[];
  @override
  Future<void> open(Directory dir, String start) async => opened.add((dir.path, start));
}

class FakeFiller extends Filler {
  FakeFiller() : super('');
  var done = Completer<Json>();
  late Future<bool> Function(String) allow;
  late String url;
  bool carried = false;
  @override
  void forget() {}
  @override
  void stop() {}
  @override
  Future<Json> fill(Json brief, String url, File resume, void Function(String) progress, Future<bool> Function(String) allow, {bool carryOn = false}) {
    carried = carryOn;
    this.url = url;
    this.allow = allow;
    progress('Filling it in: 3 answers so far');
    return done.future;
  }
}

class FakeBrowser implements FormBrowser {
  final calls = <String>[];
  bool thanked = false;
  String text = '';
  @override
  Widget view() => const Center(child: Text('The company\'s page'));
  @override
  Future<void> open(String url) async => calls.add('open $url');
  @override
  Future<String> address() async => 'https://jobs.lever.co/acme/1/apply';
  @override
  set upload(File file) {}
  @override
  Future<dynamic> eval(String x) async {
    calls.add(x);
    Json f(int id, String label) => {'id': id, 'kind': 'text', 'label': label, 'options': <String>[], 'required': true, 'filled': false};
    if (x.startsWith('__jm.scan')) return [f(0, 'Name'), f(1, 'Why us?'), f(2, 'Gender')];
    if (x.startsWith('__jm.fill(')) return [for (final a in jsonDecode(x.substring(10, x.length - 1)) as List) (a as Map)['id']];
    if (x.contains('innerText')) return text;
    if (x.startsWith('__jm.inner')) return '';
    if (x.startsWith('__jm.submitted')) return thanked;
    return true;
  }
}

class FakeServer {
  final posts = <(String, Json)>[];
  bool revoked = false;
  List<Json> questions = [];
  List<Json> additions = [];
  Json counts = {};
  bool fromPhone = false;
  Json extra = {};
  Json packet = {};
  int copies = 1;
  String? refuse;

  Future<http.Response> handle(http.Request r) async {
    http.Response send(Object body, [int code = 200]) => http.Response.bytes(utf8.encode(jsonEncode(body)), code);
    final path = r.url.path.replaceFirst('/api/v1/', '');
    if (path == 'pair') return jsonDecode(r.body)['code'] == '12345678' ? send({'token': 'tok'}) : send({'detail': 'That code isn\'t right'}, 403);
    if (revoked || r.headers['Authorization'] != 'Bearer tok') return send({'detail': 'This device isn\'t paired'}, 401);
    if (r.method == 'POST') {
      posts.add((path, jsonDecode(r.body) as Json));
      if (path.endsWith('/fill')) {
        return posts.last.$2['write'] == true
            ? send({'answers': [{'id': 1, 'value': 'Because.'}], 'left': <int>[], 'todo': <int>[], 'warnings': <String>[]})
            : send({'answers': [{'id': 0, 'value': 'A Student'}], 'left': [2], 'todo': [1], 'warnings': <String>[]});
      }
      if (posts.last.$2['action'] == 'send_here' && refuse == null) return send({'raw': base64.encode([65, 13, 10]), 'from': 'me@iitk.ac.in', 'to': posts.last.$2['to_addr']});
      if (path.endsWith('/work')) return send({'name': 'acme-build-it-3-9', 'start': 'Begin', 'files': {'TASK.md': 'T', 'CLAUDE.md': 'C', '.gitignore': '.env'}});
      if (path.endsWith('/link')) return send({'url': 'https://portal.acme.com/', 'why': 'Their portal'});
      if (path.endsWith('/form')) return send({'facts': {}, 'schema': {}, 'system': '', 'model': 'sonnet', 'personal': 'pay', 'saved': <String>[]});
      if (path.endsWith('/form/check')) return send({'warnings': ['mentions 99']});
      if (path.endsWith('/revise') && refuse == null) return send({...draft, 'body': 'Shorter.', 'warnings': ['contains numbers: 77'], 'note': 'Cut it to one line.'});
      return refuse == null ? send({}) : send({'detail': refuse!}, 409);
    }
    return switch (path) {
      'summary' => send({
          'app': {'version': '0.9.0', 'build': 9, 'sha256': 'x'}, 'briefs_left': 12, 'counts': {'new': 2, 'applied': 2}, 'tracks': ['ml', 'data', 'mobile', 'sde'], 'paused': false, 'mail_ready': true, 'from_phone': fromPhone, 'my_email': 'me@iitk.ac.in', 'my_name': 'A Student', 'drafts': 1,
          'replies': 1, 'sent_today': 0, 'working': <String>[], 'last_search': 1797688810, 'failed_sources': <String>[], ...counts,
        }),
      'jobs/3' => send({...job, 'id': 3, 'contact_email': null, 'channel': 'site', 'moves': [move('fill', 'Fill application', {'url': 'https://jobs.lever.co/acme/1/apply'}), ...before], 'description': 'x', 'messages': <Json>[],
          'events': <Json>[], 'packet': null, 'brief': brief, 'research': null, ...extra}),
      'jobs/3/resume' => http.Response.bytes([37, 80, 68, 70], 200),
      'outbox/7/attachment' => http.Response.bytes([37, 80, 68, 70], 200),
      'jobs' when r.url.queryParameters['view']!.startsWith('applied,in conversation,doing') => send([job]),
      'jobs' => send(r.url.queryParameters['view'] == 'new'
          ? [job, bulk, for (var i = 1; i < copies; i++) {...(i.isOdd ? bulk : job), 'id': 100 + i, 'trust': 'confirmed', 'company': 'Company $i', 'score': 62}]
          : <Json>[]),
      'jobs/2' => send({...bulk, 'moves': before.skip(1).toList(), 'description': 'Full text.', 'messages': <Json>[], 'events': <Json>[], 'packet': null, 'brief': brief,
          'research': {'about': 'x', 'facts': <String>[], 'confidence': 'low', 'concerns': <String>[], 'sources': ['https://www.example.com/a']}}),
      'jobs/1' => send({
          ...job, 'moves': before, 'description': 'We build open source tools.', 'messages': [draft], 'events': [{'ts': 1797688810, 'kind': 'x', 'detail': 'You added this'}],
          'brief': {...brief, 'summary': job['summary']}, 'research': null,
          'packet': {'note': 'My note', 'plan': '', 'warnings': <String>[], 'resume': 'docs/R.pdf', 'answers': [{'question': 'Phone', 'answer': '', 'needs_student': true}], ...packet},
        }),
      'jobs/1/questions' => send(questions),
      'additions' => send(additions),
      'mailbox' => send({'people': <String>[], 'refs': <String>[], 'names': <String>[], 'sites': <String>[], 'days': 14}),
      'linkedin' => send([{'name': 'Data analyst intern', 'url': 'https://www.linkedin.com/jobs/search/?keywords=data+analyst+intern&f_WT=2&sortBy=DD'}]),
      'outbox' => send([draft]),
      'conversations' => send([{'id': 3, 'job_id': 1, 'from_addr': 'f@example.com', 'subject': 'Re: Remote internship', 'body': 'Can we talk?', 'received_at': 1797688810, 'handled': 0, 'company': 'Taskdesk', 'title': 'x'}]),
      'report' => send({'events': [{'ts': 1797688810, 'kind': 'search', 'detail': 'Read 3850 listings', 'job_id': null, 'company': null, 'title': null}], 'failed_tasks': <Json>[]}),
      _ => send({'detail': 'Not found'}, 404),
    };
  }
}

Future<(FakeServer, Session, MemoryStore)> open(WidgetTester tester, {bool paired = true, MemoryVault? vault}) async {
  tester.view.physicalSize = const Size(390, 844) * 2;
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.reset);
  final server = FakeServer();
  final store = MemoryStore(paired ? {'server': 'https://pc.test', 'token': 'tok'} : null);
  final session = Session(store,
      makeApi: (s, t) => Api(s, token: t, client: MockClient(server.handle)), vault: vault, connect: (host, port) async => throw const SocketException('offline'));
  await tester.pumpWidget(JobManagerApp(session: session));
  await tester.pumpAndSettle();
  addTearDown(session.stop);
  return (server, session, store);
}

/// Moves the mouse over everything clickable on screen and checks that it shows a hand. Returns how many there were.
Future<int> hover(WidgetTester tester, TestGesture mouse) async {
  var seen = 0;
  final clickable = find.byWidgetPredicate((w) => w is InkResponse && w.onTap != null).hitTestable();
  for (final e in clickable.evaluate().toList()) {
    if (!e.mounted) continue;
    final box = e.renderObject! as RenderBox;
    await mouse.moveTo(box.localToGlobal(box.size.center(Offset.zero)));
    await tester.pump();
    final texts = find.descendant(of: find.byWidget(e.widget), matching: find.byType(Text)).evaluate().map((t) => (t.widget as Text).data).toList();
    expect(RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1), SystemMouseCursors.click, reason: '$texts');
    seen++;
  }
  return seen;
}

/// Writes test/shots/NAME.png when run with --update-goldens; skipped otherwise.
Future<void> shot(WidgetTester tester, String name) async {
  if (autoUpdateGoldenFiles) await expectLater(find.byType(MaterialApp), matchesGoldenFile('shots/$name.png'));
}

void main() {
  setUpAll(() async {
    for (final (family, files) in [
      if (File('build/unit_test_assets/fonts/MaterialIcons-Regular.otf').existsSync()) ('MaterialIcons', ['build/unit_test_assets/fonts/MaterialIcons-Regular.otf']),
      ('IBMPlexSans', ['assets/fonts/IBMPlexSans-Regular.ttf', 'assets/fonts/IBMPlexSans-Medium.ttf', 'assets/fonts/IBMPlexSans-SemiBold.ttf']),
    ]) {
      final loader = FontLoader(family);
      for (final f in files) {
        loader.addFont(File(f).readAsBytes().then((b) => ByteData.sublistView(b)));
      }
      await loader.load();
    }
  });

  test('only encrypted server addresses are accepted', () {
    expect(parseServer('pc.ts.net').toString(), 'https://pc.ts.net');
    expect(parseServer('http://127.0.0.1:8766').toString(), 'http://127.0.0.1:8766');
    expect(() => parseServer('http://pc.ts.net'), throwsA(isA<ApiError>()));
    expect(() => parseServer('http://localhost.evil.com'), throwsA(isA<ApiError>()));
    expect(() => parseServer(''), throwsA(isA<ApiError>()));
  });

  testWidgets('pairing: wrong code is explained, right code connects', (tester) async {
    final (_, session, store) = await open(tester, paired: false);
    await shot(tester, 'pair');
    await tester.enterText(find.byType(TextField).first, 'pc.test');
    await tester.enterText(find.byType(TextField).last, '1');
    await tester.tap(find.text('Connect'));
    await tester.pumpAndSettle();
    expect(find.text('That code isn\'t right'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, '12345678');
    await tester.tap(find.text('Connect'));
    await tester.pumpAndSettle();
    expect(find.text('Student Software Engineer'), findsOneWidget);
    expect(store.value?['token'], 'tok');
    session.stop();
  });

  testWidgets('every tab shows its data', (tester) async {
    final (_, session, _) = await open(tester);
    expect(find.text('62'), findsOneWidget);
    await shot(tester, 'jobs');
    for (final (tab, text) in [('Drafts', 'Remote internship'), ('Replies', 'Can we talk?'), ('Report', 'Search now')]) {
      await tester.tap(find.text(tab));
      await tester.pumpAndSettle();
      expect(find.text(text), findsOneWidget);
      await shot(tester, tab.toLowerCase());
    }
    session.stop();
  });

  testWidgets('unverified bulk posters are kept apart, and the brief explains the role', (tester) async {
    final (server, session, _) = await open(tester);
    expect(find.text('OpalCode'), findsNothing);
    await tester.tap(find.textContaining('Check the company first'));
    await tester.pumpAndSettle();
    expect(find.text('₹15–20k a month fixed'), findsOneWidget);
    await shot(tester, 'jobs_open');
    await tester.tap(find.text('Data Analytics'));
    await tester.pumpAndSettle();
    expect(find.text('How to apply'), findsOneWidget);
    expect(find.text('Prepare application'), findsOneWidget);
    await shot(tester, 'brief');
    await tester.drag(find.byType(Scrollable).last, const Offset(0, -620));
    await tester.pumpAndSettle();
    await shot(tester, 'brief_lower');
    await tester.tap(find.text('Skip'));
    await tester.pumpAndSettle();
    expect(server.posts.single.$1, 'jobs/2/decide');
    expect(server.posts.single.$2, {'action': 'skip', 'note': ''});
    session.stop();
  });

  testWidgets('LinkedIn opens on posts from the chosen hours', (tester) async {
    const linux = 'dev.flutter.pigeon.url_launcher_linux.UrlLauncherApi.launchUrl';
    final opened = <String>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/url_launcher'), (c) async {
      if (c.method == 'launch') opened.add((c.arguments as Map)['url'] as String);
      return true;
    });
    messenger.setMockMessageHandler(linux, (data) async {
      opened.add((const StandardMessageCodec().decodeMessage(data) as List).first as String);
      return const StandardMessageCodec().encodeMessage(<Object?>[null]);
    });
    addTearDown(() => messenger.setMockMessageHandler(linux, null));
    await open(tester);
    await tester.tap(find.byTooltip('Newest on LinkedIn'));
    await tester.pumpAndSettle();
    await shot(tester, 'linkedin');
    await tester.tap(find.text('Data analyst intern'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('24 hours'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Data analyst intern'));
    await tester.pumpAndSettle();
    expect([for (final u in opened) Uri.parse(u).queryParameters['f_TPR']], ['r3600', 'r86400']);
  });

  testWidgets('a shared LinkedIn link opens here and is added with one tap', (tester) async {
    final browser = FakeBrowser(), real = FormBrowser.make;
    FormBrowser.make = () => browser;
    addTearDown(() => FormBrowser.make = real);
    final (server, session, _) = await open(tester);
    Navigator.push(tester.element(find.byType(Scaffold).first), MaterialPageRoute<void>(builder: (_) => AddScreen(session: session, shared: 'See this job: https://www.linkedin.com/jobs/view/1/')));
    await tester.pumpAndSettle();
    expect(browser.calls, ['open https://www.linkedin.com/jobs/view/1/']);
    await shot(tester, 'read_page');
    browser.text = 'Sign in';
    await tester.tap(find.text('Add this role'));
    await tester.pumpAndSettle();
    expect(find.textContaining('isn\'t showing yet'), findsOneWidget);
    expect(server.posts, isEmpty);
    browser.text = 'Data analyst intern at Acme. ' * 20;
    await tester.tap(find.text('Add this role'));
    await tester.pumpAndSettle();
    expect(server.posts.single.$1, 'jobs');
    expect(server.posts.single.$2['url'], 'https://www.linkedin.com/jobs/view/1/');
    expect(server.posts.single.$2['text'], startsWith('Data analyst intern'));
    session.stop();
  });

  testWidgets('shared screenshots are shown, tied to the waiting link and sent', (tester) async {
    final (server, session, _) = await open(tester);
    server.additions = [{'id': 3, 'url': 'https://www.linkedin.com/jobs/view/1/', 'text': '', 'status': 'needs_text', 'note': 'x', 'created_at': DateTime.now().millisecondsSinceEpoch / 1000, 'job': null}];
    final picture = File('assets/logo.png').readAsBytesSync();
    Navigator.push(tester.element(find.byType(Scaffold).first), MaterialPageRoute<void>(builder: (_) => AddScreen(session: session, images: [picture, Uint8List.fromList(picture)])));
    await tester.pumpAndSettle();
    expect(find.text('2 pictures of the listing'), findsOneWidget);
    await shot(tester, 'screenshots');
    await tester.tap(find.byTooltip('Leave this one out').first);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.widgetWithText(FilledButton, 'Add'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Add'));
    await tester.pumpAndSettle();
    expect(server.posts.single.$2['images'], [base64Encode(picture)]);
    expect(server.posts.single.$2['url'], 'https://www.linkedin.com/jobs/view/1/');
    session.stop();
  });

  testWidgets('roles can be narrowed by how to apply, sorted and searched', (tester) async {
    final (_, session, _) = await open(tester);
    await tester.tap(find.text('Internshala 1'));
    await tester.pumpAndSettle();
    expect(find.text('Student Software Engineer'), findsNothing);
    await tester.tap(find.text('All 2'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Sort and filter'));
    await tester.pumpAndSettle();
    await shot(tester, 'filters');
    await tester.tap(find.text('Closing soonest'));
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Internships'), findsOneWidget);
    await tester.tap(find.byTooltip('Search'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'opal');
    await tester.pumpAndSettle();
    expect(find.text('OpalCode'), findsOneWidget);
    expect(find.text('Taskdesk'), findsNothing);
    await tester.tap(find.text('Applied'));
    await tester.pumpAndSettle();
    expect(find.text('Nothing here yet.'), findsOneWidget);
    session.stop();
  });

  testWidgets('tapped notifications open the right place, and a test can be sent', (tester) async {
    const channel = MethodChannel('jobmanager/alerts');
    final calls = <String>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'allowed') return true;
      if (call.method == 'build') return 3;
      if (call.method == 'update') throw PlatformException(code: 'update', message: 'The download didn\'t match');
      return call.method == 'opened' ? {'screen': 'replies', 'job_id': 0} : null;
    });
    Alerts.supported = true;
    addTearDown(() {
      Alerts.supported = false;
      messenger.setMockMethodCallHandler(channel, null);
    });
    final (server, session, _) = await open(tester);
    expect(calls, containsAllInOrder(['start', 'opened']));
    expect(find.text('Version 0.9.0 is ready'), findsOneWidget);
    await shot(tester, 'update');
    await tester.tap(find.text('Update'));
    await tester.pumpAndSettle();
    expect(find.text('The download didn\'t match'), findsOneWidget);
    expect(find.text('Can we talk?'), findsOneWidget); // launched from a reply notification
    await messenger.handlePlatformMessage(
        'jobmanager/alerts', const StandardMethodCodec().encodeMethodCall(const MethodCall('open', {'screen': 'roles', 'job_id': 2})), (_) {});
    await tester.pumpAndSettle();
    expect(find.text('How to apply'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await messenger.handlePlatformMessage('jobmanager/alerts',
        const StandardMethodCodec().encodeMethodCall(const MethodCall('open', {'screen': 'add', 'text': 'See this: https://www.linkedin.com/posts/x?a=1'})), (_) {});
    await tester.pumpAndSettle();
    expect(find.textContaining('doesn\'t let the server open'), findsOneWidget);
    expect(find.text('https://www.linkedin.com/posts/x?a=1'), findsOneWidget);
    await shot(tester, 'shared');
    await tester.enterText(find.byType(TextField).at(1), 'Isomorph AI is hiring interns. ' * 5);
    await tester.pumpAndSettle();
    expect(find.textContaining('doesn\'t let the server open'), findsNothing);
    await tester.ensureVisible(find.widgetWithText(FilledButton, 'Add'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Add'));
    await tester.pumpAndSettle();
    expect(server.posts.last.$1, 'jobs');
    expect(server.posts.last.$2['company'], '');
    server.posts.clear();
    await tester.pageBack(); // it stays open to show what became of it
    await tester.pumpAndSettle();
    await tester.tap(find.text('Report'));
    await tester.pumpAndSettle();
    await shot(tester, 'report_alerts');
    await tester.tap(find.text('Send a test'));
    await tester.pumpAndSettle();
    expect(server.posts.single.$2, {'action': 'test_notice'});
    expect(calls.last, 'check');
    await session.forget();
    await tester.pumpAndSettle();
    expect(calls.last, 'stop');
  });

  testWidgets('a job can be opened, answered and decided on', (tester) async {
    final (server, session, _) = await open(tester);
    await tester.tap(find.text('Student Software Engineer'));
    await tester.pumpAndSettle();
    await shot(tester, 'job');
    await tester.tap(find.byTooltip('More choices'));
    await tester.pumpAndSettle();
    await shot(tester, 'more');
    await tester.tap(find.text('Prepare application'));
    await tester.pumpAndSettle();
    expect(server.posts.last.$1, 'jobs/1/decide');
    expect(server.posts.last.$2['action'], 'prepare');
    await tester.tap(find.text('Draft email'));
    await tester.pumpAndSettle();
    expect(server.posts.last.$2['action'], 'email');
    await tester.scrollUntilVisible(find.text('Phone'), 200, scrollable: find.byType(Scrollable).last);
    await tester.ensureVisible(find.text('Phone'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Phone'));
    await tester.pumpAndSettle();
    await tester.enterText(find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField)), '123');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(server.posts.last.$2, {'question': 'Phone', 'answer': '123'});
    session.stop();
  });

  testWidgets('a question about a role is answered on the spot', (tester) async {
    final (server, session, _) = await open(tester);
    await tester.tap(find.text('Student Software Engineer'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ask'));
    await tester.pumpAndSettle();
    await shot(tester, 'ask_empty');
    Json q(String status, {String? answer, String quote = '', List<String> sources = const []}) =>
        {'id': 1, 'question': 'Is the stipend stated?', 'answer': answer, 'quote': quote, 'sources': sources, 'status': status, 'delayed': false, 'created_at': 1797688810, 'answered_at': null};
    server.questions = [q('thinking')];
    await tester.tap(find.text('Is the stipend stated?'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    expect(server.posts.single.$1, 'jobs/1/questions');
    expect(server.posts.single.$2, {'question': 'Is the stipend stated?'});
    expect(find.text('Checking the listing and research'), findsOneWidget);
    server.questions = [q('searching', answer: 'It isn\'t in the listing.')];
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(find.text('Searching the web too'), findsOneWidget);
    server.questions = [q('done', answer: 'Yes, ₹20,000 a month.', quote: 'Stipend: ₹20,000 /month', sources: ['https://www.example.com/a'])];
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.text('Yes, ₹20,000 a month.'), findsOneWidget);
    expect(find.text('example.com'), findsOneWidget);
    await shot(tester, 'ask');
    server.refuse = 'No';
    await tester.enterText(find.byType(TextField), 'Who founded it?');
    await tester.pump();
    await tester.tap(find.byTooltip('Ask'));
    await tester.pumpAndSettle();
    expect(find.text('Who founded it?'), findsOneWidget); // kept for another try
    session.stop();
  });

  testWidgets('sending needs confirmation and uses the edited text', (tester) async {
    final (server, session, _) = await open(tester);
    await tester.tap(find.text('Drafts'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remote internship'));
    await tester.pumpAndSettle();
    await shot(tester, 'email');
    await tester.enterText(find.widgetWithText(TextField, 'Message'), 'Edited');
    await tester.tap(find.text('Send'));
    await tester.pumpAndSettle();
    expect(server.posts, isEmpty);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(server.posts, isEmpty);
    server.refuse = 'You\'ve already contacted this address';
    await tester.tap(find.text('Send'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Send').last);
    await tester.pumpAndSettle();
    expect(server.posts.single.$2, {'action': 'send', 'to_addr': 'hiring@example.com', 'subject': 'Remote internship', 'body': 'Edited'});
    expect(find.text('You\'ve already contacted this address'), findsOneWidget);
    expect(find.text('Edited'), findsOneWidget); // the edit survives a refusal
    session.stop();
  });

  testWidgets('an email opens in the mail app and is marked sent only when you say so', (tester) async {
    const channel = MethodChannel('jobmanager/alerts');
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    final messenger = tester.binding.defaultBinaryMessenger;
    final folder = Directory.systemTemp.createTempSync('jobmanager');
    MethodCall? composed;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'compose') composed = call;
      return null;
    });
    messenger.setMockMethodCallHandler(paths, (call) async => folder.path);
    Alerts.supported = true;
    addTearDown(() {
      Alerts.supported = false;
      messenger.setMockMethodCallHandler(channel, null);
      messenger.setMockMethodCallHandler(paths, null);
      folder.deleteSync(recursive: true);
    });
    final (server, session, _) = await open(tester);
    server.fromPhone = true;
    await session.refresh();
    await tester.tap(find.text('Drafts'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remote internship'));
    await tester.pumpAndSettle();
    await shot(tester, 'mail');
    await tester.enterText(find.widgetWithText(TextField, 'Message'), 'Edited');
    await tester.tap(find.text('Open in mail app'));
    await tester.pumpAndSettle();
    expect(server.posts.single.$2['action'], 'hand_over');
    final sent = Map<String, dynamic>.from(composed!.arguments as Map);
    expect([sent['to'], sent['subject'], sent['body']], ['hiring@example.com', 'Remote internship', 'Edited']);
    expect(sent['file'], endsWith('/mail/A_Student_Resume.pdf'));
    expect(File(sent['file'] as String).readAsBytesSync(), [37, 80, 68, 70]);
    expect(find.textContaining('me@iitk.ac.in'), findsOneWidget);
    await shot(tester, 'mail_sent');
    await tester.tap(find.text('Not yet'));
    await tester.pumpAndSettle();
    expect(server.posts.length, 1);
    await tester.tap(find.text('I\'ve sent it'));
    await tester.pumpAndSettle();
    expect(server.posts.last.$2['action'], 'sent_by_me');
    await tester.tap(find.text('Replies'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add reply'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Which role is it about?'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Taskdesk: Student Software Engineer').last);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'Can we talk on Monday?');
    await tester.pumpAndSettle();
    await shot(tester, 'add_reply');
    await tester.tap(find.widgetWithText(FilledButton, 'Add'));
    await tester.pumpAndSettle();
    expect(server.posts.last.$1, 'conversations');
    expect(server.posts.last.$2, {'job_id': 1, 'text': 'Can we talk on Monday?'});
    session.stop();
  });

  testWidgets('an assignment gets a folder with Claude working in it', (tester) async {
    final home = Directory.systemTemp.createTempSync('jobmanager');
    final work = FakeWorkspace(home.path);
    Workspace.current = work;
    addTearDown(() {
      Workspace.current = null;
      home.deleteSync(recursive: true);
    });
    final (server, session, _) = await open(tester);
    server.extra = {'status': 'applied', 'stage': 'task', 'moves': [move('update', 'Add an update')], 'steps': [
      {'id': 9, 'kind': 'task', 'title': 'Build it', 'detail': 'A prototype.', 'due': '2026-12-28', 'url': null, 'warning': '', 'plan': null, 'outbox_id': null},
    ]};
    tester.state<NavigatorState>(find.byType(Navigator).first).push(MaterialPageRoute<void>(builder: (_) => JobScreen(session: session, id: 3)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Work on it'));
    await tester.pumpAndSettle();
    await shot(tester, 'work');
    await tester.tap(find.text('Start'));
    await tester.pumpAndSettle();
    expect(server.posts.last.$1, 'jobs/3/work');
    expect(server.posts.last.$2, {'step_id': 9, 'text': ''});
    expect(work.opened.single.$2, 'Begin');
    expect(File('${work.root.path}/acme-build-it-3-9/TASK.md').readAsStringSync(), 'T');
    await tester.tap(find.text('Continue work')); // straight back to the same folder
    await tester.pumpAndSettle();
    expect(work.opened.map((o) => o.$1).toSet().length, 1);
    expect(work.opened.length, 2);
    session.stop();
  });

  testWidgets('on a computer Claude fills the form in the browser and you finish it', (tester) async {
    final filler = FakeFiller();
    Filler.current = filler;
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    final messenger = tester.binding.defaultBinaryMessenger;
    final folder = Directory.systemTemp.createTempSync('jobmanager');
    messenger.setMockMethodCallHandler(paths, (call) async => folder.path);
    addTearDown(() {
      Filler.current = null;
      messenger.setMockMethodCallHandler(paths, null);
      folder.deleteSync(recursive: true);
    });
    final (server, session, _) = await open(tester);
    tester.state<NavigatorState>(find.byType(Navigator).first).push(MaterialPageRoute<void>(builder: (_) => JobScreen(session: session, id: 3)));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.widgetWithText(FilledButton, 'Fill in browser'));
      for (var i = 0; i < 100 && find.text('Filling it in: 3 answers so far').evaluate().isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        await Future<void>.delayed(const Duration(milliseconds: 10)); // the resume is written to a real file
      }
    });
    expect(find.text('Filling it in: 3 answers so far'), findsOneWidget);
    expect(find.textContaining('Nothing gets submitted'), findsOneWidget);
    await tester.runAsync(() async {
      filler.done.complete({
        'stopped': 'ready', 'filled': 8, 'left': ['Expected stipend'], 'note': '', 'written': [{'question': 'Why?', 'answer': 'Because'}],
      });
      for (var i = 0; i < 100 && find.textContaining('8 answers filled in').evaluate().isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await tester.pumpAndSettle();
    expect(find.textContaining('8 answers filled in'), findsOneWidget);
    expect(find.textContaining('mentions 99'), findsOneWidget);
    await shot(tester, 'fill_browser');
    expect(server.posts.where((p) => p.$2['action'] == 'applied'), isEmpty); // only your word marks it as applied
    await tester.enterText(find.byType(TextField), '10000');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.text('Save and fill in'));
      for (var i = 0, after = 0; i < 100 && after < 5; i++) {
        if (server.posts.where((p) => p.$1.endsWith('/form/check')).length == 2) after++; // then the screen still has to show it
        await tester.pump(const Duration(milliseconds: 50));
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await tester.pumpAndSettle();
    expect(filler.carried, isTrue); // into the form that's already open
    expect(server.posts.map((p) => p.$2), contains(equals({'question': 'Expected stipend', 'answer': '10000'})));
    await tester.tap(find.text('I\'ve submitted it'));
    await tester.pumpAndSettle();
    expect(server.posts.last.$2['action'], 'applied');

    // A later step that came without a link works too.
    filler.done = Completer<Json>();
    server.extra = {'status': 'applied', 'stage': 'received', 'moves': [move('update', 'Add an update')], 'steps': [
      {'id': 9, 'kind': 'form', 'title': 'Complete your profile', 'detail': 'On their portal.', 'due': null, 'url': null, 'warning': '', 'plan': null, 'outbox_id': null},
    ]};
    tester.state<NavigatorState>(find.byType(Navigator).first).push(MaterialPageRoute<void>(builder: (_) => JobScreen(session: session, id: 3)));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Do in browser').last);
    await tester.pumpAndSettle();
    expect(find.text('https://portal.acme.com/'), findsOneWidget);
    expect(find.text('Complete your profile. On their portal.'), findsOneWidget);
    await shot(tester, 'browser_task');
    late Future<bool> said;
    await tester.runAsync(() async {
      await tester.tap(find.text('Start'));
      for (var i = 0; i < 100 && find.text('Filling it in: 3 answers so far').evaluate().isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      said = filler.allow('Save profile');
      await tester.pump(const Duration(milliseconds: 50));
    });
    expect(filler.url, 'https://portal.acme.com/');
    final brief = server.posts.lastWhere((p) => p.$1.endsWith('/form')).$2;
    expect((brief['step_id'], brief['task'], brief['url']), (9, 'Complete your profile. On their portal.', 'https://portal.acme.com/'));
    expect(find.text('Press “Save profile”?'), findsOneWidget);
    await shot(tester, 'browser_ask');
    await tester.runAsync(() async {
      await tester.tap(find.text('Allow'));
      expect(await said, isTrue);
      filler.done.complete({'stopped': 'done', 'filled': 2, 'left': <String>[], 'note': '', 'written': <Json>[], 'found': 'Under review until Friday.'});
      for (var i = 0; i < 100 && find.text('What their site says').evaluate().isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add to this role'));
    await tester.pumpAndSettle();
    expect(server.posts.last, isA<(String, Json)>().having((p) => p.$1, 'path', 'jobs/3/update').having((p) => p.$2['text'], 'text', contains('Under review until Friday')));
    await tester.tap(find.text('Mark step done'));
    await tester.pumpAndSettle();
    expect(server.posts.last.$1, 'steps/9');
  });

  testWidgets('college mail: sign in, send from here, and a failure keeps the draft', (tester) async {
    final vault = MemoryVault();
    final (server, session, _) = await open(tester, vault: vault);
    server.fromPhone = true;
    await session.refresh();
    await tester.tap(find.text('Report'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'secret-1');
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).obscureText, isTrue);
    await tester.tap(find.widgetWithText(FilledButton, 'Sign in').last);
    await tester.pumpAndSettle();
    expect(find.textContaining('Can\'t reach the college mail server'), findsOneWidget);
    expect(vault.value, null); // nothing is kept until it's known to work
    await shot(tester, 'college_sign_in');
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    vault.value = {'address': 'me@iitk.ac.in', 'user': 'me', 'password': 'secret-1'};
    server.counts = {'college_checked': 1797688810};
    await session.refresh();
    await session.mailbox.load();
    await tester.pumpAndSettle();
    expect(find.textContaining('Signed in on this device as me@iitk.ac.in'), findsOneWidget);
    await shot(tester, 'college_mail');
    await tester.tap(find.text('Drafts'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remote internship'));
    await tester.pumpAndSettle();
    server.posts.clear();
    await tester.enterText(find.widgetWithText(TextField, 'Message'), 'Edited');
    await tester.ensureVisible(find.text('Send'));
    await tester.tap(find.text('Send'));
    await tester.pumpAndSettle();
    expect(find.textContaining('From me@iitk.ac.in to hiring@example.com, with your resume attached'), findsOneWidget);
    await shot(tester, 'college_send');
    expect(server.posts, isEmpty);
    await tester.tap(find.text('Send').last);
    await tester.pumpAndSettle();
    expect([for (final (path, body) in server.posts) (path, body['action'] ?? body['result'])], [('outbox/7', 'send_here'), ('outbox/7/sent', 'not_sent')]);
    expect(server.posts.first.$2['body'], 'Edited');
    expect(find.textContaining('It wasn\'t sent'), findsOneWidget);
    expect(find.text('Edited'), findsOneWidget);
    expect(server.posts.map((p) => jsonEncode(p.$2)).join(), isNot(contains('secret-1')));
    await session.forget(); // disconnecting the device takes the password with it
    await tester.pumpAndSettle();
    expect(vault.value, null);
  });

  testWidgets('a form is filled, left for you to submit, and then followed', (tester) async {
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    final messenger = tester.binding.defaultBinaryMessenger;
    final folder = Directory.systemTemp.createTempSync('jobmanager');
    messenger.setMockMethodCallHandler(paths, (call) async => folder.path);
    final browser = FakeBrowser();
    final real = FormBrowser.make;
    FormBrowser.make = () => browser;
    addTearDown(() {
      FormBrowser.make = real;
      messenger.setMockMethodCallHandler(paths, null);
      folder.deleteSync(recursive: true);
    });
    final (server, session, _) = await open(tester);
    Navigator.push(tester.element(find.text('Drafts')), MaterialPageRoute<void>(builder: (_) => JobScreen(session: session, id: 3)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Fill application'));
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 400));
    }
    expect(find.text('Filled 2 and attached your resume. 1 left for you, marked in yellow.'), findsOneWidget);
    expect(browser.calls.first, 'open https://jobs.lever.co/acme/1/apply');
    expect(browser.calls, contains('__jm.leave([2])'));
    expect([for (final f in server.posts.last.$2['fields'] as List) (f as Map)['id']], [1]); // only the open question goes to Claude
    await shot(tester, 'form');
    expect(server.posts.where((p) => p.$1.endsWith('decide')), isEmpty);
    browser.thanked = true;
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('It looks like it went through'), findsOneWidget);
    server.extra = {'status': 'applied', 'stage': 'interview', 'stage_at': 1797688810, 'stage_note': 'Call on Monday at 5 pm.',
      'moves': [move('draft', 'Review draft', {'draft_id': 7}), move('update', 'Add an update')], 'messages': [draft],
      'received': [{'id': 1, 'from_addr': 'ann@acme.com', 'body': 'Can we talk?', 'received_at': 1797688810}],
      'steps': [
        {'id': 5, 'kind': 'reply', 'title': 'Confirm Monday\'s call', 'detail': 'They proposed 5 pm IST.', 'due': null, 'url': null, 'warning': '', 'plan': null, 'outbox_id': 7},
        {'id': 6, 'kind': 'form', 'title': 'Fill their availability form', 'detail': 'It asks for your hours per week.', 'due': '2099-01-04', 'url': 'https://forms.gle/a', 'warning': '', 'plan': null, 'outbox_id': null},
        {'id': 8, 'kind': 'interview', 'title': 'Technical call', 'detail': '45 minutes.', 'due': '2099-01-05', 'url': null, 'warning': '', 'plan': '- Revise SQL\n- Pick two projects', 'outbox_id': null},
      ]};
    await tester.tap(find.text('Yes, I applied'));
    await tester.pumpAndSettle();
    expect(server.posts.last, isA<(String, Json)>().having((p) => p.$1, 'path', 'jobs/3/decide').having((p) => p.$2['action'], 'action', 'applied'));
    expect(find.text('Call on Monday at 5 pm.'), findsOneWidget);
    await shot(tester, 'status');
    expect(find.text('How to apply'), findsNothing);
    expect(find.text('Review draft'), findsOneWidget);
    await tester.tap(find.byTooltip('More choices'));
    await tester.pumpAndSettle();
    expect(find.text('Prepare application'), findsNothing);
    await tester.tap(find.text('Add an update'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('My own words'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'They called');
    await tester.pumpAndSettle();
    await shot(tester, 'update');
    await tester.tap(find.widgetWithText(FilledButton, 'Add'));
    await tester.pumpAndSettle();
    expect(server.posts.last.$1, 'jobs/3/update');
    await tester.tap(find.widgetWithText(FilledButton, 'Review reply'));
    await tester.pumpAndSettle();
    expect(find.text('Email'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Done').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Done').last);
    await tester.pumpAndSettle();
    expect(server.posts.last.$1, 'steps/8');
    await tester.scrollUntilVisible(find.text('Change'), -200, scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Change'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Offer'));
    await tester.pumpAndSettle();
    expect(server.posts.last.$2, {'stage': 'offer'});
    session.stop();
  });

  testWidgets('a wide window has a side menu and opens forms in the browser', (tester) async {
    final (server, session, _) = await open(tester);
    tester.view.physicalSize = const Size(1100, 780);
    tester.view.devicePixelRatio = 1;
    await tester.pumpAndSettle();
    expect(find.byType(SideMenu), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);
    await shot(tester, 'desktop');
    await tester.tap(find.text('Drafts'));
    await tester.pumpAndSettle();
    expect(find.text('Remote internship'), findsOneWidget);
    Navigator.push(tester.element(find.byType(SideMenu)), MaterialPageRoute<void>(builder: (_) => JobScreen(session: session, id: 3)));
    await tester.pumpAndSettle();
    await shot(tester, 'desktop_job');
    final opened = <Object?>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    const links = MethodChannel('plugins.flutter.io/url_launcher');
    const linux = 'dev.flutter.pigeon.url_launcher_linux.UrlLauncherApi.launchUrl';
    messenger.setMockMethodCallHandler(links, (call) async {
      opened.add((call.arguments as Map)['url']);
      return true;
    });
    messenger.setMockMessageHandler(linux, (message) async {
      opened.add((const StandardMessageCodec().decodeMessage(message) as List).first);
      return const StandardMessageCodec().encodeMessage(<Object?>[null]);
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(links, null);
      messenger.setMockMessageHandler(linux, null);
    });
    await tester.tap(find.text('Open form'));
    await tester.pumpAndSettle();
    expect(opened, ['https://jobs.lever.co/acme/1/apply']);
    expect(server.posts, isEmpty);
    await tester.tap(find.text('Yes, I submitted it'));
    await tester.pumpAndSettle();
    expect(server.posts.single.$1, 'jobs/3/decide');
    session.stop();
  });

  testWidgets('a laptop window puts things side by side', (tester) async {
    final (server, session, _) = await open(tester);
    tester.view.devicePixelRatio = 1;
    server.packet = {'note': 'Hello Taskdesk team,\n\n${'I built a helpdesk in TypeScript and kept it running for a year. ' * 6}\n\nThanks,\nA Student', 'plan': '1. Open the app.\n2. Write down two flaws.'};
    server.additions = [{'id': 3, 'url': 'https://www.linkedin.com/jobs/view/1/', 'text': '', 'status': 'needs_text', 'note': 'LinkedIn doesn\'t let other programs open its pages.', 'created_at': 1797688810, 'job': null}];
    Offset at(Finder f) => tester.getTopLeft(f.first);
    void beside(Finder left, Finder right) => expect(at(right).dx, greaterThan(at(left).dx + 250), reason: '$right beside $left');
    Future<void> visit(String name, Widget screen, void Function() check) async {
      Navigator.push(tester.element(find.byType(SideMenu)), MaterialPageRoute<void>(builder: (_) => screen));
      await tester.pumpAndSettle();
      check();
      await shot(tester, name);
      await tester.pageBack();
      await tester.pumpAndSettle();
    }

    server.copies = 8;
    await session.refresh(lists: true);
    for (final size in const [Size(1920, 1010), Size(1280, 800), Size(860, 800)]) {
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
      final w = size.width.toInt();
      final wide = w > 1000;
      await tester.tap(find.descendant(of: find.byType(SideMenu), matching: find.text('Roles')));
      await tester.pumpAndSettle();
      final cards = tester.widgetList<JobTile>(find.byType(JobTile)).map((t) => at(find.byWidget(t))).toList();
      expect(cards.where((c) => c.dy == cards.first.dy).length, {1920: 3, 1280: 2, 860: 1}[w]);
      await shot(tester, 'w${w}_roles');
      await tester.tap(find.descendant(of: find.byType(SideMenu), matching: find.text('Report')));
      await tester.pumpAndSettle();
      if (wide) beside(find.text('Search now'), find.text('Activity'));
      await shot(tester, 'w${w}_report');
      await visit('w${w}_role', JobScreen(session: session, id: 1), () {
        beside(find.text('Cover note'), find.text('How to apply'));
        beside(find.text('The company', skipOffstage: false), find.text('The work', skipOffstage: false));
      });
      server.extra = {'status': 'applied', 'stage': 'task', 'moves': [move('update', 'Add an update')]};
      await visit('w${w}_applied', JobScreen(session: session, id: 3), () => beside(find.text('Task or test to do'), find.text('Check before applying').evaluate().isEmpty ? find.text('Worth checking') : find.text('Check before applying')));
      server.extra = {};
      await visit('w${w}_unprepared', JobScreen(session: session, id: 3), () => beside(find.text('How to apply'), find.text('Check before applying')));
      await visit('w${w}_email', MessageScreen(session: session, message: draft), () => beside(find.text('Subject'), find.text('Ask for a correction')));
      await visit('w${w}_add', AddScreen(session: session), () => beside(find.text('Link'), find.text('Added lately')));
      await visit('w${w}_ask', AskScreen(session: session, id: 1), () {});
    }
    session.stop();
  });

  testWidgets('the mouse shows a hand over anything clickable and a text cursor over text boxes', (tester) async {
    final (server, session, _) = await open(tester);
    tester.view.physicalSize = const Size(1100, 1400);
    tester.view.devicePixelRatio = 1;
    server.extra = {'status': 'applied', 'stage': 'task', 'moves': [move('update', 'Add an update'), move('new', 'I didn\'t apply after all')],
      'steps': [{'id': 6, 'kind': 'interview', 'title': 'Call', 'detail': '', 'due': null, 'url': 'https://a.test/', 'warning': '', 'plan': '- Revise', 'outbox_id': null}]};
    await tester.pumpAndSettle();
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse, pointer: 1);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    final counts = <String, int>{};
    Future<void> check(String name) async => counts[name] = await hover(tester, mouse);
    Future<void> visit(String name, Widget screen) async {
      Navigator.push(tester.element(find.byType(SideMenu)), MaterialPageRoute<void>(builder: (_) => screen));
      await tester.pumpAndSettle();
      await check(name);
    }

    Future<void> back() async {
      await tester.pageBack();
      await tester.pumpAndSettle();
    }

    for (final tab in ['Drafts', 'Replies', 'Report', 'Roles']) {
      await tester.tap(find.descendant(of: find.byType(SideMenu), matching: find.text(tab)));
      await tester.pumpAndSettle();
      await check(tab);
    }
    await visit('role', JobScreen(session: session, id: 3));
    await tester.tap(find.byTooltip('More choices'));
    await tester.pumpAndSettle();
    await check('menu');
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    await back();
    await visit('ask', AskScreen(session: session, id: 1));
    await back();
    await visit('reply', AddReplyScreen(session: session));
    await back();
    await visit('update', UpdateScreen(session: session, id: 3, company: 'Acme'));
    await mouse.moveTo(tester.getCenter(find.byType(TextField)));
    await tester.pump();
    expect(RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1), SystemMouseCursors.text);
    await mouse.moveTo(tester.getBottomRight(find.byType(UpdateScreen)) - const Offset(5, 5));
    await tester.pump();
    expect(RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1), SystemMouseCursors.basic);
    expect(counts.values.every((n) => n > 0), isTrue, reason: '$counts');
    debugPrint('HOVERED $counts');
    session.stop();
  });

  testWidgets('what you add is followed from reading to the result', (tester) async {
    final (server, session, _) = await open(tester);
    Json item(int id, String status, {String note = '', Json? role, String url = 'https://www.linkedin.com/jobs/view/1/'}) =>
        {'id': id, 'url': url, 'text': '', 'status': status, 'note': note, 'created_at': 1797688810, 'job': role};
    Json role(String status, {int? score, String? reason}) =>
        {'id': 1, 'company': 'Acme', 'title': 'Backend internship', 'status': status, 'score': score, 'why': 'Good match.', 'filter_reason': reason};
    await tester.tap(find.byTooltip('Add something you found'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'https://jobs.lever.co/acme/1');
    await tester.pumpAndSettle();
    expect(find.textContaining('optional with this link'), findsOneWidget);
    server.additions = [item(1, 'reading', url: 'https://jobs.lever.co/acme/1')];
    await tester.tap(find.widgetWithText(FilledButton, 'Add'));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    expect(server.posts.single.$2['url'], 'https://jobs.lever.co/acme/1');
    expect(find.text('Reading it now'), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField).first).controller!.text, '');
    server.additions = [item(1, 'added', role: role('new'))];
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Added, under To review'), findsOneWidget);
    server.additions = [
      item(3, 'needs_text', note: 'LinkedIn doesn\'t let other programs open its pages.'),
      item(2, 'known', role: role('filtered', reason: 'overlaps your Uber internship')),
      item(1, 'added', role: role('new', score: 62)),
    ];
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(find.textContaining('Fit 62'), findsOneWidget);
    expect(find.text('It\'s under Put away: overlaps your Uber internship.'), findsOneWidget);
    await shot(tester, 'added');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async => call.method == 'Clipboard.getData' ? {'text': 'short'} : null);
    addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.tap(find.widgetWithText(FilledButton, 'Paste text').first);
    await tester.pumpAndSettle();
    await tester.enterText(find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField)), 'Acme wants an intern');
    await tester.tap(find.text('Read it'));
    await tester.pumpAndSettle();
    expect(server.posts.last, isA<(String, Json)>().having((p) => p.$1, 'path', 'additions/3').having((p) => p.$2['text'], 'text', 'Acme wants an intern'));
    await tester.tap(find.byTooltip('Remove'));
    await tester.pumpAndSettle();
    expect(server.posts.last.$2['action'], 'remove');
    server.counts = {'adding': 0, 'adding_stuck': 1};
    await session.refresh();
    await tester.pageBack();
    await tester.pumpAndSettle();
    await shot(tester, 'adding_bar');
    await tester.tap(find.text('A role you added needs something from you'));
    await tester.pumpAndSettle();
    expect(find.text('Added lately'), findsOneWidget);
    session.stop();
  });

  test('a draft reaches Thunderbird intact', () {
    final text = Alerts.thunderbird('a@b.co', "Intern, 'Backend' role", "Hi,\n\nI'm keen', attachment='x'\n100% & more", '/tmp/mail/A_Resume.pdf');
    final got = {for (final part in text.split(',')) part.split('=').first: Uri.decodeComponent(part.split('=').last)};
    expect(got, {'to': 'a@b.co', 'subject': "Intern, 'Backend' role", 'body': "Hi,\n\nI'm keen', attachment='x'\n100% & more", 'format': 'text', 'attachment': 'file:///tmp/mail/A_Resume.pdf'});
  });

  testWidgets('a draft can be corrected by asking, and put back', (tester) async {
    final (server, session, _) = await open(tester);
    await tester.tap(find.text('Drafts'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remote internship'));
    await tester.pumpAndSettle();
    String message() => tester.widget<TextField>(find.widgetWithText(TextField, 'Message')).controller!.text;
    final ask = find.widgetWithText(TextField, 'Ask for a correction');
    await tester.enterText(find.widgetWithText(TextField, 'Message'), 'My edit');
    await tester.enterText(ask, 'Make it shorter');
    await tester.pump();
    server.refuse = 'Claude couldn\'t make the correction just now';
    await tester.tap(find.byTooltip('Correct the draft'));
    await tester.pumpAndSettle();
    expect((message(), tester.widget<TextField>(ask).controller!.text), ('My edit', 'Make it shorter'));
    server.refuse = null;
    await tester.tap(find.byTooltip('Correct the draft'));
    await tester.pumpAndSettle();
    expect(server.posts.last.$1, 'outbox/7/revise');
    expect((server.posts.last.$2['instruction'], server.posts.last.$2['body']), ('Make it shorter', 'My edit'));
    expect(message(), 'Shorter.');
    expect(find.text('Cut it to one line.'), findsOneWidget);
    expect(find.textContaining('numbers: 77'), findsOneWidget);
    await tester.pumpAndSettle(const Duration(seconds: 5));
    await shot(tester, 'corrected');
    await tester.ensureVisible(find.text('Undo'));
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(message(), 'My edit');
    expect(find.textContaining('numbers: 77'), findsNothing);
    session.stop();
  });

  testWidgets('a prepared application can be corrected where it is shown', (tester) async {
    final (server, session, _) = await open(tester);
    await tester.tap(find.text('Student Software Engineer'));
    await tester.pumpAndSettle();
    final ask = find.widgetWithText(TextField, 'Ask for a correction');
    await tester.scrollUntilVisible(ask, 200, scrollable: find.byType(Scrollable).last);
    await tester.enterText(ask, 'Make it shorter');
    await tester.pumpAndSettle();
    expect(find.text('Undo'), findsNothing);
    await tester.ensureVisible(find.byTooltip('Correct the draft'));
    await tester.pumpAndSettle();
    server.packet = {'note': 'Short note', 'said': 'Cut it to one line.', 'can_undo': true};
    await tester.tap(find.byTooltip('Correct the draft'));
    await tester.pumpAndSettle();
    expect(server.posts.last, isA<(String, Json)>().having((p) => p.$1, 'path', 'jobs/1/packet').having((p) => p.$2['instruction'], 'text', 'Make it shorter'));
    expect(find.text('Short note'), findsOneWidget);
    expect(find.text('Cut it to one line.'), findsOneWidget);
    expect(tester.widget<TextField>(ask).controller!.text, '');
    await tester.ensureVisible(find.text('Undo'));
    await tester.pumpAndSettle();
    await shot(tester, 'packet');
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(server.posts.last.$2, {'undo': true});
    session.stop();
  });

  testWidgets('unsaved edits are not lost by going back', (tester) async {
    final (_, session, _) = await open(tester);
    await tester.tap(find.text('Drafts'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remote internship'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Message'), 'Edited');
    await tester.pump();
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Leave without saving?'), findsOneWidget);
    await tester.tap(find.text('Leave'));
    await tester.pumpAndSettle();
    expect(find.text('Messages'), findsOneWidget);
    session.stop();
  });

  testWidgets('a revoked device returns to pairing and forgets its token', (tester) async {
    final (server, session, store) = await open(tester);
    server.revoked = true;
    await session.refresh();
    await tester.pumpAndSettle();
    expect(find.text('Connect to your server'), findsOneWidget);
    expect(store.value, isNull);
  });
}
