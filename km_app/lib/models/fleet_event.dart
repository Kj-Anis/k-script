/// One row change pushed by Appwrite Realtime.
///
/// The server frame looks like this:
/// ```
/// {"type":"event","data":{
///   "events":["databases.git_token.tables.github_accounts.rows.mapi1.update"],
///   "channels":["tablesdb.git_token.tables.github_accounts.rows"],
///   "timestamp":"2026-12-18T05:10:00.000+00:00",
///   "payload":{"$id":"mapi1","login":"mapi1", ... }}}
/// ```
/// [fromFrame] turns that into a [FleetEvent]; every other frame (the
/// `connected` greeting, the `response` to a subscribe, errors) is ignored.
library;

import 'dart:convert';

import 'fleet_row.dart';
import 'fleet_snapshot.dart';

enum FleetEventKind {
  created('added'),
  updated('changed'),
  deleted('removed');

  const FleetEventKind(this.label);

  final String label;
}

class FleetEvent {
  const FleetEvent({required this.kind, required this.id, this.row});

  final FleetEventKind kind;

  /// The Appwrite `$id` of the row that changed.
  final String id;

  /// The row as stored after the change; null for a delete.
  final FleetRow? row;

  /// Parse one Realtime frame; null when the frame is not a row event.
  static FleetEvent? fromFrame(Object? frame) {
    if (frame is! String || frame.trim().isEmpty) {
      return null;
    }
    Object? decoded;
    try {
      decoded = jsonDecode(frame);
    } on FormatException {
      return null;
    }
    if (decoded is! Map) {
      return null;
    }
    if ((decoded['type'] ?? '').toString() != 'event') {
      return null;
    }
    final data = decoded['data'];
    if (data is! Map) {
      return null;
    }
    final kind = _kindOf(data['events']);
    if (kind == null) {
      return null;
    }
    final payload = data['payload'];
    final json = payload is Map
        ? Map<String, dynamic>.from(payload)
        : const <String, dynamic>{};
    if (json.isEmpty) {
      return null;
    }
    final row = FleetRow.fromJson(json);
    if (row.id.isEmpty) {
      return null;
    }
    return FleetEvent(
      kind: kind,
      id: row.id,
      row: kind == FleetEventKind.deleted ? null : row,
    );
  }

  /// Apply this change to a snapshot, returning the same instance when nothing
  /// about the table changed (a heartbeat re-writing identical values).
  FleetSnapshot applyTo(FleetSnapshot snapshot) {
    if (kind == FleetEventKind.deleted) {
      return _without(snapshot);
    }

    final row = this.row;
    if (row == null) {
      return snapshot;
    }
    if (!row.hasToken) {
      // A row without a token is not an account; the fetches skip those, so a
      // live update must not slip one in.
      return kind == FleetEventKind.created ? snapshot : _without(snapshot);
    }

    final index = snapshot.rows.indexWhere((item) => item.id == id);
    if (index < 0) {
      final rows = [...snapshot.rows, row];
      return FleetSnapshot(
        rows: rows,
        total: snapshot.total == 0
            ? rows.length
            : (kind == FleetEventKind.created
                  ? snapshot.total + 1
                  : snapshot.total),
        warnings: snapshot.warnings,
        error: snapshot.error,
      );
    }
    if (snapshot.rows[index].sameAs(row)) {
      return snapshot;
    }
    final rows = [...snapshot.rows]..[index] = row;
    return FleetSnapshot(
      rows: rows,
      total: snapshot.total,
      warnings: snapshot.warnings,
      error: snapshot.error,
    );
  }

  /// The snapshot without [id]: used for a delete, and for a row that lost its
  /// token (no longer an account).
  FleetSnapshot _without(FleetSnapshot snapshot) {
    final rows = [
      for (final row in snapshot.rows)
        if (row.id != id) row,
    ];
    if (rows.length == snapshot.rows.length) {
      // The row was never on screen. Only a row the fetch skipped (no token,
      // so `total` is larger than `rows`) can explain that; anything else is a
      // delete for something we never had.
      if (snapshot.total <= snapshot.rows.length) {
        return snapshot;
      }
    }
    return FleetSnapshot(
      rows: rows,
      total: snapshot.total > 0 ? snapshot.total - 1 : rows.length,
      warnings: snapshot.warnings,
      error: snapshot.error,
    );
  }

  static FleetEventKind? _kindOf(Object? events) {
    if (events is! List) {
      return null;
    }
    for (final item in events) {
      final text = item?.toString() ?? '';
      if (text.isEmpty) {
        continue;
      }
      final action = text.split('.').last.toLowerCase();
      if (action == 'create' || action == 'created') {
        return FleetEventKind.created;
      }
      if (action == 'update' || action == 'updated') {
        return FleetEventKind.updated;
      }
      if (action == 'delete' || action == 'deleted') {
        return FleetEventKind.deleted;
      }
    }
    return null;
  }
}
