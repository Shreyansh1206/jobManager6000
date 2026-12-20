import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'alerts.dart';
import 'api.dart';
import 'mail_wire.dart';
import 'session.dart';
import 'vault.dart';

/// Your college mailbox, used from this device. The password stays in [vault]; your server never sees it.
/// The servers are fixed here so that nothing else can decide where the password is sent.
class Mailbox extends ChangeNotifier {
  Mailbox(this.session, this.vault, {this.connect = secure});
  final Session session;
  final Vault? vault;
  final Connect connect;

  static const imapHost = 'qasid.iitk.ac.in', smtpHost = 'mmtp.iitk.ac.in', domain = '@iitk.ac.in';
  static const _sites = {'ashbyhq.com', 'lever.co', 'greenhouse.io', 'greenhouse-mail.io', 'internshala.com', 'unstop.com'};

  Json? _account;
  bool checking = false;
  String? problem;
  Timer? _timer;
  bool _gone = false;

  bool get available => vault != null;
  bool get connected => _account != null;

  /// The password stopped working, so checks wait until you sign in again.
  bool get refused => _account?['refused'] == true;

  Future<void> load() async {
    if (vault == null) return;
    try {
      _account = await vault!.read();
    } on ApiError catch (e) {
      problem = e.message;
    } on Exception {
      problem = 'The saved password couldn\'t be read. Sign in again';
    }
    notifyListeners();
    _start();
  }

  /// The computer checks while the app is open. The phone checks in the background, with its notifications.
  void _start() {
    _timer?.cancel();
    _timer = null;
    if (!connected) return;
    unawaited(check());
    if (!Alerts.supported) _timer = Timer.periodic(const Duration(minutes: 5), (_) => check());
  }

  Future<Imap> _imap(String user, String password) async {
    final imap = await Imap.open(connect, imapHost, 993);
    try {
      await imap.signIn(user, password);
      return imap;
    } on MailError {
      await imap.close();
      rethrow;
    }
  }

  /// Tries the password on both servers, then keeps it on this device.
  Future<void> signIn(String address, String password) async {
    if (!address.endsWith(domain)) throw const ApiError('This works with iitk.ac.in addresses only');
    try {
      var user = address.split('@').first;
      try {
        await (await _imap(user, password)).close();
      } on MailError catch (e) {
        if (!e.signIn) rethrow;
        user = address; // some servers want the whole address
        await (await _imap(user, password)).close();
      }
      await smtp(connect, smtpHost, 465, user, password);
      final account = {'address': address, 'user': user, 'password': password};
      await vault!.write(account);
      _account = account;
      problem = null;
    } on MailError catch (e) {
      throw ApiError(e.message);
    }
    notifyListeners();
    _start();
  }

  Future<void> signOut() async {
    _timer?.cancel();
    _timer = null;
    if (vault != null && connected) await vault!.write(null);
    _account = null;
    problem = null;
    notifyListeners();
  }

  Future<void> _refused(String message) async {
    problem = message;
    _account = {...?_account, 'refused': true};
    try {
      await vault!.write(_account);
    } on ApiError {
      // It's remembered until the app closes.
    }
  }

  /// Sends a draft exactly as it's shown. Returns what to tell you.
  Future<String> send(int id, {required String to, required String subject, required String body}) async {
    final account = _account!;
    final user = account['user'] as String, password = account['password'] as String;
    final ready = await session.act('outbox/$id', {'action': 'send_here', 'to_addr': to, 'subject': subject, 'body': body}) as Json;
    final email = base64.decode(ready['raw'] as String);
    MailError? failure;
    try {
      if (ready['to'] != to.trim() || ready['from'] != account['address']) throw const MailError('The prepared email doesn\'t match this draft');
      await smtp(connect, smtpHost, 465, user, password, from: account['address'] as String, to: to.trim(), email: email);
    } on MailError catch (e) {
      failure = e;
      if (e.signIn) await _refused(e.message);
    }
    final told = await _report(id, {'result': failure == null ? 'sent' : (failure.unsure ? 'unsure' : 'not_sent'), 'error': failure?.message ?? ''});
    if (failure != null) {
      throw ApiError(failure.unsure ? 'The connection dropped, so it may have been sent. Check your Sent folder.' : '${failure.message}. It wasn\'t sent.');
    }
    if (!told) return 'It was sent, but your server couldn\'t be told. Under Drafts, mark it as sent.';
    try {
      final imap = await _imap(user, password);
      try {
        await imap.keepSent(email).timeout(const Duration(seconds: 20));
      } finally {
        await imap.close();
      }
    } on Exception {
      return 'Sent. A copy couldn\'t be saved in your Sent folder.';
    }
    return 'Sent';
  }

