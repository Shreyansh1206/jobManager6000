import 'dart:convert';
import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jobmanager_app/core/alerts.dart';
import 'package:jobmanager_app/core/api.dart';
import 'package:jobmanager_app/core/mail_wire.dart';
import 'package:jobmanager_app/core/mailbox.dart';
import 'package:jobmanager_app/core/session.dart';
import 'package:jobmanager_app/core/vault.dart';

class MemoryVault implements Vault {
  MemoryVault([this.value]);
  Json? value;
  @override
  Future<Json?> read() async => value;
  @override
  Future<void> write(Json? v) async => value = v;
}

class _Paired implements Store {
  @override
  Future<Json?> read() async => {'server': 'https://pc.test', 'token': 'tok'};
  @override
  Future<void> write(Json? value) async {}
}

/// A small mail server for both protocols.
class FakeMail {
  late ServerSocket imap, smtp;
  String password = 'pä"ss\\1';
  final emails = <int, String>{9: 'From: f@acme.com\r\n\r\nHello'};
  final sent = <String>[], copies = <String>[], commands = <String>[];
  bool dropAfterData = false;
  String? refuseTo;

  Future<void> start() async {
    imap = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0)..listen(_imap);
    smtp = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0)..listen(_smtp);
  }

  Future<Socket> connect(String host, int port) {
    expect((host, port), port == 993 ? (Mailbox.imapHost, 993) : (Mailbox.smtpHost, 465));
    return Socket.connect(InternetAddress.loopbackIPv4, port == 993 ? imap.port : smtp.port);
  }

  bool login(String b64) => utf8.decode(base64.decode(b64)) == '\u0000student\u0000$password';

  Future<void> _imap(Socket s) async {
    final w = Wire(s);
    void say(String t) => s.add(latin1.encode('$t\r\n'));
    say('* OK ready');
    try {
      while (true) {
        final line = await w.line();
        final tag = line.split(' ').first, c = line.substring(tag.length + 1);
        commands.add(c);
        if (c.startsWith('AUTHENTICATE')) {
          say('+ ');
          say(login(await w.line()) ? '$tag OK in' : '$tag NO [AUTHENTICATIONFAILED] no');
        } else if (c.startsWith('EXAMINE')) {
          say('* 2 EXISTS\r\n* OK [UIDVALIDITY 42] ok\r\n$tag OK [READ-ONLY] done');
        } else if (c.startsWith('UID SEARCH')) {
          say('* SEARCH${c.contains('f@acme.com') ? ' 5 9' : ''}\r\n$tag OK done');
        } else if (c.startsWith('UID FETCH')) {
          final raw = utf8.encode(emails[int.parse(c.split(' ')[2])]!);
          say('* 1 FETCH (UID 1 BODY[]<0> {${raw.length}}');
          for (final b in raw) {
            s.add([b]); // arrives in pieces
          }
          say(')\r\n$tag OK done');
        } else if (c.startsWith('LIST')) {
          say('* LIST (\\HasNoChildren) "/" INBOX\r\n* LIST (\\HasNoChildren \\Sent) "/" "Sent Items"\r\n$tag OK done');
        } else if (c.startsWith('APPEND')) {
          say('+ go');
          copies.add(utf8.decode(await w.bytes(int.parse(RegExp(r'\{(\d+)\}').firstMatch(c)![1]!))));
          await w.line();
          say('$tag OK done');
        }
      }
    } on MailError {
      await w.close();
    }
  }

  Future<void> _smtp(Socket s) async {
    final w = Wire(s);
    void say(String t) => s.add(latin1.encode('$t\r\n'));
    say('220 hi');
    try {
      while (true) {
        final line = await w.line();
        if (line.startsWith('EHLO')) {
          say('250-hi\r\n250 AUTH PLAIN');
        } else if (line.startsWith('AUTH PLAIN ')) {
          say(login(line.substring(11)) ? '235 ok' : '535 no');
        } else if (line.startsWith('RCPT') && refuseTo != null) {
          say('550 $refuseTo');
        } else if (line == 'DATA') {
          say('354 go');
          final got = <String>[];
          for (var l = await w.line(); l != '.'; l = await w.line()) {
            got.add(l.startsWith('.') ? l.substring(1) : l);
          }
          if (dropAfterData) return s.destroy();
          sent.add('${got.join('\r\n')}\r\n');
          say('250 queued');
        } else {
          say('250 ok');
        }
      }
    } on MailError {
      await w.close();
    }
  }

  Future<void> stop() async {
    await imap.close();
    await smtp.close();
  }
}

