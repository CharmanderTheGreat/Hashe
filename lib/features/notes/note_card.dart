import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart';
import '../../data/database.dart';
import '../../data/list_style.dart';

class NoteCard extends StatelessWidget {
  const NoteCard({
    super.key,
    required this.data,
    required this.onTap,
    this.onLongPress,
    this.selected = false,
    this.selectionMode = false,
  });

  final NoteWithItems data;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final bool selected;
  final bool selectionMode;

  @override
  Widget build(BuildContext context) {
    final note = data.note;
    final style = note.listStyle;
    final tracks = ListStyle.tracksDone(style);
    final total = data.items.length;
    final done = data.doneCount;
    final preview = data.items.take(4).toList();
    const color = Palette.green;
    final showTopRow = note.isPinned || selectionMode;

    return Material(
      color: selected ? Palette.green.withValues(alpha: 0.12) : Palette.surface,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        side: BorderSide(
          color: selected ? Palette.green : Palette.border,
          width: selected ? 2 : 1,
        ),
        borderRadius: BorderRadius.circular(6),
      ),
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (showTopRow) ...[
                Row(
                  children: [
                    if (selectionMode)
                      Icon(
                        selected
                            ? Icons.check_circle
                            : Icons.radio_button_unchecked,
                        size: 16,
                        color: selected ? Palette.green : Palette.dim,
                      ),
                    const Spacer(),
                    if (note.isPinned)
                      const Icon(Icons.push_pin, size: 14, color: Palette.dim),
                  ],
                ),
                const SizedBox(height: 6),
              ],
              Text(
                note.title.isEmpty ? 'untitled' : note.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                  color: note.title.isEmpty ? Palette.dim : Palette.text,
                ),
              ),
              if (preview.isNotEmpty) const SizedBox(height: 8),
              ...preview.map((item) {
                final marker = ListStyle.marker(style, item.isDone);
                return Padding(
                  padding: const EdgeInsets.only(bottom: 2),
                  child: Text(
                    '$marker ${item.content}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      color: tracks && item.isDone
                          ? Palette.dim
                          : Palette.text,
                    ),
                  ),
                );
              }),
              if (total > 4)
                Text(
                  '+${total - 4} more',
                  style: const TextStyle(fontSize: 12, color: Palette.dim),
                ),
              if (tracks && total > 0) ...[
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: _BlockBar(total: total, done: done, color: color),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '$done/$total',
                      style: const TextStyle(fontSize: 12, color: color),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Block-style progress bar (solid = done, stippled = pending), like the
/// old █░ text bar, but with one block per task and a fixed total width.
class _BlockBar extends StatelessWidget {
  const _BlockBar({
    required this.total,
    required this.done,
    required this.color,
  });

  final int total;
  final int done;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 12,
      width: double.infinity,
      child: CustomPaint(
        painter: _BlockBarPainter(total: total, done: done, color: color),
      ),
    );
  }
}

class _BlockBarPainter extends CustomPainter {
  _BlockBarPainter({
    required this.total,
    required this.done,
    required this.color,
  });

  final int total;
  final int done;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (total <= 0) return;

    var gap = 1.0;
    var segW = (size.width - gap * (total - 1)) / total;
    if (segW < 1.5) {
      gap = 0;
      segW = size.width / total;
    }

    final fill = Paint()..color = color;
    final shade = Paint()..color = color.withValues(alpha: 0.18);
    final dot = Paint()..color = color.withValues(alpha: 0.55);

    for (var i = 0; i < total; i++) {
      final left = i * (segW + gap);
      final rect = Rect.fromLTWH(left, 0, segW, size.height);
      if (i < done) {
        canvas.drawRect(rect, fill);
      } else {
        canvas.drawRect(rect, shade);
        if (segW >= 4) {
          canvas.save();
          canvas.clipRect(rect);
          for (var y = 1.5; y < size.height; y += 3) {
            for (var x = left + 1.5; x < left + segW; x += 3) {
              canvas.drawCircle(Offset(x, y), 0.6, dot);
            }
          }
          canvas.restore();
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant _BlockBarPainter old) =>
      old.total != total || old.done != done || old.color != color;
}
