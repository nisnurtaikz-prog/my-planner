/// Правки Markdown-описания по кнопкам панели форматирования (wiki: tekstovyy-redaktor).
/// Чистые функции: текст + выделение [start, end) → новый текст + выделение.
typedef MdEdit = ({String text, int start, int end});

/// Обернуть выделение маркером (**, _, ~~, `, <u>…</u>); если уже обёрнуто — снять.
MdEdit mdWrap(String text, int start, int end, String open, [String? close]) {
  close ??= open;
  final before = text.substring(0, start), sel = text.substring(start, end), after = text.substring(end);
  // Курсор внутри «**жирн|**»: повторное нажатие выводит из форматирования, а не плодит маркеры.
  final innerSoFar = before.lastIndexOf(open);
  if (sel.isEmpty && after.startsWith(close) && innerSoFar >= 0 && innerSoFar + open.length < start) {
    return (text: text, start: end + close.length, end: end + close.length);
  }
  if (before.endsWith(open) && after.startsWith(close)) {
    return (
      text: before.substring(0, before.length - open.length) + sel + after.substring(close.length),
      start: start - open.length,
      end: end - open.length,
    );
  }
  if (sel.startsWith(open) && sel.endsWith(close) && sel.length >= open.length + close.length) {
    final inner = sel.substring(open.length, sel.length - close.length);
    return (text: before + inner + after, start: start, end: start + inner.length);
  }
  return (text: '$before$open$sel$close$after', start: start + open.length, end: end + open.length);
}

/// Границы строк, задетых выделением.
(int, int) _lines(String text, int start, int end) {
  final a = start == 0 ? 0 : text.lastIndexOf('\n', start - 1) + 1;
  final nl = text.indexOf('\n', end);
  return (a, nl < 0 ? text.length : nl);
}

final _blockPrefix = RegExp(r'^(\s*)(#{1,3} |> |- \[[ x]\] |- |\d+\. )');

/// Поставить или снять префикс строки (заголовок, цитата, списки). Другой блочный префикс заменяется.
/// В «1. » номер считается по строкам выделения.
MdEdit mdLinePrefix(String text, int start, int end, String prefix) {
  final (a, b) = _lines(text, start, end);
  final lines = text.substring(a, b).split('\n');
  final numbered = prefix == '1. ';
  final allHave = lines.every((l) {
    final m = _blockPrefix.firstMatch(l);
    return m != null && (numbered ? RegExp(r'^\d+\. $').hasMatch(m[2]!) : m[2] == prefix);
  });
  var n = 0;
  final out = [
    for (final l in lines)
      () {
        final m = _blockPrefix.firstMatch(l);
        final indent = m?[1] ?? RegExp(r'^\s*').firstMatch(l)![0]!;
        final body = m == null ? l.substring(indent.length) : l.substring(m[0]!.length);
        if (allHave) return indent + body;
        return indent + (numbered ? '${++n}. ' : prefix) + body;
      }(),
  ].join('\n');
  final delta = out.length - (b - a);
  final res = text.substring(0, a) + out + text.substring(b);
  // Курсор без выделения — в конец строки, чтобы сразу печатать.
  return start == end ? (text: res, start: b + delta, end: b + delta) : (text: res, start: a, end: b + delta);
}

/// Отступ: +2 пробела к строкам выделения или −2 (табуляция из wiki).
MdEdit mdIndent(String text, int start, int end, {required bool increase}) {
  final (a, b) = _lines(text, start, end);
  final lines = text.substring(a, b).split('\n');
  final lead = RegExp(r'^ {1,2}');
  final out = [for (final l in lines) increase ? '  $l' : l.replaceFirst(lead, '')].join('\n');
  final delta = out.length - (b - a);
  final firstRemoved = increase ? -2 : lines.first.length - lines.first.replaceFirst(lead, '').length;
  final s0 = (start - firstRemoved).clamp(a, a + out.length);
  return (text: text.substring(0, a) + out + text.substring(b), start: s0, end: (end + delta).clamp(s0, a + out.length));
}

/// Вставить блок (разделитель, блок кода) на отдельной строке.
MdEdit mdInsertBlock(String text, int start, int end, String block, {int cursorInBlock = -1}) {
  final before = text.substring(0, start), sel = text.substring(start, end), after = text.substring(end);
  final lead = before.isEmpty || before.endsWith('\n') ? '' : '\n';
  final trail = after.startsWith('\n') ? '' : '\n';
  final body = block.replaceFirst('{}', sel);
  final res = '$before$lead$body$trail$after';
  final at = cursorInBlock < 0 ? start + lead.length + body.length + trail.length : start + lead.length + cursorInBlock + sel.length;
  return (text: res, start: at, end: at);
}

/// Ссылка: выделенный текст становится подписью.
MdEdit mdLink(String text, int start, int end, String url) {
  final sel = text.substring(start, end);
  final label = sel.isEmpty ? url : sel;
  final link = '[$label]($url)';
  final at = start + link.length;
  return (text: text.substring(0, start) + link + text.substring(end), start: at, end: at);
}

/// Очистить форматирование в выделении (или в строке, если выделения нет).
MdEdit mdClear(String text, int start, int end) {
  var (a, b) = (start, end);
  if (a == b) (a, b) = _lines(text, start, end);
  var s = text.substring(a, b);
  s = s
      .split('\n')
      .map((l) => l.replaceFirst(_blockPrefix, ''))
      .join('\n')
      .replaceAllMapped(RegExp(r'\[([^\]]*)\]\([^)]*\)'), (m) => m[1]!)
      .replaceAll(RegExp(r'\*\*|~~|<u>|</u>|`'), '')
      .replaceAllMapped(RegExp(r'(^|\W)_([^_]+)_(?=\W|$)'), (m) => '${m[1]}${m[2]}');
  return (text: text.substring(0, a) + s + text.substring(b), start: a, end: a + s.length);
}
