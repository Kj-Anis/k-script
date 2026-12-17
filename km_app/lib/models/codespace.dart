/// A GitHub codespace, wrapping the REST payload.
library;

import 'codespace_state.dart';

class Codespace {
  Codespace(this.raw);

  factory Codespace.fromJson(Map<String, dynamic> json) =>
      Codespace(Map<String, dynamic>.from(json));

  /// The payload exactly as GitHub returned it; unknown fields are preserved.
  final Map<String, dynamic> raw;

  String get name => (raw['name'] ?? '').toString();

  CodespaceState get state => CodespaceState.parse(raw['state']);

  String get repo {
    final repository = raw['repository'];
    if (repository is Map) {
      final full = repository['full_name'] ?? repository['name'];
      return (full ?? '').toString();
    }
    return '';
  }

  String? get webUrl {
    final value = raw['web_url'];
    return value is String && value.isNotEmpty ? value : null;
  }

  int? get idleTimeoutMinutes {
    final value = raw['idle_timeout_minutes'];
    return value is num ? value.toInt() : null;
  }

  String? get lastUsedAt {
    final value = raw['last_used_at'] ?? raw['created_at'];
    return value?.toString();
  }

  void setIdleTimeout(int minutes) => raw['idle_timeout_minutes'] = minutes;

  Map<String, dynamic> toJson() => Map<String, dynamic>.from(raw);

  @override
  String toString() => 'Codespace($name, ${state.raw})';
}
