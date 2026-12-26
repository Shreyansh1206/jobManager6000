import 'dart:io';

import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import 'api.dart';

/// Phone notifications. Android checks your server in the background; nothing passes through another company.
class Alerts {
  static const _channel = MethodChannel('jobmanager/alerts');
  static bool supported = Platform.isAndroid;

  static Future<T?> _call<T>(String method, [Object? value]) async => supported ? _channel.invokeMethod<T>(method, value) : null;

  static Future<void> start() => _call<void>('start');
  static Future<void> stop() => _call<void>('stop');
  static Future<void> check() => _call<void>('check');
  /// Screenshots, already cut into readable pieces by Android.
  static List<Uint8List> pictures(Object? found) => (found as List? ?? const []).cast<Uint8List>();
  static Future<List<Uint8List>> pick() async => pictures(await _call<List<Object?>>('pick'));

  static Future<void> settings() => _call<void>('settings');
  static Future<bool> allowed() async => await _call<bool>('allowed') ?? false;

  /// This app's build number.
  static Future<int> build() async => await _call<int>('build') ?? 0;

  /// Downloads the published version and opens Android's installer.
  static Future<void> update(String sha256) async {
    try {
      await _call<void>('update', sha256);
    } on PlatformException catch (e) {
      throw ApiError(e.message ?? 'Couldn\'t update');
    }
  }

  /// Opens your mail app with a message filled in. On a phone, [file] must be in the cache folder's "mail" directory.
  /// Returns the file when you have to attach it yourself.
  static Future<String?> compose(String to, String subject, String body, String? file) async {
    if (!supported) return _composeOnDesktop(to, subject, body, file);
    try {
      await _call<void>('compose', {'to': to, 'subject': subject, 'body': body, 'file': file});
    } on PlatformException catch (e) {
      throw ApiError(e.message ?? 'Couldn\'t open your mail app');
    }
    return null;
  }

  static Future<String?> _composeOnDesktop(String to, String subject, String body, String? file) async {
    try {
      final handler = await Process.run('xdg-mime', ['query', 'default', 'x-scheme-handler/mailto']);
      if ('${handler.stdout}'.toLowerCase().contains('thunderbird')) {
        await Process.start('thunderbird', ['-compose', thunderbird(to, subject, body, file)], mode: ProcessStartMode.detached);
        return null;
      }
      // Other mail apps take the text through a mailto link, which can't carry a file.
      final link = Uri.parse('mailto:${_encode(to)}?subject=${_encode(subject)}&body=${_encode(body.replaceAll('\n', '\r\n'))}');
      if (await launchUrl(link)) return file;
    } on Exception {
      // Reported below.
    }
    throw const ApiError('Couldn\'t open your mail app');
  }

  static String _encode(String text) => Uri.encodeComponent(text).replaceAll("'", '%27');

  /// What Thunderbird's -compose option takes. Encoded, so quotes and commas in the text can't be read as more options.
  static String thunderbird(String to, String subject, String body, String? file) => [
        'to=${_encode(to)}',
        'subject=${_encode(subject)}',
        'body=${_encode(body)}',
        'format=text',
        if (file != null) 'attachment=${_encode(Uri.file(file).toString())}',
      ].join(',');

  /// Calls [open] for a tapped notification, including one that launched the app.
  static Future<void> listen(void Function(Json target) open) async {
    if (!supported) return;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'open') open(Map<String, dynamic>.from(call.arguments as Map));
    });
    final first = await _channel.invokeMapMethod<String, dynamic>('opened');
    if (first != null) open(first);
  }
}
