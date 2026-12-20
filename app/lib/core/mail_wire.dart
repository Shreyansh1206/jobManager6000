import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// What went wrong with the college mailbox, in words for the screen.
class MailError implements Exception {
  const MailError(this.message, {this.signIn = false, this.unsure = false});
  final String message;

  /// The mailbox refused the password, so trying again by itself would risk locking the account.
  final bool signIn;

  /// The email may or may not have gone out.
  final bool unsure;
  @override
  String toString() => message;
}

typedef Connect = Future<Socket> Function(String host, int port);

/// Encrypted, and only to a server whose certificate checks out.
Future<Socket> secure(String host, int port) => SecureSocket.connect(host, port, timeout: const Duration(seconds: 20));

/// Reads lines and fixed-size blocks from a connection.
class Wire {
  Wire(this.socket) {
    _sub = socket.listen((d) {
      _data = _at == _data.length ? d : Uint8List.fromList([..._data.sublist(_at), ...d]);
      _at = 0;
      _wake();
    }, onError: (Object _) => _end(), onDone: _end);
    socket.done.then((_) {}, onError: (Object _) {}); // failed writes show up as a closed connection
  }

  static Future<Wire> open(Connect connect, String host, int port) async {
    try {
      return Wire(await connect(host, port));
    } on HandshakeException {
      throw const MailError('The college mail server\'s certificate couldn\'t be verified, so nothing was sent to it');
    } on IOException {
      throw const MailError('Can\'t reach the college mail server');
    } on TimeoutException {
      throw const MailError('Can\'t reach the college mail server');
    }
  }

  final Socket socket;
  late final StreamSubscription<Uint8List> _sub;
  Uint8List _data = Uint8List(0);
  int _at = 0;
  bool _closed = false;
  Completer<void>? _waiting;

  void _wake() {
    _waiting?.complete();
    _waiting = null;
  }

  void _end() {
    _closed = true;
    _wake();
  }

  Future<void> _more() async {
    if (_closed) throw const MailError('The college mail server closed the connection');
    final waiting = _waiting = Completer<void>();
    await waiting.future.timeout(const Duration(seconds: 45), onTimeout: () {
      _waiting = null;
      throw const MailError('The college mail server took too long');
    });
  }

  Future<String> line() async {
    var from = _at;
    while (true) {
      final end = _data.indexOf(10, from);
      if (end >= 0) {
        final text = latin1.decode(_data.sublist(_at, end));
        _at = end + 1;
        return text.endsWith('\r') ? text.substring(0, text.length - 1) : text;
      }
      final had = _data.length - _at;
      await _more();
      from = _at + had;
    }
  }

  Future<Uint8List> bytes(int count) async {
    if (count > 4000000) throw const MailError('The college mail server sent something unexpected');
    while (_data.length - _at < count) {
      await _more();
    }
    final out = _data.sublist(_at, _at + count);
    _at += count;
    return out;
  }

  void send(List<int> bytes) => socket.add(bytes);

  Future<void> close() async {
    await _sub.cancel();
    socket.destroy();
  }
}

String plainLogin(String user, String password) => base64.encode(utf8.encode('\u0000$user\u0000$password'));

/// Just enough IMAP to look for emails without changing the mailbox, and to keep a copy of a sent one.
class Imap {
  Imap(this._wire);
  final Wire _wire;
  int _tag = 0;

  static Future<Imap> open(Connect connect, String host, int port) async {
    final wire = await Wire.open(connect, host, port);
    try {
      if (!(await wire.line()).startsWith('* OK')) throw const MailError('The college mail server isn\'t available right now');
      return Imap(wire);
    } on MailError {
      await wire.close();
      rethrow;
    }
  }

  /// Sends a command and collects the answer. [then] goes out when the server asks for more.
  Future<List<(String, List<Uint8List>)>> run(String command, {List<int>? then}) async {
    final tag = 'j${++_tag}';
    _wire.send(ascii.encode('$tag $command\r\n'));
    final answer = <(String, List<Uint8List>)>[];
    while (true) {
      var text = await _wire.line();
      final blocks = <Uint8List>[];
      for (var m = _block.firstMatch(text); m != null; m = _block.firstMatch(text)) {
        blocks.add(await _wire.bytes(int.parse(m[1]!)));
        text = '${text.substring(0, m.start)}${await _wire.line()}';
      }
      if (text.startsWith('+') && then != null) {
        _wire.send([...then, 13, 10]);
        then = null;
      } else if (text.startsWith('$tag ')) {
        final result = text.substring(tag.length + 1);
        if (result.toUpperCase().startsWith('OK')) return answer;
        throw MailError('The college mail server said: $result');
      } else {
        answer.add((text, blocks));
      }
    }
  }

