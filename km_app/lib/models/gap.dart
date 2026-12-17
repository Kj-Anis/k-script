/// The random pause between two parallel starts (`--parallel-gap 30-60`).
library;

import 'dart:math';

class Gap {
  const Gap(this.low, this.high)
      : assert(low >= 0, 'gap cannot be negative'),
        assert(high >= low, 'high must not be below low');

  final double low;
  final double high;

  static const Gap zero = Gap(0, 0);
  static const Gap defaultParallel = Gap(30, 60);

  /// `SECONDS` or `MIN-MAX`; throws [FormatException] on anything else.
  static Gap parse(String text) {
    final match = RegExp(r'^\s*(\d+(?:\.\d+)?)\s*(?:[-:,]\s*(\d+(?:\.\d+)?)\s*)?$')
        .firstMatch(text);
    if (match == null) {
      throw const FormatException('expected SECONDS or MIN-MAX seconds, e.g. 30-60');
    }
    final low = double.parse(match.group(1)!);
    final high = match.group(2) == null ? low : double.parse(match.group(2)!);
    if (low < 0 || high < low) {
      throw const FormatException('the range must satisfy 0 <= low <= high');
    }
    return Gap(low, high);
  }

  /// A random value in `[low, high]`.
  double pick(Random random) {
    if (high <= low) {
      return low;
    }
    return low + random.nextDouble() * (high - low);
  }

  String get label =>
      low == high ? _short(low) : '${_short(low)}-${_short(high)}';

  static String _short(double value) {
    if (value == value.roundToDouble()) {
      return '${value.toStringAsFixed(0)}s';
    }
    return '${value.toStringAsFixed(1)}s';
  }

  String toJson() => low == high ? '$low' : '$low-$high';

  static Gap fromJson(Object? value) {
    if (value is String) {
      try {
        return Gap.parse(value);
      } on FormatException {
        return defaultParallel;
      }
    }
    if (value is num) {
      return Gap(value.toDouble(), value.toDouble());
    }
    return defaultParallel;
  }

  Gap copyWith({double? low, double? high}) => Gap(low ?? this.low, high ?? this.high);
}
