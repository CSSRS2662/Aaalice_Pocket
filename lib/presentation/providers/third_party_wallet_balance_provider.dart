import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/network/nai_api_endpoint.dart';
import '../../core/network/nai_api_endpoint_service.dart';
import '../../core/network/network_client_provider.dart';
import '../../core/storage/secure_storage_service.dart';
import '../../data/services/auth_provider.dart';

final thirdPartyWalletEndpointProvider = Provider<NaiApiEndpointConfig?>((ref) {
  final auth = ref.watch(authNotifierProvider);
  final endpoint = ref.watch(naiApiEndpointServiceProvider).current;
  return auth.isAuthenticated && endpoint.isThirdParty ? endpoint : null;
});

final thirdPartyWalletBalanceProvider = FutureProvider<String?>((ref) async {
  final endpoint = ref.watch(thirdPartyWalletEndpointProvider);
  if (endpoint == null) return null;

  // Switching keys at the same endpoint must also reload the balance.
  ref.watch(authNotifierProvider);
  final storage = ref.watch(secureStorageServiceProvider);
  final cancelToken = CancelToken();
  const timeout = Duration(seconds: 6);
  final dio = ref
      .watch(networkClientFactoryProvider)
      .createDio(
        BaseOptions(
          connectTimeout: timeout,
          receiveTimeout: timeout,
          followRedirects: false,
        ),
      );
  ref.onDispose(() {
    cancelToken.cancel();
    dio.close(force: true);
  });

  final token = await storage.getAccessToken();
  if (token == null || token.isEmpty || cancelToken.isCancelled) return null;
  final base = Uri.parse(endpoint.mainBaseUrl);
  final rootPath = base.path.replaceFirst(RegExp(r'/v1/?$'), '');
  try {
    final responses = await Future.wait([
      dio.getUri<Object?>(
        base.replace(path: '$rootPath/api/usage/token/'),
        options: Options(headers: {'Authorization': 'Bearer $token'}),
        cancelToken: cancelToken,
      ),
      dio.getUri<Object?>(
        base.replace(path: '$rootPath/api/status'),
        cancelToken: cancelToken,
      ),
    ]);
    return _formatWalletBalance(responses.first.data, responses.last.data);
  } on DioException {
    return null;
  }
});

String? _formatWalletBalance(Object? usage, Object? status) {
  if ((usage, status) case (
    {
      'code': true,
      'data': {'user_quota': {'total_available': final num quota}},
    },
    {'success': true, 'data': final Map<Object?, Object?> config},
  )) {
    final quotaPerUnit = config['quota_per_unit'];
    if (quotaPerUnit is! num || quotaPerUnit <= 0) return null;
    final displayType = config['quota_display_type'];
    final usd = quota / quotaPerUnit;
    final cnyRate = config['usd_exchange_rate'];
    final customRate = config['custom_currency_exchange_rate'];
    final amount = switch (displayType) {
      'USD' => usd,
      'TOKENS' => quota,
      'CNY' when cnyRate is num && cnyRate > 0 => usd * cnyRate,
      'CUSTOM' when customRate is num && customRate > 0 => usd * customRate,
      _ => null,
    };
    if (amount == null || !amount.isFinite) return null;
    return amount.toStringAsFixed(displayType == 'TOKENS' ? 0 : 2);
  }
  return null;
}
