import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'alerts.dart';
import 'api.dart';
import 'mail_wire.dart';
import 'mailbox.dart';
import 'vault.dart';

/// Where the connection is remembered: the app's private folder, excluded from backups.
abstract class Store {
  Future<Json?> read();
  Future<void> write(Json? value);
}

class FileStore implements Store {
  Future<File> get _file async => File('${(await getApplicationSupportDirectory()).path}/connection.json');

  @override
  Future<Json?> read() async {
    final file = await _file;
    if (!await file.exists()) return null;
    try {
      return jsonDecode(await file.readAsString()) as Json;
    } on FormatException {
      return null;
    }
  }

  @override
  Future<void> write(Json? value) async {
    final file = await _file;
    if (value == null) {
      if (await file.exists()) await file.delete();
      return;
    }
    await file.create(recursive: true);
    if (Platform.isLinux) await Process.run('chmod', ['600', file.path]);
    await file.writeAsString(jsonEncode(value), flush: true);
  }
}

typedef ApiFactory = Api Function(Uri server, String? token);

/// The connection to your server, plus the counts shown around the app.
class Session extends ChangeNotifier {
  Session(this.store, {ApiFactory? makeApi, Vault? vault, Connect connect = secure}) : _makeApi = makeApi ?? ((s, t) => Api(s, token: t)) {
    mailbox = Mailbox(this, vault, connect: connect);
  }
  late final Mailbox mailbox;
  final Store store;
  final ApiFactory _makeApi;

  Api? api;
  bool ready = false;
  Json summary = {};
  String? problem;

  /// Goes up whenever lists should reload.
  int version = 0;
  Timer? _timer;
  bool _gone = false;

  bool get paired => api != null;
  bool get busy => (summary['working'] as List? ?? const []).isNotEmpty;

  Future<void> load() async {
    final saved = await store.read();
    if (saved != null) api = _makeApi(Uri.parse(saved['server'] as String), saved['token'] as String);
    ready = true;
    notifyListeners();
    if (paired) {
      await refresh();
      await mailbox.load();
    }
  }

  Future<void> pair(String address, String code) async {
    final server = parseServer(address);
    final open = _makeApi(server, null);
    final String token;
    try {
      final name = Platform.isAndroid ? 'Android phone' : Platform.localHostname;
      token = (await open.post('pair', {'code': code, 'device': name}))['token'] as String;
    } finally {
      open.close();
    }
    await store.write({'server': server.toString(), 'token': token});
    api = _makeApi(server, token);
    notifyListeners();
    await refresh();
  }

  Future<void> forget() async {
    stop();
    unawaited(Alerts.stop());
    try {
      await mailbox.signOut(); // the password goes when the connection does
    } on ApiError {
      // A locked keyring keeps it, still encrypted.
    }
    api?.close();
    api = null;
    summary = {};
    problem = null;
    await store.write(null);
    notifyListeners();
  }

  /// Reload the counts, and the lists too when something changed on the server.
  Future<void> refresh({bool lists = false}) async {
    final current = api;
    if (current == null) return;
    try {
      final next = await current.get('summary') as Json;
      if (api != current) return;
      if (lists || jsonEncode(next) != jsonEncode(summary)) version++;
      summary = next;
      problem = null;
    } on ApiError catch (e) {
      if (api != current) return;
      if (e.code == 401) return forget();
      problem = e.message;
    }
    notifyListeners();
  }

  Future<dynamic> act(String path, Json body, {Duration timeout = const Duration(seconds: 20)}) async {
    try {
      return await api!.post(path, body, timeout: timeout);
    } on ApiError catch (e) {
      if (e.code == 401) await forget();
      rethrow;
    } finally {
      unawaited(refresh(lists: true));
    }
  }

  /// Poll while the app is on screen: often while the server is working, otherwise rarely.
  void start() {
    stop();
    if (!paired) return;
    _timer = Timer(Duration(seconds: busy ? 4 : 30), () async {
      await refresh();
      if (_timer != null) start();
    });
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  /// An answer can still be on its way when the app closes.
  @override
  void notifyListeners() {
    if (!_gone) super.notifyListeners();
  }

  @override
  void dispose() {
    _gone = true;
    stop();
    mailbox.dispose();
    super.dispose();
  }
}
