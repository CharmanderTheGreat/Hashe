import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart';
import '../../data/database.dart';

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
    final total = data.checkCount;
    final done = data.doneCount;
    final lines =
        data.items.where((i) => i.content.trim().isNotEmpty).toList();
    final preview = lines.take(4).toList();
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
                final ticked = item.isCheck && item.isDone;
                final text = item.isCheck
                    ? '${item.isDone ? '[x]' : '[ ]'} ${item.content}'
                    : item.content;
                return Padding(
                  padding: const EdgeInsets.only(bottom: 2),
                  child: Text(
                    text,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      color: ticked ? Palette.dim : Palette.text,
                      decoration: ticked ? TextDecoration.lineThrough : null,
                    ),
                  ),
                );
              }),
              if (lines.length > 4)
                Text(
                  '+${lines.length - 4} more',
                  style: const TextStyle(fontSize: 12, color: Palette.dim),
                ),
              if (total > 0) ...[
                const SizedBox(height: 8),
                Row(
                  children: [
                    _BlockBar(total: total, done: done),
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

/// One block per task, fixed total width. Done = solid, pending = the same
/// dotted texture as the old ░ bar. The texture is drawn on a fixed pixel grid,
/// so it looks identical no matter how many tasks there are.
class _BlockBar extends StatelessWidget {
  const _BlockBar({required this.total, required this.done});

  final int total;
  final int done;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 72,
      height: 14,
      child: CustomPaint(painter: _BarPainter(total, done)),
    );
  }
}

class _BarPainter extends CustomPainter {
  _BarPainter(this.total, this.done);

  final int total;
  final int done;

  @override
  void paint(Canvas canvas, Size size) {
    if (total <= 0) return;
    final solid = Paint()..color = Palette.green;
    final dot = Paint()..color = Palette.green.withValues(alpha: 0.55);
    final w = size.width / total;
    for (var i = 0; i < total; i++) {
      final rect = Rect.fromLTWH(i * w, 0, w, size.height);
      if (i < done) {
        canvas.drawRect(rect, solid);
        continue;
      }
      canvas.save();
      canvas.clipRect(rect);
      for (var y = 0; y < size.height; y += 2) {
        final off = (y ~/ 2).isEven ? 0.0 : 1.0;
        for (var x = off; x < size.width; x += 2) {
          canvas.drawRect(Rect.fromLTWH(x, y.toDouble(), 1, 1), dot);
        }
      }
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_BarPainter o) => o.total != total || o.done != done;
}
