import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

/// Keeps the resume where your mail app and upload buttons can pick it up.
Future<File> keepResume(List<int> bytes, String? person) async {
  final name = '${(person ?? 'My').replaceAll(RegExp(r'[^A-Za-z0-9]+'), '_')}_Resume.pdf';
  final file = File('${(await getTemporaryDirectory()).path}/mail/$name');
  file.parent.createSync(recursive: true);
  file.writeAsBytesSync(bytes, flush: true);
  return file;
}

/// The page inside the app that shows a company's form.
abstract class FormBrowser {
  static FormBrowser Function() make = _WebBrowser.new;

  /// Forms can only be filled on the phone. Elsewhere they open in your normal browser.
  static bool get available => Platform.isAndroid || make != _WebBrowser.new;

  Widget view();
  Future<void> open(String url);
  Future<String> address();

  /// The value of a JavaScript expression. Throws when the page went away or the expression failed.
  Future<dynamic> eval(String expression);

  /// Offered when you tap an upload button on the page yourself.
  set upload(File file);
}

class _WebBrowser implements FormBrowser {
  _WebBrowser() {
    controller
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(NavigationDelegate(
          onNavigationRequest: (r) => RegExp('^(https?|about|blob|data):').hasMatch(r.url) ? NavigationDecision.navigate : NavigationDecision.prevent));
    if (controller.platform case final AndroidWebViewController android) {
      android.setOnShowFileSelector((params) async {
        final pictures = params.acceptTypes.isNotEmpty && params.acceptTypes.every((t) => t.startsWith('image/'));
        return _upload == null || pictures ? [] : [_upload!.uri.toString()];
      });
    }
  }

  final controller = WebViewController();
  File? _upload;

  @override
  set upload(File file) => _upload = file;
  @override
  Widget view() => WebViewWidget(controller: controller);
  @override
  Future<void> open(String url) => controller.loadRequest(Uri.parse(url));
  @override
  Future<String> address() async => await controller.currentUrl() ?? '';

  @override
  Future<dynamic> eval(String expression) async {
    dynamic result = await controller.runJavaScriptReturningResult('JSON.stringify({v: $expression})');
    for (var i = 0; i < 2 && result is String; i++) {
      result = jsonDecode(result); // Android hands strings back still in quotes
    }
    if (result is! Map || !result.containsKey('v')) throw const FormatException('The page gave no answer');
    return result['v'];
  }
}
