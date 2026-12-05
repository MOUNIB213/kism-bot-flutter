// 3AM3 — KismApiService file-pipe auth tests (v3.1).
//
// Verifies the header-selection logic of [KismApiService.buildFileHeaders]
// (used by uploadFile / downloadFile / getFiles):
// a Firebase ID token from [KismApiService.firebaseTokenProvider] wins
// over the Telegram session token, the Telegram token is the fallback,
// and no Authorization header is sent when neither exists.
// No network is involved: only the header builder is exercised.
//
// NOTE: the 401-clears-session behaviour lives in the private [_decode]
// / [_decodeBytes] helpers and the HTTP calls use the top-level `http`
// client, so it cannot be tested without a network stub — it is covered
// by the existing behaviour of those helpers, not by this file.
import 'package:flutter_test/flutter_test.dart';
import 'package:kism_app/services/api_service.dart';

void main() {
  group('buildFileHeaders — v3.1 file-pipe auth', () {
    test('Firebase token is preferred when the provider returns one', () async {
      final api = KismApiService()
        ..token = 'telegram-token-123'
        ..setFirebaseTokenProvider(() async => 'firebase-id-token-abc');

      final headers = await api.buildFileHeaders();

      expect(headers, {'Authorization': 'Bearer firebase-id-token-abc'});
    });

    test('Telegram token is used when the provider returns null', () async {
      final api = KismApiService()
        ..token = 'telegram-token-123'
        ..setFirebaseTokenProvider(() async => null);

      final headers = await api.buildFileHeaders();

      expect(headers, {'Authorization': 'Bearer telegram-token-123'});
    });

    test('Telegram token is used when the provider returns an empty string',
        () async {
      final api = KismApiService()
        ..token = 'telegram-token-123'
        ..setFirebaseTokenProvider(() async => '');

      final headers = await api.buildFileHeaders();

      expect(headers, {'Authorization': 'Bearer telegram-token-123'});
    });

    test('Telegram token is used when no provider is set', () async {
      final api = KismApiService()..token = 'telegram-token-123';

      final headers = await api.buildFileHeaders();

      expect(headers, {'Authorization': 'Bearer telegram-token-123'});
    });

    test('no header when neither a Firebase nor a Telegram token exists',
        () async {
      final api = KismApiService()
        ..setFirebaseTokenProvider(() async => null);

      expect(await api.buildFileHeaders(), isEmpty);
    });

    test('no header when there is no provider and no Telegram token',
        () async {
      final api = KismApiService();

      expect(await api.buildFileHeaders(), isEmpty);
    });

    test('a throwing provider falls back to the Telegram token', () async {
      final api = KismApiService()
        ..token = 'telegram-token-123'
        ..setFirebaseTokenProvider(() async => throw StateError('no user'));

      final headers = await api.buildFileHeaders();

      expect(headers, {'Authorization': 'Bearer telegram-token-123'});
    });

    test('setFirebaseTokenProvider(null) clears the provider', () async {
      final api = KismApiService()
        ..token = 'telegram-token-123'
        ..setFirebaseTokenProvider(() async => 'firebase-id-token-abc');
      expect(
        await api.buildFileHeaders(),
        {'Authorization': 'Bearer firebase-id-token-abc'},
      );

      api.setFirebaseTokenProvider(null);

      expect(
        await api.buildFileHeaders(),
        {'Authorization': 'Bearer telegram-token-123'},
      );
    });

    test('the provider field can be assigned directly', () async {
      final api = KismApiService()
        ..token = 'telegram-token-123'
        ..firebaseTokenProvider = () async => 'firebase-id-token-xyz';

      expect(
        await api.buildFileHeaders(),
        {'Authorization': 'Bearer firebase-id-token-xyz'},
      );
    });
  });
}
