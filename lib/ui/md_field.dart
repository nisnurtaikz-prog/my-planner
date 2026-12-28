import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../core/md_format.dart';
import 'tokens.dart';
import '../core/i18n.dart';

/// Поле описания: текст хранится как Markdown, разметка подсвечивается прямо при вводе
/// (символы разметки приглушены). Длина текста не меняется — меняются только стили.
class MarkdownController extends TextEditingController {
  MarkdownController({super.text});

  Color dim = Colors.grey, accent = Colors.blue;

  static final _inline = RegExp(r'(\*\*)(.+?)(\*\*)|(~~)(.+?)(~~)|(`)([^`]+)(`)|(<u>)(.+?)(</u>)|(\[)([^\]]+)(\]\([^)]*\))|(?<!\w)(_)([^_]+)(_)(?!\w)');

  void apply(MdEdit e) => value = TextEditingValue(text: e.text, selection: TextSelection(baseOffset: e.start, extentOffset: e.end));

  @override
  TextSpan buildTextSpan({required BuildContext context, TextStyle? style, required bool withComposing}) {
    final base = style ?? const TextStyle();
    final mark = base.copyWith(color: dim);
    final mono = base.copyWith(fontFamily: 'monospace', backgroundColor: dim.withValues(alpha: 0.15));
    final spans = <InlineSpan>[];
    var inCode = false;
    final lines = text.split('\n');
    for (var i = 0; i < lines.length; i++) {
      final l = lines[i];
      final nl = i < lines.length - 1 ? '\n' : '';
      if (l.trimLeft().startsWith('```')) {
        inCode = !inCode;
        spans.add(TextSpan(text: '$l$nl', style: mark));
        continue;
      }
      if (inCode) {
        spans.add(TextSpan(text: '$l$nl', style: mono));
        continue;
      }
      if (l.trim() == '---') {
        spans.add(TextSpan(text: '$l$nl', style: mark.copyWith(letterSpacing: 6)));
        continue;
      }
      final m = RegExp(r'^(\s*)(#{1,3} |> |- \[[ x]\] |- |\d+\. )').firstMatch(l);
      var ls = base;
      if (m != null) {
        final p = m[2]!;
        if (p.startsWith('#')) {
          ls = base.copyWith(fontWeight: FontWeight.w700, fontSize: (base.fontSize ?? 16) * (p == '# ' ? 1.5 : p == '## ' ? 1.3 : 1.15));
        } else if (p == '> ') {
          ls = base.copyWith(fontStyle: FontStyle.italic, color: dim);
        } else if (p == '- [x] ') {
          ls = base.copyWith(decoration: TextDecoration.lineThrough, color: dim);
        }
        spans.add(TextSpan(text: m[0], style: (p.startsWith('-') || p.endsWith('. ')) ? base.copyWith(color: accent) : mark.merge(ls).copyWith(color: dim)));
      }
      _inlineSpans(l.substring(m?[0]!.length ?? 0), ls, spans);
      if (nl.isNotEmpty) spans.add(TextSpan(text: nl, style: ls));
    }
    return TextSpan(style: base, children: spans);
  }

  void _inlineSpans(String s, TextStyle ls, List<InlineSpan> out) {
    final mark = ls.copyWith(color: dim, fontWeight: FontWeight.w400, fontStyle: FontStyle.normal);
    var pos = 0;
    for (final m in _inline.allMatches(s)) {
      if (m.start > pos) out.add(TextSpan(text: s.substring(pos, m.start), style: ls));
      // Группы по три: открывающий маркер, содержимое, закрывающий.
      final g = [for (var k = 1; k <= 18; k += 3) if (m[k] != null) k].first;
      final inner = switch (g) {
        1 => ls.copyWith(fontWeight: FontWeight.w700),
        4 => ls.copyWith(decoration: TextDecoration.lineThrough),
        7 => ls.copyWith(fontFamily: 'monospace', backgroundColor: dim.withValues(alpha: 0.15)),
        10 => ls.copyWith(decoration: TextDecoration.underline),
        13 => ls.copyWith(color: accent, decoration: TextDecoration.underline),
        _ => ls.copyWith(fontStyle: FontStyle.italic),
      };
      out
        ..add(TextSpan(text: m[g], style: mark))
        ..add(TextSpan(text: m[g + 1], style: inner))
        ..add(TextSpan(text: m[g + 2], style: mark));
      pos = m.end;
    }
    if (pos < s.length) out.add(TextSpan(text: s.substring(pos), style: ls));
  }
}

