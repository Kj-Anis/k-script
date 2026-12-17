/// One forwarded port as `gh codespace ports --json` reports it.
library;

class PortInfo {
  const PortInfo({
    required this.sourcePort,
    this.visibility = '',
    this.browseUrl = '',
    this.label = '',
  });

  final int sourcePort;
  final String visibility;
  final String browseUrl;
  final String label;

  bool get isPublic => visibility == 'public';

  static PortInfo? fromJson(Object? value) {
    if (value is! Map) {
      return null;
    }
    final port = value['sourcePort'];
    final number = port is num ? port.toInt() : int.tryParse('$port');
    if (number == null) {
      return null;
    }
    return PortInfo(
      sourcePort: number,
      visibility: (value['visibility'] ?? '').toString(),
      browseUrl: (value['browseUrl'] ?? '').toString(),
      label: (value['label'] ?? '').toString(),
    );
  }
}