  Future<bool> _report(int id, Json result) async {
    for (var wait = 0; wait < 4; wait++) {
      await Future<void>.delayed(Duration(seconds: wait * 2));
      try {
        await session.act('outbox/$id/sent', result);
        return true;
      } on ApiError catch (e) {
        if (e.code >= 400 && e.code < 500) return false;
      }
    }
    return false;
  }

  /// Looks for emails about your applications and passes only those to your server.
  Future<void> check() async {
    if (!connected || refused || checking || session.api == null) return;
    if (Alerts.supported) return Alerts.check();
    checking = true;
    notifyListeners();
    Imap? imap;
    try {
      final api = session.api!;
      final queries = lookFor(await api.get('mailbox') as Json, DateTime.now());
      imap = await _imap(_account!['user'] as String, _account!['password'] as String);
      final box = await imap.inbox();
      final found = <int>{};
      for (final q in queries) {
        found.addAll(await imap.search(q));
      }
      final fresh = ((await api.post('mailbox/new', {'box': box, 'uids': found.toList()}) as Json)['uids'] as List).cast<int>()..sort();
      for (final uid in fresh.where(found.contains).take(40)) {
        final raw = await imap.fetch(uid);
        if (raw != null) await api.post('mailbox/message', {'box': box, 'uid': uid, 'raw': base64.encode(raw)}, timeout: const Duration(minutes: 1));
      }
      problem = null;
      unawaited(session.refresh(lists: fresh.isNotEmpty));
    } on MailError catch (e) {
      problem = e.message;
      if (e.signIn) await _refused(e.message);
    } on ApiError catch (e) {
      problem = e.message;
    } on IOException {
      problem = 'Can\'t reach the college mail server';
    } finally {
      await imap?.close();
      checking = false;
      notifyListeners();
    }
  }

  /// A check can still be under way when the app closes.
  @override
  void notifyListeners() {
    if (!_gone) super.notifyListeners();
  }

  @override
  void dispose() {
    _gone = true;
    _timer?.cancel();
    super.dispose();
  }

  /// The searches to run. Anything that isn't a full address, a message ID, a known site or a longer company name is dropped,
  /// so no list from the server can match your whole inbox.
  static List<String> lookFor(Json watch, DateTime now) {
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    final from = now.subtract(Duration(days: (watch['days'] as int).clamp(1, 30)));
    final since = 'SINCE ${from.day}-${months[from.month - 1]}-${from.year}';
    Iterable<String> list(String key, String shape) =>
        (watch[key] as List).cast<String>().where((v) => v.length < 250 && RegExp(shape).hasMatch(v)).take(100);
    return [
      for (final p in list('people', r'''^[^\s"\\@]+@[^\s"\\@]+\.[^\s"\\@]+$''').where(_ascii)) '$since FROM "$p"',
      for (final r in list('refs', r'''^<[^\s"\\<>]+@[^\s"\\<>]+>$''').where(_ascii)) '$since OR HEADER References "$r" HEADER In-Reply-To "$r"',
      for (final n in list('names', r'^[a-z0-9 ]{6,}$')) '$since OR SUBJECT "$n" FROM "$n"',
      for (final s in list('sites', '.').where(_sites.contains)) '$since FROM "$s"',
    ];
  }

  static bool _ascii(String v) => v.codeUnits.every((c) => c > 32 && c < 127);
}
