import 'package:flutter/foundation.dart';

/// Application configuration for environment, networking, and API URLs.
///
/// Configure values at build time using a single JSON config file for both
/// development and production release builds:
/// `--dart-define-from-file=config.json`
///
/// Optional direct override:
/// `--dart-define=API_BASE_URL="http://127.0.0.1:8000/api/v1"`
class AppConfig {
  AppConfig._();

  static const String _explicitApiBaseUrl = String.fromEnvironment('API_BASE_URL');

  static const String _developmentUrl = String.fromEnvironment(
    'API_BASE_URL_DEVELOPMENT',
    defaultValue: 'http://127.0.0.1:8000/api/v1',
  );

  static const String _productionUrl = String.fromEnvironment(
    'API_BASE_URL_PRODUCTION',
    defaultValue: 'https://pharmacy.bdlocalshop.com/api/v1',
  );

  /// Active API base URL pointing to the Laravel backend API v1.
  /// Uses [_productionUrl] in release builds (`kReleaseMode`) and [_developmentUrl] otherwise,
  /// unless explicitly overridden via `API_BASE_URL`.
  static const String apiBaseUrl = _explicitApiBaseUrl != ''
      ? _explicitApiBaseUrl
      : (kReleaseMode ? _productionUrl : _developmentUrl);

  static const String _explicitEnv = String.fromEnvironment('APP_ENV');

  /// Application environment ('development', 'staging', 'production').
  /// Automatically resolves to 'production' in release builds (`kReleaseMode`)
  /// and 'development' otherwise, unless explicitly overridden via `APP_ENV`.
  static const String environment = _explicitEnv != ''
      ? _explicitEnv
      : (kReleaseMode ? 'production' : 'development');

  /// Network timeout for API requests in seconds.
  static const int apiTimeoutSeconds = int.fromEnvironment(
    'API_TIMEOUT_SECONDS',
    defaultValue: 15,
  );

  /// Helper to determine if running in development mode.
  static bool get isDevelopment => environment == 'development';

  /// Helper to determine if running in production mode.
  static bool get isProduction => environment == 'production';

  /// Returns full URL for a given relative API route.
  static String buildUrl(String endpoint) {
    final cleanBase = apiBaseUrl.endsWith('/')
        ? apiBaseUrl.substring(0, apiBaseUrl.length - 1)
        : apiBaseUrl;
    final cleanEndpoint = endpoint.startsWith('/') ? endpoint : '/$endpoint';
    return '$cleanBase$cleanEndpoint';
  }
}

