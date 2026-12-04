/// Compares app versions in the `x.y.z` form (numbers per part, so `1.10.0`
/// is above `1.9.0`). A build number (`+3`) or a suffix (`-beta`) is ignored.
abstract final class AppVersionCompare {
  /// `true` when [current] is lower than [minimum]. A [minimum] that cannot
  /// be read never blocks the app: the server still answers 426.
  static bool isBelow(String current, String? minimum) {
    if (minimum == null) return false;
    final have = _parts(current);
    final need = _parts(minimum);
    if (have == null || need == null) return false;
    for (var i = 0; i < 3; i++) {
      if (have[i] != need[i]) return have[i] < need[i];
    }
    return false;
  }

  static List<int>? _parts(String version) {
    final core = version.trim().split(RegExp('[+-]')).first;
    final parts = core.split('.');
    if (parts.isEmpty || parts.length > 3) return null;
    final numbers = <int>[];
    for (final p in parts) {
      final n = int.tryParse(p);
      if (n == null || n < 0) return null;
      numbers.add(n);
    }
    while (numbers.length < 3) {
      numbers.add(0);
    }
    return numbers;
  }
}
