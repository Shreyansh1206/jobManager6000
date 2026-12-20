import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

typedef Json = Map<String, dynamic>;

class ApiError implements Exception {
  const ApiError(this.message, [this.code = 0]);
  final String message;
  final int code;
  @override
  String toString() => message;
}

/// Accepts only encrypted addresses. Plain http is allowed for this same computer.
Uri parseServer(String input) {
  var text = input.trim();
  if (!text.contains('://')) text = 'https://$text';
  final uri = Uri.tryParse(text);
  if (uri == null || uri.host.isEmpty) throw const ApiError('That address doesn\'t look right');
  final local = uri.host == 'localhost' || uri.host == '127.0.0.1';
  if (uri.scheme != 'https' && !(uri.scheme == 'http' && local)) {
    throw const ApiError('The address must start with https://');
  }
  return Uri(scheme: uri.scheme, host: uri.host, port: uri.hasPort ? uri.port : null);
}

class Api {
  Api(this.server, {this.token, http.Client? client}) : _http = client ?? http.Client();
  final Uri server;
  final String? token;
  final http.Client _http;

  Future<dynamic> get(String path, [Map<String, String>? query]) => _call('GET', path, query: query);
  Future<dynamic> post(String path, Json body, {Duration timeout = const Duration(seconds: 20)}) => _call('POST', path, body: body, timeout: timeout);

  /// A file, such as the resume to attach.
  Future<List<int>> file(String path) async {
    final response = await _send('GET', path);
    if (response.statusCode == 200) return response.bodyBytes;
    throw ApiError('The server couldn\'t provide the file (${response.statusCode})', response.statusCode);
  }

  Future<http.Response> _send(String method, String path, {Map<String, String>? query, Json? body, Duration timeout = const Duration(seconds: 20)}) async {
    final request = http.Request(method, server.replace(path: '/api/v1/$path', queryParameters: query))
      ..followRedirects = false; // the token must not travel to another address
    if (token != null) request.headers['Authorization'] = 'Bearer $token';
    if (body != null) {
      request.headers['Content-Type'] = 'application/json';
      request.body = jsonEncode(body);
    }
    try {
      return await http.Response.fromStream(await _http.send(request)).timeout(timeout);
    } on TimeoutException {
      throw const ApiError('The server took too long. Refresh to see whether it went through.');
    } on http.ClientException {
      throw const ApiError('Can\'t reach your server');
    } on IOException {
      throw const ApiError('Can\'t reach your server');
    }
  }

  Future<dynamic> _call(String method, String path, {Map<String, String>? query, Json? body, Duration timeout = const Duration(seconds: 20)}) async {
    final response = await _send(method, path, query: query, body: body, timeout: timeout);
    dynamic data;
    try {
      data = jsonDecode(utf8.decode(response.bodyBytes));
    } on FormatException {
      throw ApiError('That address isn\'t a Job Manager server', response.statusCode);
    }
    if (response.statusCode == 200) return data;
    final detail = data is Map ? data['detail'] : null;
    throw ApiError(detail is String ? detail : 'The server refused this (${response.statusCode})', response.statusCode);
  }

  void close() => _http.close();
}
