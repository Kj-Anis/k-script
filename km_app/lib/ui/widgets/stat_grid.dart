/// Lays metric tiles out in equal-width columns that follow the window width.
/// Four across on a wide window, fewer when the space gets tight, so the last
/// tile never wraps alone below three others. Tiles in one row share a height.
library;

import 'package:flutter/material.dart';

class StatGrid extends StatelessWidget {
  const StatGrid({
    super.key,
    required this.children,
    this.minTileWidth = 200,
    this.spacing = 12,
  });

  final List<Widget> children;
  final double minTileWidth;
  final double spacing;

  @override
  Widget build(BuildContext context) {
    if (children.isEmpty) {
      return const SizedBox.shrink();
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        var columns = ((width + spacing) / (minTileWidth + spacing)).floor();
        columns = columns.clamp(1, children.length);
        final rows = <Widget>[];
        for (var start = 0; start < children.length; start += columns) {
          if (rows.isNotEmpty) {
            rows.add(SizedBox(height: spacing));
          }
          rows.add(
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var slot = 0; slot < columns; slot++) ...[
                    if (slot > 0) SizedBox(width: spacing),
                    Expanded(
                      child: start + slot < children.length
                          ? children[start + slot]
                          : const SizedBox.shrink(),
                    ),
                  ],
                ],
              ),
            ),
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: rows,
        );
      },
    );
  }
}