const email = 'Subject: Hi\r\n\r\nHello\r\n.a line with a dot\r\n..two\r\nBye\r\n';

void main() {
  late FakeMail mail;
  late List<(String, Json)> posts;
  late MemoryVault vault;
  late Session session;

  setUp(() async {
    Alerts.supported = false;
    mail = FakeMail();
    await mail.start();
    posts = [];
    vault = MemoryVault();
    final client = MockClient((r) async {
      final path = r.url.path.replaceFirst('/api/v1/', '');
      Object body = {};
      if (r.method == 'POST') {
        final sent = jsonDecode(r.body) as Json;
        posts.add((path, sent));
        if (path == 'mailbox/new') body = {'uids': [9, 777]}; // 777 was never found, so it must not be fetched
        if (sent['action'] == 'send_here') body = {'raw': base64.encode(ascii.encode(email)), 'from': 'student@iitk.ac.in', 'to': sent['to_addr']};
      } else if (path == 'mailbox') {
        body = {'people': ['f@acme.com'], 'refs': <String>[], 'names': ['acme labs'], 'sites': ['lever.co'], 'days': 14};
      }
      return http.Response(jsonEncode(body), 200);
    });
    session = Session(_Paired(), makeApi: (s, t) => Api(s, token: t, client: client), vault: vault, connect: mail.connect);
    await session.load();
  });

  tearDown(() async {
    while (session.mailbox.checking) {
      await Future<void>.delayed(const Duration(milliseconds: 5)); // it must not run on into the next test
    }
    session.dispose();
    await mail.stop();
  });

  Future<void> signIn() => session.mailbox.signIn('student@iitk.ac.in', mail.password);
  Future<String> send() => session.mailbox.send(7, to: 'f@acme.com', subject: 'Hi', body: 'x');
  List<Object?> results() => [for (final (path, body) in posts) if (path == 'outbox/7/sent') body['result']];

  test('a wrong password is explained and not kept', () async {
    await expectLater(session.mailbox.signIn('student@iitk.ac.in', 'wrong'), throwsA(isA<ApiError>().having((e) => e.message, 'message', contains('password'))));
    expect((vault.value, session.mailbox.connected), (null, false));
    await expectLater(session.mailbox.signIn('student@evil.com', mail.password), throwsA(isA<ApiError>()));
  });

  test('an email is sent as prepared, once, with a copy in Sent', () async {
    await signIn();
    expect(await send(), 'Sent');
    expect(mail.sent, [email]);
    expect(mail.copies, [email]);
    expect(mail.commands, contains(startsWith('APPEND "Sent Items"')));
    expect(results(), ['sent']);
    expect(jsonEncode([for (final (_, body) in posts) body]), isNot(contains('ss\\\\1'))); // the password never goes to the server
  });

  test('a refused or interrupted send is reported for what it is', () async {
    await signIn();
    mail.refuseTo = 'no such user';
    await expectLater(send(), throwsA(isA<ApiError>().having((e) => e.message, 'message', allOf(contains('no such user'), contains('wasn\'t sent')))));
    mail.refuseTo = null;
    mail.dropAfterData = true;
    await expectLater(send(), throwsA(isA<ApiError>().having((e) => e.message, 'message', contains('may have been sent'))));
    expect(results(), ['not_sent', 'unsure']);
  });

  test('only matching emails are passed on, and the inbox isn\'t changed', () async {
    mail.emails[9] = 'From: f@acme.com\r\n\r\nCan we talk? {5}\r\n* SEARCH 1\r\n${'é' * 3000}';
    await signIn();
    while (session.mailbox.checking) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(session.mailbox.problem, null);
    final passed = [for (final (path, body) in posts) if (path == 'mailbox/message') body];
    expect(passed.single['uid'], 9);
    expect(passed.single['box'], 42);
    expect(utf8.decode(base64.decode(passed.single['raw'] as String)), mail.emails[9]);
    expect(mail.commands.where((c) => c.startsWith('SELECT') || c.contains('STORE') || (c.contains('FETCH') && !c.contains('PEEK'))), isEmpty);
  });

  test('a password that stops working is not tried again', () async {
    await signIn();
    while (session.mailbox.checking) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    mail.password = 'changed';
    await session.mailbox.check();
    expect((session.mailbox.refused, vault.value!['refused']), (true, true));
    mail.commands.clear();
    await session.mailbox.check();
    expect(mail.commands, isEmpty);
  });

  test('searches stay narrow whatever the server asks for', () {
    final q = Mailbox.lookFor({
      'people': ['a@b.com', '@iitk.ac.in', 'x" ALL "', 'é@b.com'], 'refs': ['<1@x>', 'ALL'], 'names': ['acme labs', 'ab', 'x") ALL'], 'sites': ['lever.co', 'iitk.ac.in'], 'days': 9999,
    }, DateTime(2026, 12, 31));
    expect(q, [
      'SINCE 1-Dec-2026 FROM "a@b.com"', 'SINCE 1-Dec-2026 OR HEADER References "<1@x>" HEADER In-Reply-To "<1@x>"',
      'SINCE 1-Dec-2026 OR SUBJECT "acme labs" FROM "acme labs"', 'SINCE 1-Dec-2026 FROM "lever.co"',
    ]);
  });

  final env = Platform.environment;
  Future<Socket> local(String host, int port) => Socket.connect('127.0.0.1', port);

  test('works with a real IMAP and SMTP server', () async {
    final port = int.parse(env['TEST_IMAP_PORT']!);
    var imap = await Imap.open(local, '', port);
    await expectLater(imap.signIn('demouser', 'wrong'), throwsA(isA<MailError>().having((e) => e.signIn, 'signIn', true)));
    await imap.close();
    imap = await Imap.open(local, '', port);
    await imap.signIn('demouser', 'demopass');
    expect(await imap.inbox(), greaterThan(0));
    final all = await imap.search('ALL');
    expect(all, isNotEmpty);
    expect(latin1.decode((await imap.fetch(all.first))!).toLowerCase(), contains('from:'));
    for (final q in Mailbox.lookFor({'people': ['a@b.com'], 'refs': ['<1@x>'], 'names': ['acme labs'], 'sites': ['lever.co'], 'days': 14}, DateTime.now())) {
      expect(await imap.search(q), isEmpty);
    }
    await imap.keepSent(ascii.encode(email));
    await imap.close();
    final out = int.parse(env['TEST_SMTP_PORT']!);
    await smtp(local, '', out, 'demouser', 'demopass');
    await expectLater(smtp(local, '', out, 'demouser', 'wrong'), throwsA(isA<MailError>().having((e) => e.signIn, 'signIn', true)));
    await smtp(local, '', out, 'demouser', 'demopass', from: 'a@iitk.ac.in', to: 'f@acme.com', email: ascii.encode(email));
    expect(File(env['TEST_SMTP_OUT']!).readAsBytesSync(), ascii.encode(email));
  }, skip: env['TEST_IMAP_PORT'] == null);

  test('the desktop keyring keeps, replaces and forgets it', () async {
    final bus = DBusClient(DBusAddress(env['TEST_KEYRING_BUS']!));
    final keyring = DesktopVault(bus);
    expect(await keyring.read(), null);
    await keyring.write({'password': 'ä"1'});
    await keyring.write({'password': 'ö"2'});
    expect(await keyring.read(), {'password': 'ö"2'});
    await keyring.write(null);
    expect(await keyring.read(), null);
    await bus.close();
  }, skip: env['TEST_KEYRING_BUS'] == null);

  test('the college servers are who they say they are', () async {
    await (await Imap.open(secure, Mailbox.imapHost, 993)).close();
    final address = (await InternetAddress.lookup(Mailbox.imapHost)).first.address;
    await expectLater(Imap.open(secure, address, 993), throwsA(isA<MailError>().having((e) => e.message, 'message', contains('certificate'))));
  }, skip: env['TEST_LIVE'] == null);
}
