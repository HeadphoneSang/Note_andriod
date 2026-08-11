import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';

/// 表格尺寸选择器 — 拖动选择行列数
class TableSizePicker extends StatefulWidget {
  final EditorState editorState;

  const TableSizePicker({required this.editorState});

  @override
  State<TableSizePicker> createState() => _TableSizePickerState();
}

class _TableSizePickerState extends State<TableSizePicker> {
  int _rows = 1;
  int _cols = 1;
  static const int _maxRows = 8;
  static const int _maxCols = 8;
  static const double _spacing = 3.0;

  void _insertTable() {
    final selection = widget.editorState.selection;
    if (selection == null) return;

    // 计算每列宽度：屏幕宽度 ÷ 列数，留出边框间距。
    // 编辑区有左右 8px padding，表格内部还有左留白 10px，留出余量避免横向溢出。
    final screenWidth = MediaQuery.of(context).size.width;
    final borderWidth = 1.0;
    final availableWidth = screenWidth - 32;
    final colWidth = ((availableWidth - borderWidth * (_cols + 1)) / _cols)
        .clamp(40.0, 200.0);

    // TableNode.fromList 的第一维是「列」：每列一个 List，包含整列 _rows 个单元格。
    // 之前把按「行」组织的 rows 传进去，导致行列转置——选 3 行 2 列却生成 3 列，
    // 列宽还按 _cols 算，表格总宽就远超屏幕了。
    final cols = List.generate(_cols, (_) => List.filled(_rows, ''));
    final table = TableNode.fromList<String>(cols);

    // 设置列宽，让表格适配屏幕宽度
    table.node.attributes[TableBlockKeys.colDefaultWidth] = colWidth;
    table.node.attributes[TableBlockKeys.colMinimumWidth] = 40.0;
    table.node.attributes[TableBlockKeys.borderWidth] = borderWidth;
    for (final cell in table.node.children) {
      cell.attributes[TableCellBlockKeys.width] = colWidth;
    }

    final transaction = widget.editorState.transaction;
    transaction.insertNode(selection.start.path.next, table.node);
    widget.editorState.apply(transaction);
  }

  @override
  Widget build(BuildContext context) {
    final style = MobileToolbarTheme.of(context);
    const spacing = _spacing;

    return Padding(
      padding: EdgeInsets.all(style.buttonSpacing),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 网格
          LayoutBuilder(
            builder: (context, constraints) {
              // 根据网格实际宽度计算每个格子的边长（含间距），
              // 保证拖拽选中的行列数与视觉一致。
              final cellSize =
                  (constraints.maxWidth - spacing * (_maxCols - 1)) /
                      _maxCols;
              return GestureDetector(
                onPanStart: (d) => _updateSize(d.localPosition, cellSize),
                onPanUpdate: (d) => _updateSize(d.localPosition, cellSize),
                onPanEnd: (_) => _insertTable(),
                child: GridView.count(
                  crossAxisCount: _maxCols,
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  mainAxisSpacing: spacing,
                  crossAxisSpacing: spacing,
                  childAspectRatio: 1,
                  children: List.generate(_maxRows * _maxCols, (i) {
                    final row = i ~/ _maxCols;
                    final col = i % _maxCols;
                    final selected = row < _rows && col < _cols;

                    return Container(
                      decoration: BoxDecoration(
                        color: selected
                            ? style.primaryColor.withValues(alpha: 0.3)
                            : style.itemOutlineColor,
                        borderRadius: BorderRadius.circular(3),
                        border: selected
                            ? Border.all(color: style.primaryColor, width: 1.5)
                            : null,
                      ),
                    );
                  }),
                ),
              );
            },
          ),
          const SizedBox(height: 8),
          Text(
            '$_rows × $_cols',
            style: TextStyle(
              fontSize: 14,
              color: style.foregroundColor,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            height: style.buttonHeight,
            child: ElevatedButton(
              onPressed: _insertTable,
              style: ElevatedButton.styleFrom(
                backgroundColor: style.primaryColor,
                foregroundColor: style.onPrimaryColor,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(style.borderRadius),
                ),
              ),
              child: const Text(
                '插入表格',
                style: TextStyle(fontSize: 14),
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _updateSize(Offset localPos, double cellSize) {
    final col = (localPos.dx / (cellSize + _spacing))
        .floor()
        .clamp(0, _maxCols - 1);
    final row = (localPos.dy / (cellSize + _spacing))
        .floor()
        .clamp(0, _maxRows - 1);
    setState(() {
      _rows = row + 1;
      _cols = col + 1;
    });
  }
}