/// Панель форматирования (видна, пока редактируется описание).
class MdToolbar extends StatelessWidget {
  const MdToolbar(this.c, {super.key});
  final MarkdownController c;

  @override
  Widget build(BuildContext context) {
    int s() => c.selection.isValid ? c.selection.start : c.text.length;
    int e() => c.selection.isValid ? c.selection.end : c.text.length;
    Widget b(IconData icon, String tip, MdEdit Function(String t, int s, int e) f) =>
        IconButton(tooltip: tip, icon: Icon(icon, size: 22), onPressed: () => c.apply(f(c.text, s(), e())));
    return Material(
      color: context.pal.surfaceHigh,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(children: [
          b(LucideIcons.bold, tr('Жирный'), (t, s, e) => mdWrap(t, s, e, '**')),
          b(LucideIcons.italic, tr('Курсив'), (t, s, e) => mdWrap(t, s, e, '_')),
          b(LucideIcons.underline, tr('Подчёркнутый'), (t, s, e) => mdWrap(t, s, e, '<u>', '</u>')),
          b(LucideIcons.strikethrough, tr('Зачёркнутый'), (t, s, e) => mdWrap(t, s, e, '~~')),
          b(LucideIcons.code, tr('Моноширинный'), (t, s, e) => mdWrap(t, s, e, '`')),
          b(LucideIcons.squareCode, tr('Блок кода'), (t, s, e) => mdInsertBlock(t, s, e, '```\n{}\n```', cursorInBlock: 4)),
          b(LucideIcons.heading1, tr('Заголовок 1'), (t, s, e) => mdLinePrefix(t, s, e, '# ')),
          b(LucideIcons.heading2, tr('Заголовок 2'), (t, s, e) => mdLinePrefix(t, s, e, '## ')),
          b(LucideIcons.heading3, tr('Заголовок 3'), (t, s, e) => mdLinePrefix(t, s, e, '### ')),
          b(LucideIcons.textQuote, tr('Цитата'), (t, s, e) => mdLinePrefix(t, s, e, '> ')),
          b(LucideIcons.list, tr('Маркированный список'), (t, s, e) => mdLinePrefix(t, s, e, '- ')),
          b(LucideIcons.listOrdered, tr('Нумерованный список'), (t, s, e) => mdLinePrefix(t, s, e, '1. ')),
          b(LucideIcons.listTodo, tr('Чек-лист'), (t, s, e) => mdLinePrefix(t, s, e, '- [ ] ')),
          b(LucideIcons.minus, tr('Разделитель'), (t, s, e) => mdInsertBlock(t, e, e, '---')),
          b(LucideIcons.indentIncrease, tr('Увеличить отступ'), (t, s, e) => mdIndent(t, s, e, increase: true)),
          b(LucideIcons.indentDecrease, tr('Уменьшить отступ'), (t, s, e) => mdIndent(t, s, e, increase: false)),
          IconButton(
            tooltip: tr('Ссылка'),
            icon: const Icon(LucideIcons.link, size: 22),
            onPressed: () async {
              final (st, en) = (s(), e());
              final url = await _askUrl(context);
              if (url != null && url.trim().isNotEmpty) c.apply(mdLink(c.text, st, en, url.trim()));
            },
          ),
          b(LucideIcons.removeFormatting, tr('Очистить форматирование'), mdClear),
        ]),
      ),
    );
  }
}

Future<String?> _askUrl(BuildContext context) {
  final ctl = TextEditingController(text: 'https://');
  return showDialog<String>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(tr('Ссылка')),
      content: TextField(controller: ctl, autofocus: true, keyboardType: TextInputType.url, onSubmitted: (v) => Navigator.pop(c, v)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: Text(tr('Отменить'))),
        TextButton(onPressed: () => Navigator.pop(c, ctl.text), child: Text(tr('Добавить'))),
      ],
    ),
  );
}
