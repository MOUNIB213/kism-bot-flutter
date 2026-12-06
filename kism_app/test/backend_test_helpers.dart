// 3AM3 — shared stub for the central backend (ecosystem v4).
//
// [BackendStub] records every HTTP request the [KismApiService]
// backend client makes and answers from a mutable [handler], so
// tests can assert the exact `/api/v1` path, method, JSON body and
// `Authorization` header of every write — and that a failed or
// offline backend leaves the fake Firestore projection untouched
// (no direct Firestore write is ever attempted).
//
// The default handler answers `200 {"id": "backend-id"}` for every
// request; tests that need a specific status or body assign
// [handler] before acting. The Firebase ID token provider returns
// 'firebase-id-token-test' unless [firebaseToken] is overridden.
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kism_app/services/api_service.dart';

class BackendStub {
  BackendStub({this.firebaseToken = 'firebase-id-token-test'});

  final String? firebaseToken;

  final List<http.Request> requests = [];

  http.Response Function(http.Request request)? handler;

  MockClient get client => MockClient((request) async {
        requests.add(request);
        final h = handler;
        if (h != null) return h(request);
        return jsonResponse({'id': 'backend-id'}, 200);
      });

  KismApiService api() {
    final api = KismApiService(httpClient: client);
    api.setFirebaseTokenProvider(() async => firebaseToken);
    return api;
  }

  /// The decoded JSON bodies of the recorded requests, in order.
  List<Map<String, dynamic>> get bodies => requests
      .map((r) => r.body.isEmpty
          ? <String, dynamic>{}
          : jsonDecode(r.body) as Map<String, dynamic>)
      .toList();

  /// The `METHOD /path` of every recorded request, in order.
  List<String> get calls =>
      requests.map((r) => '${r.method} ${r.url.path}').toList();

  /// JSON response with a UTF-8 body (`http.Response` itself is
  /// Latin-1 and cannot hold Arabic text).
  static http.Response jsonResponse(
    Map<String, dynamic> body,
    int status,
  ) {
    return http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      status,
      headers: {'content-type': 'application/json'},
    );
  }

  /// Answers 201 with the given id for POSTs, 200 `{}` otherwise.
  static http.Response created(
    http.Request request, {
    String id = 'backend-id',
  }) {
    if (request.method == 'POST') {
      return jsonResponse({'id': id}, 201);
    }
    return jsonResponse({}, 200);
  }

  /// Answers with the given status and an `error` message.
  static http.Response error(
    http.Request request, {
    int status = 500,
    String message = 'خطأ في الخادم',
  }) {
    return jsonResponse({'error': message}, status);
  }

  /// Simulates a dead backend: every request throws.
  static http.Response offline(http.Request request) {
    throw const SocketException('Failed host lookup');
  }
}
