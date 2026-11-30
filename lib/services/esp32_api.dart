import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'session_access.dart';

class Esp32ApiException implements Exception {
  final String message;
  final int? statusCode;
  final SessionAccess? access;

  const Esp32ApiException(
    this.message, {
    this.statusCode,
    this.access,
  });

  @override
  String toString() => message;
}

class Esp32Api {
  final String baseUrl;
  final http.Client _client;
  final Duration timeout;

  Esp32Api({
    required this.baseUrl,
    http.Client? client,
    this.timeout = const Duration(seconds: 2),
  }) : _client = client ?? http.Client();

  Future<http.Response> _request(
    String path, {
    bool post = false,
    String? token,
  }) {
    final uri = Uri.parse('$baseUrl$path');

    final headers = {
      'Accept': 'application/json',
      'Cache-Control': 'no-store',
      if (token != null)
        'Authorization': 'Bearer $token',
    };

    return (post
            ? _client.post(
                uri,
                headers: headers,
              )
            : _client.get(
                uri,
                headers: headers,
              ))
        .timeout(timeout);
  }

  Map<String, dynamic> _json(
    http.Response response,
  ) =>
      jsonDecode(response.body)
          as Map<String, dynamic>;

  SessionAccess _state(
    Map<String, dynamic> body,
  ) =>
      switch (body['state']) {
        'local' => SessionAccess.local,
        'available' => SessionAccess.available,
        'busy' => SessionAccess.busy,
        'authorized' => SessionAccess.authorized,
        _ => throw const FormatException(
            'Unknown session state',
          ),
      };

  SessionAccess _deniedState(int code) =>
      switch (code) {
        409 => SessionAccess.busy,
        423 => SessionAccess.local,
        _ => SessionAccess.disconnected,
      };

  Esp32ApiException _failure(
    String message,
    int code,
  ) {
    final denied =
        [401, 403, 409, 423].contains(code);

    return Esp32ApiException(
      message,
      statusCode: code,
      access:
          denied ? _deniedState(code) : null,
    );
  }

  Future<SessionAccess>
      getSessionState() async {
    final response =
        await _request('/api/session');

    if (response.statusCode != 200) {
      throw _failure(
        'Session request failed.',
        response.statusCode,
      );
    }

    return _state(_json(response));
  }

  Future<String> acquireSession() async {
    final response = await _request(
      '/api/session/acquire',
      post: true,
    );

    if (response.statusCode != 200) {
      throw _failure(
        'Access denied.',
        response.statusCode,
      );
    }

    final body = _json(response);
    final token = body['token'];

    if (_state(body) !=
            SessionAccess.authorized ||
        token is! String ||
        token.isEmpty) {
      throw const FormatException(
        'Invalid session token',
      );
    }

    return token;
  }

  Future<void> releaseSession(
    String token,
  ) async {
    final response = await _request(
      '/api/session/release',
      post: true,
      token: token,
    );

    if (response.statusCode != 200 &&
        response.statusCode != 204) {
      throw _failure(
        'Release not confirmed.',
        response.statusCode,
      );
    }
  }

  Future<Map<String, dynamic>> getStatus(
    String token,
  ) async {
    final response = await _request(
      '/api/status',
      token: token,
    );

    if (response.statusCode != 200) {
      throw _failure(
        'Status request failed.',
        response.statusCode,
      );
    }

    return _json(response);
  }

  Future<void> sendCommand(
    String path,
    String token,
  ) async {
    final response = await _request(
      path,
      post: true,
      token: token,
    );

    if (response.statusCode != 200) {
      throw _failure(
        'Command failed: '
        '${response.statusCode}',
        response.statusCode,
      );
    }
  }

  void dispose() {
    _client.close();
  }
}