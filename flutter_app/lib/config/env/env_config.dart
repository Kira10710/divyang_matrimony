import 'package:flutter/foundation.dart' show kIsWeb;

import 'flavor.dart';

/// Environment configuration — per-flavor API URLs, keys, feature flags.
///
/// Initialized once in main.dart before runApp. All environment-specific
/// values are read from here, never hardcoded in feature code.
class EnvConfig {

  EnvConfig._({
    required this.flavor,
    required this.apiBaseUrl,
    required this.firebaseStorageBucket,
    required this.razorpayKeyId,
    required this.platformId,
  });
  static late EnvConfig _instance;

  final Flavor flavor;
  final String apiBaseUrl;
  final String firebaseStorageBucket;
  final String razorpayKeyId;
  final String platformId;

  static EnvConfig get instance => _instance;

  static void initialize(Flavor flavor) {
    switch (flavor) {
      case Flavor.dev:
        _instance = EnvConfig._(
          flavor: flavor,
          // 10.0.2.2 is the Android emulator's alias for the host; a browser
          // on the host itself needs plain localhost.
          apiBaseUrl: kIsWeb ? 'http://localhost:8000' : 'http://10.0.2.2:8000',
          firebaseStorageBucket: 'divyang-matrimony-dev.appspot.com',
          razorpayKeyId: const String.fromEnvironment(
            'RAZORPAY_KEY_ID',
            defaultValue: 'rzp_test_XXXXXXXXXXXXXX',
          ),
          platformId: 'divyang_matrimony',
        );
      case Flavor.staging:
        _instance = EnvConfig._(
          flavor: flavor,
          apiBaseUrl: const String.fromEnvironment(
            'API_BASE_URL',
            defaultValue: 'https://staging-api.divyangmatrimony.com',
          ),
          firebaseStorageBucket: 'divyang-matrimony-staging.appspot.com',
          razorpayKeyId: const String.fromEnvironment('RAZORPAY_KEY_ID'),
          platformId: 'divyang_matrimony',
        );
      case Flavor.prod:
        _instance = EnvConfig._(
          flavor: flavor,
          apiBaseUrl: const String.fromEnvironment(
            'API_BASE_URL',
            defaultValue: 'https://api.divyangmatrimony.com',
          ),
          firebaseStorageBucket: 'divyang-matrimony-prod.appspot.com',
          razorpayKeyId: const String.fromEnvironment('RAZORPAY_KEY_ID'),
          platformId: 'divyang_matrimony',
        );
    }
  }

  bool get isDev => flavor == Flavor.dev;
  bool get isProd => flavor == Flavor.prod;
}
