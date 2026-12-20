import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nai_launcher/core/network/nai_api_endpoint.dart';
import 'package:nai_launcher/core/network/nai_api_endpoint_service.dart';
import 'package:nai_launcher/core/network/network_client_factory.dart';
import 'package:nai_launcher/core/network/network_client_provider.dart';
import 'package:nai_launcher/core/storage/secure_storage_service.dart';
import 'package:nai_launcher/data/services/auth_provider.dart';
import 'package:nai_launcher/presentation/providers/third_party_wallet_balance_provider.dart';

import '../../helpers/chatgpt_codex_fakes.dart'
    show RoutedHttpAdapter, jsonBody;

void main() {
  test(
    'uses the wallet balance and sends the key only to the usage route',
    () async {
      final adapter = RoutedHttpAdapter({
        '/gateway/api/usage/token/': (_) => jsonBody({
          'code': true,
          'data': {
            'total_available': -370000,
            'unlimited_quota': true,
            'user_quota': {'total_available': 135000},
          },
        }),
        '/gateway/api/status': (_) => jsonBody({
          'success': true,
          'data': {'quota_per_unit': 500000, 'quota_display_type': 'USD'},
        }),
      });
      final container = _container(adapter);
      addTearDown(container.dispose);

      expect(
        await container.read(thirdPartyWalletBalanceProvider.future),
        '0.27',
      );
      expect(
        adapter.requests.map((request) => request.path),
        unorderedEquals(['/gateway/api/usage/token/', '/gateway/api/status']),
      );
      for (final request in adapter.requests) {
        expect(request.options.uri.host, 'example.test');
        expect(request.options.followRedirects, isFalse);
        expect(
          request.options.headers['Authorization'],
          request.path.endsWith('/token/') ? 'Bearer test-key' : isNull,
        );
      }
    },
  );

  test(
    'a missing wallet or a rejected request leaves the balance unavailable',
    () async {
      var denyUsage = false;
      final adapter = RoutedHttpAdapter({
        '/gateway/api/usage/token/': (_) => denyUsage
            ? jsonBody({'code': false}, status: 401)
            : jsonBody({
                'code': true,
                'data': {'total_available': 135000},
              }),
        '/gateway/api/status': (_) => jsonBody({
          'success': true,
          'data': {'quota_per_unit': 500000, 'quota_display_type': 'USD'},
        }),
      });
      final container = _container(adapter);
      addTearDown(container.dispose);
      expect(
        await container.read(thirdPartyWalletBalanceProvider.future),
        isNull,
      );
      denyUsage = true;
      expect(
        await container.refresh(thirdPartyWalletBalanceProvider.future),
        isNull,
      );
      expect(container.read(authNotifierProvider).isAuthenticated, isTrue);
    },
  );

  test('official NovelAI sessions do not probe a wallet route', () async {
    final adapter = RoutedHttpAdapter({});
    final container = _container(
      adapter,
      endpoint: NaiApiEndpointConfig.official,
    );
    addTearDown(container.dispose);
    expect(
      await container.read(thirdPartyWalletBalanceProvider.future),
      isNull,
    );
    expect(adapter.requests, isEmpty);
  });
}

ProviderContainer _container(
  RoutedHttpAdapter adapter, {
  NaiApiEndpointConfig endpoint = const NaiApiEndpointConfig(
    mainBaseUrl: 'https://example.test/gateway/v1',
    imageBaseUrl: 'https://example.test/gateway/v1',
  ),
}) => ProviderContainer(
  overrides: [
    authNotifierProvider.overrideWith(_AuthenticatedSession.new),
    naiApiEndpointServiceProvider.overrideWithValue(
      NaiApiEndpointService()..setCurrent(endpoint),
    ),
    secureStorageServiceProvider.overrideWithValue(_SecureStorage()),
    networkClientFactoryProvider.overrideWithValue(_GatewayNetwork(adapter)),
  ],
);

class _AuthenticatedSession extends AuthNotifier {
  @override
  AuthState build() => const AuthState(status: AuthStatus.authenticated);
}

class _SecureStorage extends SecureStorageService {
  @override
  Future<String?> getAccessToken() async => 'test-key';
}

class _GatewayNetwork extends NetworkClientFactory {
  _GatewayNetwork(this.adapter);

  final RoutedHttpAdapter adapter;

  @override
  Dio createDio([BaseOptions? options]) =>
      Dio(options)..httpClientAdapter = adapter;
}
