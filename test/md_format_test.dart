import 'package:flutter_test/flutter_test.dart';
import 'package:my_planner/core/md_format.dart';

void main() {
  test('обернуть и снять обёртку', () {
    final w = mdWrap('купить хлеб', 7, 11, '**');
    expect(w, (text: 'купить **хлеб**', start: 9, end: 13));
    expect(mdWrap(w.text, w.start, w.end, '**'), (text: 'купить хлеб', start: 7, end: 11));
    expect(mdWrap('a', 0, 1, '<u>', '</u>').text, '<u>a</u>');
    // пустое выделение — маркеры вокруг курсора, курсор внутри
    expect(mdWrap('ab', 1, 1, '`'), (text: 'a``b', start: 2, end: 2));
    // курсор в конце набранного жирного — повторное нажатие выводит за маркер
    expect(mdWrap('**big**', 5, 5, '**'), (text: '**big**', start: 7, end: 7));
    // сразу после первого нажатия (пусто внутри) — снимает пустые маркеры
    expect(mdWrap('****', 2, 2, '**'), (text: '', start: 0, end: 0));
  });

  test('префикс строки: ставится, заменяет другой, снимается; нумерация по строкам', () {
    expect(mdLinePrefix('один\nдва', 0, 8, '- ').text, '- один\n- два');
    expect(mdLinePrefix('- один', 0, 0, '# ').text, '# один');
    expect(mdLinePrefix('# один', 0, 0, '# ').text, 'один');
    expect(mdLinePrefix('а\nб\nв', 0, 5, '1. ').text, '1. а\n2. б\n3. в');
    expect(mdLinePrefix('1. а\n2. б', 0, 9, '1. ').text, 'а\nб');
    expect(mdLinePrefix('x\nзадача', 3, 3, '- [ ] ').text, 'x\n- [ ] задача');
  });

  test('отступ, блок, ссылка, очистка', () {
    expect(mdIndent('- a\n- b', 0, 7, increase: true).text, '  - a\n  - b');
    expect(mdIndent('  - a', 2, 2, increase: false), (text: '- a', start: 0, end: 0));
    expect(mdInsertBlock('текст', 5, 5, '---').text, 'текст\n---\n');
    expect(mdInsertBlock('', 0, 0, '```\n{}\n```', cursorInBlock: 4), (text: '```\n\n```\n', start: 4, end: 4));
    expect(mdLink('сайт', 0, 4, 'https://x.ru').text, '[сайт](https://x.ru)');
    expect(mdClear('# **жирный** и _курсив_ [ссылка](u)', 0, 0).text, 'жирный и курсив ссылка');
  });
}
