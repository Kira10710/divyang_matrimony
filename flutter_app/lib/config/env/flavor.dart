/// Build flavor enum — determines which backend, Firebase project,
/// and feature flags are active.
///
/// Set via:
/// - --dart-define=FLAVOR=dev   (or prod, staging)
/// - Explicit entry point: main_dev.dart / main_prod.dart
enum Flavor {
  dev,
  staging,
  prod;

  static Flavor fromString(String value) {
    return Flavor.values.firstWhere(
      (f) => f.name == value.toLowerCase(),
      orElse: () => Flavor.dev,
    );
  }
}