  static final _block = RegExp(r'\{(\d+)\}$');

  Future<void> signIn(String user, String password) async {
    try {
      await run('AUTHENTICATE PLAIN', then: ascii.encode(plainLogin(user, password)));
    } on MailError catch (e) {
      if (!e.message.startsWith('The college mail server said: NO')) rethrow;
      if (RegExp('UNAVAILABLE|INUSE|LIMIT|SERVERBUG', caseSensitive: false).hasMatch(e.message)) throw const MailError('The college mail server isn\'t available right now');
      throw const MailError('Your college mail didn\'t accept that password', signIn: true);
    }
  }

  /// Opens the inbox read-only, so nothing gets marked as read. Returns the number that tells one inbox from another.
  Future<int> inbox() async {
    for (final (text, _) in await run('EXAMINE INBOX')) {
      final m = RegExp(r'UIDVALIDITY (\d+)').firstMatch(text);
      if (m != null) return int.parse(m[1]!);
    }
    return 0;
  }

  Future<Set<int>> search(String query) async => {
        for (final (text, _) in await run('UID SEARCH $query'))
          if (text.startsWith('* SEARCH')) ...text.substring(8).trim().split(' ').map(int.tryParse).whereType<int>(),
      };

  /// The start of an email, which holds its text. Null if it's gone.
  Future<Uint8List?> fetch(int uid) async {
    for (final (text, blocks) in await run('UID FETCH $uid (BODY.PEEK[]<0.$mostBytes>)')) {
      if (text.contains('FETCH') && blocks.isNotEmpty) return blocks.first;
    }
    return null;
  }

  static const mostBytes = 900000;

  Future<void> keepSent(List<int> email) async {
    var folder = 'Sent';
    final names = <String>[];
    for (final (text, _) in await run('LIST "" "*"')) {
      final m = RegExp(r'^\* LIST \(([^)]*)\) (?:"[^"]*"|NIL) "?([^"]+)"?$').firstMatch(text);
      if (m == null) continue;
      names.add(m[2]!);
      if (m[1]!.toLowerCase().contains(r'\sent')) folder = m[2]!;
    }
    if (!names.contains(folder)) folder = names.firstWhere((n) => RegExp(r'^(INBOX[./])?sent([ -](items|mail|messages))?$', caseSensitive: false).hasMatch(n), orElse: () => '');
    if (folder.isEmpty) throw const MailError('No Sent folder was found');
    await run('APPEND "$folder" (\\Seen) {${email.length}}', then: email);
  }

  Future<void> close() => _wire.close();
}

/// Sends one finished email, or checks the password when [email] is null.
Future<void> smtp(Connect connect, String host, int port, String user, String password, {String from = '', String to = '', List<int>? email}) async {
  final wire = await Wire.open(connect, host, port);
  Future<(int, String)> answer() async {
    while (true) {
      final text = await wire.line();
      final code = text.length < 3 ? null : int.tryParse(text.substring(0, 3));
      if (code == null) throw const MailError('The college mail server sent something unexpected');
      if (text.length == 3 || text[3] != '-') return (code, text);
    }
  }

  Future<void> say(String command, int expected) async {
    wire.send(ascii.encode('$command\r\n'));
    final (code, text) = await answer();
    if (code != expected) throw MailError('The college mail server said: $text');
  }

  var sending = false;
  try {
    final (hello, text) = await answer();
    if (hello != 220) throw MailError('The college mail server said: $text');
    await say('EHLO localhost', 250);
    wire.send(ascii.encode('AUTH PLAIN ${plainLogin(user, password)}\r\n'));
    final (code, reply) = await answer();
    if (code == 535) throw const MailError('Your college mail didn\'t accept that password', signIn: true);
    if (code != 235) throw MailError('The college mail server said: $reply');
    if (email != null) {
      if ('$from$to'.contains(RegExp(r'[\s<>\x00-\x1f]'))) throw const MailError('That address isn\'t valid');
      await say('MAIL FROM:<$from>', 250);
      await say('RCPT TO:<$to>', 250);
      await say('DATA', 354);
      final body = latin1.decode(email).replaceAll('\r\n.', '\r\n..'); // a lone dot would end the email early
      wire.send(latin1.encode('${body.startsWith('.') ? '.' : ''}$body${body.endsWith('\r\n') ? '' : '\r\n'}.\r\n'));
      sending = true;
      final (done, result) = await answer();
      sending = false;
      if (done != 250) throw MailError('The college mail server said: $result');
    }
    wire.send(ascii.encode('QUIT\r\n'));
  } on MailError catch (e) {
    if (sending) throw const MailError('The connection dropped while sending', unsure: true);
    throw MailError(e.message, signIn: e.signIn);
  } finally {
    await wire.close();
  }
}
