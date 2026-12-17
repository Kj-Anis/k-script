/// Where a run is right now, for the dashboard header.
library;

class RunProgress {
  const RunProgress({
    this.total = 0,
    this.done = 0,
    this.ok = 0,
    this.failed = 0,
    this.quota = 0,
    this.phase = '',
    this.startedAt,
    this.finishedAt,
  });

  final int total;
  final int done;
  final int ok;
  final int failed;
  final int quota;

  /// `deploying`, `waiting for the round`, `round`
  final String phase;
  final DateTime? startedAt;
  final DateTime? finishedAt;

  bool get isActive => startedAt != null && finishedAt == null;

  bool get isIdle => startedAt == null;

  double get fraction => total == 0 ? 0 : (done / total).clamp(0.0, 1.0);

  /// `[3/12]`
  String get label => '[$done/$total]';

  int get remaining => (total - done).clamp(0, total);

  RunProgress copyWith({
    int? total,
    int? done,
    int? ok,
    int? failed,
    int? quota,
    String? phase,
    DateTime? startedAt,
    DateTime? finishedAt,
  }) {
    return RunProgress(
      total: total ?? this.total,
      done: done ?? this.done,
      ok: ok ?? this.ok,
      failed: failed ?? this.failed,
      quota: quota ?? this.quota,
      phase: phase ?? this.phase,
      startedAt: startedAt ?? this.startedAt,
      finishedAt: finishedAt ?? this.finishedAt,
    );
  }
}
