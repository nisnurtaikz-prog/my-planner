import 'dart:math';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../app_state.dart';
import '../core/dates.dart';
import '../core/habit_stats.dart';
import '../core/model.dart';
import 'tokens.dart';
import '../core/i18n.dart';

// Трекер привычек (wiki: treker-privychek). Отметка: 0 пусто → 1 выполнено → 2 частично → 0.
// shortcut: дни недели привычки (Habit.weekdays) в UI не выводятся — на референсе их нет.

LocalDate _createdDay(Habit h) => LocalDate.fromDateTime(DateTime.fromMillisecondsSinceEpoch(h.createdAt));
Map<LocalDate, int> _marks(AppState app, Habit h) => app.store.habitMarks[h.id] ?? const {};

Future<void> _toggle(AppState app, Habit h, LocalDate d) {
  if (d.isAfter(app.today)) return Future.value(); // будущее не отмечаем
  return app.run((r) => r.setHabitMark(h.id, d, nextMark(_marks(app, h)[d])));
}

/// Создание: название → сохранение, цвет случайный (wiki). Описание и цвет — на экране привычки.
Future<void> createHabit(BuildContext context, AppState app) async {
  final ctl = TextEditingController();
  final name = await showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    builder: (c) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(c).bottom),
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 8, 8),
          child: Row(children: [
            Expanded(
              child: TextField(
                controller: ctl,
                autofocus: true,
                textCapitalization: TextCapitalization.sentences,
                style: Ty.taskTitle,
                decoration: InputDecoration(hintText: tr('Новая привычка')),
                onSubmitted: (v) => Navigator.pop(c, v),
              ),
            ),
            IconButton(
              tooltip: tr('Сохранить'),
              icon: Icon(LucideIcons.check, color: c.accent),
              onPressed: () => Navigator.pop(c, ctl.text),
            ),
          ]),
        ),
      ),
    ),
  );
  if (name == null || name.trim().isEmpty) return;
  final sort = app.store.habits.fold<double>(0, (m, h) => max(m, h.sort)) + 1;
  final color = pickColors[Random().nextInt(pickColors.length)].toARGB32();
  await app.run((r) => r.saveHabit(Habit(title: name.trim(), color: color, sort: sort)));
}

/// Раздел «Привычки»: полоса из 5 дней, отметки, общая статистика. Свайп — соседние 5 дней.
class HabitsView extends StatefulWidget {
  const HabitsView(this.app, {super.key});
  final AppState app;
  @override
  State<HabitsView> createState() => _HabitsViewState();
}

class _HabitsViewState extends State<HabitsView> {
  static const _n = 5, _cell = 44.0;
  int _page = 0; // 0 — окно заканчивается сегодня, 1 — на 5 дней раньше …

  AppState get app => widget.app;

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    final habits = app.store.habits.where((h) => h.archivedAt == null).toList();
    if (habits.isEmpty) {
      return Center(
        child: Text(tr('Нажмите «＋», чтобы добавить привычку'),
            textAlign: TextAlign.center, style: Ty.body.copyWith(color: pal.textSecondary)),
      );
    }
    final last = app.today.addDays(-_n * _page);
    final days = [for (var i = _n - 1; i >= 0; i--) last.addDays(-i)];
    return GestureDetector(
      onHorizontalDragEnd: (e) {
        final v = e.primaryVelocity ?? 0;
        if (v.abs() < 200) return;
        setState(() => _page = max(0, _page + (v > 0 ? 1 : -1)));
      },
      child: ReorderableListView.builder(
        padding: const EdgeInsets.only(bottom: 96),
        header: _header(context, days),
        footer: _Summary(app, habits),
        itemCount: habits.length,
        onReorderItem: (from, to) {
          final l = [...habits];
          l.insert(to, l.removeAt(from));
          app.run((r) async {
            for (var i = 0; i < l.length; i++) {
              if (l[i].sort != i) await r.saveHabit(l[i]..sort = i.toDouble());
            }
          });
        },
        itemBuilder: (c, i) {
          final h = habits[i];
          final marks = _marks(app, h);
          return Material(
            key: ValueKey(h.id),
            color: pal.bg,
            child: SizedBox(
              height: 60,
              child: Row(children: [
                Expanded(
                  child: InkWell(
                    onTap: () => openHabit(context, app, h),
                    child: Padding(
                      padding: const EdgeInsets.only(left: 16, right: 8),
                      child: Row(children: [
                        Container(width: 8, height: 8, decoration: BoxDecoration(color: Color(h.color), shape: BoxShape.circle)),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(h.title,
                              maxLines: 1, overflow: TextOverflow.ellipsis, style: Ty.taskTitle.copyWith(color: pal.text)),
                        ),
                      ]),
                    ),
                  ),
                ),
                SizedBox(
                  width: _cell * _n,
                  height: _cell,
                  child: _Chain(app, h, days, marks, _cell),
                ),
                const SizedBox(width: 8),
              ]),
            ),
          );
        },
      ),
    );
  }

  Widget _header(BuildContext context, List<LocalDate> days) {
    final pal = context.pal;
    final d = days.last;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
      child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
        Expanded(
          // как на референсе: «Май 2025» одной строкой, год приглушён
          child: Text.rich(TextSpan(children: [
            TextSpan(text: '${tr(ruMonthsNom[d.month - 1])} ', style: TextStyle(color: pal.text)),
            TextSpan(text: '${d.year}', style: TextStyle(color: pal.textSecondary)),
          ]), style: Ty.title),
        ),
        for (final x in days)
          SizedBox(
            width: _cell,
            child: Column(children: [
              Text(tr(ruWeekdaysShort[x.weekday - 1]), style: Ty.caption.copyWith(color: pal.textSecondary)),
              const SizedBox(height: 4),
              Text('${x.day}',
                  style: Ty.section.copyWith(color: x == app.today ? context.accent : pal.text, fontWeight: FontWeight.w500)),
            ]),
          ),
      ]),
    );
  }
}

/// Ряд кружков-отметок: соседние отмеченные дни соединены перемычкой («цепочка» с референса).
class _Chain extends StatelessWidget {
  const _Chain(this.app, this.h, this.days, this.marks, this.cell, {this.numbers = false, this.hole, this.color});
  final AppState app;
  final Habit h;
  final List<LocalDate?> days; // null — пустая ячейка (вне месяца)
  final Map<LocalDate, int> marks;
  final double cell;
  final bool numbers; // число дня в неотмеченных кружках (календарь на экране привычки)
  final Color? hole; // цвет «дырки» частичной отметки = фон под цепочкой
  final Color? color; // ещё не сохранённый цвет с экрана привычки

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    // -1 — будущий день: без кольца, только число.
    final states = [for (final d in days) d == null ? null : (d.isAfter(app.today) ? -1 : (marks[d] ?? 0))];
    return Stack(children: [
      Positioned.fill(child: CustomPaint(painter: _ChainPainter(states, color ?? Color(h.color), hole ?? pal.bg, pal.textSecondary, cell))),
      Row(children: [
        for (var i = 0; i < days.length; i++)
          SizedBox(
            width: cell,
            height: cell,
            child: switch (states[i]) {
              null => null,
              -1 => numbers ? _num(days[i]!, pal.textSecondary.withValues(alpha: 0.5)) : null,
              final s => Semantics(
                  button: true,
                  label: '${days[i]!.day} ${tr(ruMonthsGen[days[i]!.month - 1])}: '
                      '${[tr('не выполнено'), tr('выполнено'), tr('частично')][s]}',
                  child: InkResponse(
                    radius: cell / 2,
                    onTap: () => _toggle(app, h, days[i]!),
                    child: numbers && s == 0 ? _num(days[i]!, days[i] == app.today ? context.accent : pal.textSecondary) : null,
                  ),
                ),
            },
          ),
      ]),
    ]);
  }

  Widget _num(LocalDate d, Color c) =>
      ExcludeSemantics(child: Center(child: Text('${d.day}', style: Ty.caption.copyWith(color: c))));
}

class _ChainPainter extends CustomPainter {
  _ChainPainter(this.states, this.color, this.bg, this.empty, this.cell);
  final List<int?> states;
  final Color color, bg, empty;
  final double cell;

  @override
  void paint(Canvas canvas, Size size) {
    final r = cell * 0.4, cy = size.height / 2;
    final fill = Paint()..color = color;
    bool on(int i) => i >= 0 && i < states.length && (states[i] ?? 0) > 0;
    for (var i = 0; i < states.length; i++) {
      final cx = cell * (i + 0.5);
      if (states[i] == null || states[i] == -1) continue;
      if (!on(i)) {
        canvas.drawCircle(Offset(cx, cy), r, Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = empty.withValues(alpha: 0.6));
        continue;
      }
      if (on(i + 1)) canvas.drawRect(Rect.fromLTRB(cx, cy - r * 0.55, cx + cell, cy + r * 0.55), fill);
      canvas.drawCircle(Offset(cx, cy), r, fill);
    }
    // «Частично» — дырка в звене; рисуем после перемычек, чтобы её не закрасило.
    for (var i = 0; i < states.length; i++) {
      if (states[i] == 2) canvas.drawCircle(Offset(cell * (i + 0.5), cy), r * 0.42, Paint()..color = bg);
    }
  }

  @override
  bool shouldRepaint(_ChainPainter o) =>
      o.color != color || o.bg != bg || o.states.length != states.length || !_eq(o.states, states);
  static bool _eq(List<int?> a, List<int?> b) {
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

/// Под списком: популярная и редкая привычка (за 30 дней) и средний процент.
class _Summary extends StatelessWidget {
  const _Summary(this.app, this.habits);
  final AppState app;
  final List<Habit> habits;

  @override
  Widget build(BuildContext context) {
    final t = app.today;
    final pct = {for (final h in habits) h: habitPercent(_marks(app, h), t, 30, _createdDay(h))};
    final sorted = habits.toList()..sort((a, b) => pct[b]!.compareTo(pct[a]!));
    final avg = (pct.values.reduce((a, b) => a + b) / pct.length).round();
    String best(Habit h) {
      final m = habitStats(_marks(app, h), t).max;
      return tr('Самая длинная серия — {0} {1}', [fmtScore(m), plural(m.floor(), tr('день'), tr('дня'), tr('дней'))]);
    }

    return Padding(
      key: const ValueKey('summary'),
      padding: const EdgeInsets.fromLTRB(12, 16, 12, 0),
      child: Wrap(spacing: 12, runSpacing: 12, children: [
        if (habits.length > 1) ...[
          _Card(tr('Популярная привычка'), '${pct[sorted.first]}%', chip: sorted.first, note: best(sorted.first)),
          _Card(tr('Редкая привычка'), '${pct[sorted.last]}%', chip: sorted.last, note: best(sorted.last)),
        ],
        _Card(tr('В среднем выполнено'), '$avg%', note: tr('За последние 30 дней')),
      ]),
    );
  }
}

class _Card extends StatelessWidget {
  const _Card(this.title, this.value, {this.chip, this.note});
  final String title, value;
  final Habit? chip;
  final String? note;

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    final w = (MediaQuery.sizeOf(context).width - 36) / 2;
    return Container(
      width: w,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: pal.surface, borderRadius: BorderRadius.circular(Sz.cardR)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title, style: Ty.caption.copyWith(color: pal.textSecondary)),
        const SizedBox(height: 8),
        Text(value, style: Ty.title.copyWith(color: pal.text, fontSize: 30, fontWeight: FontWeight.w600)),
        if (chip != null) ...[
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(color: Color(chip!.color), borderRadius: BorderRadius.circular(4)),
            child: Text(chip!.title,
                maxLines: 1, overflow: TextOverflow.ellipsis, style: Ty.caption.copyWith(color: Colors.black87)),
          ),
        ],
        if (note != null) ...[
          const SizedBox(height: 6),
          Text(note!, style: Ty.caption.copyWith(color: pal.textSecondary)),
        ],
      ]),
    );
  }
}

Future<void> openHabit(BuildContext context, AppState app, Habit h) =>
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => HabitScreen(app, h.id)));

/// Экран привычки: название, описание, цвет, календарь отметок за месяц, статистика, ⋮.
/// Название/описание/цвет сохраняются при выходе, отметки — сразу.
class HabitScreen extends StatefulWidget {
  const HabitScreen(this.app, this.id, {super.key});
  final AppState app;
  final String id;
  @override
  State<HabitScreen> createState() => _HabitScreenState();
}

class _HabitScreenState extends State<HabitScreen> {
  late final TextEditingController _title, _desc;
  late int _color;
  late LocalDate _month;
  bool _gone = false;

  AppState get app => widget.app;
  Habit? get _h => app.store.habits.where((x) => x.id == widget.id).firstOrNull;

  @override
  void initState() {
    super.initState();
    final h = _h!;
    _title = TextEditingController(text: h.title);
    _desc = TextEditingController(text: h.description);
    _color = h.color;
    _month = LocalDate(app.today.year, app.today.month, 1);
  }

  @override
  void dispose() {
    _title.dispose();
    _desc.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final h = _h;
    if (_gone || h == null) return;
    final title = _title.text.trim();
    if ((title.isEmpty || title == h.title) && _desc.text == h.description && _color == h.color) return;
    if (title.isNotEmpty) h.title = title;
    h
      ..description = _desc.text
      ..color = _color;
    await app.run((r) => r.saveHabit(h));
  }

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) _save();
      },
      child: Scaffold(
        appBar: AppBar(backgroundColor: pal.bg, surfaceTintColor: Colors.transparent, actions: [_menu(context)]),
        body: ListenableBuilder(
          listenable: app,
          builder: (c, _) {
            final h = _h;
            if (h == null) return const SizedBox.shrink();
            return ListView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 32), children: [
              TextField(
                controller: _title,
                textCapitalization: TextCapitalization.sentences,
                style: Ty.title.copyWith(color: pal.text, fontSize: 26, fontWeight: FontWeight.w600),
                decoration: InputDecoration(hintText: tr('Название')),
                maxLines: null,
              ),
              const SizedBox(height: 12),
              _box(context, TextField(
                controller: _desc,
                textCapitalization: TextCapitalization.sentences,
                style: Ty.body.copyWith(color: pal.text),
                decoration: InputDecoration(hintText: tr('Добавить описание')),
                maxLines: null,
              )),
              const SizedBox(height: 12),
              _box(context, LayoutBuilder(builder: (_, box) {
                final side = ((box.maxWidth - 5 * 8) / 6).floorToDouble(); // 6 в ряд, как на референсе
                return Wrap(spacing: 8, runSpacing: 8, children: [
                for (final c in pickColors)
                  Semantics(
                    button: true,
                    selected: c.toARGB32() == _color,
                    label: tr('Цвет'),
                    child: InkWell(
                      onTap: () => setState(() => _color = c.toARGB32()),
                      borderRadius: BorderRadius.circular(8),
                      child: Container(
                        width: side,
                        height: side,
                        decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(8)),
                        child: c.toARGB32() == _color ? const Icon(LucideIcons.check, color: Colors.black87) : null,
                      ),
                    ),
                  ),
              ]);
              })),
              const SizedBox(height: 12),
              _box(context, _monthGrid(context, h)),
              ..._stats(context, h),
            ]);
          },
        ),
      ),
    );
  }

  Widget _box(BuildContext context, Widget child) => Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(color: context.pal.surface, borderRadius: BorderRadius.circular(Sz.cardR)),
        child: child,
      );

  Widget _monthGrid(BuildContext context, Habit h) {
    final pal = context.pal;
    final first = _month, dim = LocalDate.daysInMonth(first.year, first.month);
    final start = first.startOfWeek;
    final weeks = ((first.weekday - 1 + dim) / 7).ceil();
    final marks = _marks(app, h);
    final atNow = first.year == app.today.year && first.month == app.today.month;
    return LayoutBuilder(builder: (c, box) {
      final cell = box.maxWidth / 7;
      return Column(children: [
        Row(children: [
          IconButton(
            tooltip: tr('Предыдущий месяц'),
            icon: const Icon(LucideIcons.chevronLeft),
            onPressed: () => setState(() => _month = _month.addMonths(-1)),
          ),
          Expanded(
            child: Text('${tr(ruMonthsNom[first.month - 1])} ${first.year}',
                textAlign: TextAlign.center, style: Ty.section.copyWith(color: pal.text)),
          ),
          IconButton(
            tooltip: tr('Следующий месяц'),
            icon: const Icon(LucideIcons.chevronRight),
            onPressed: atNow ? null : () => setState(() => _month = _month.addMonths(1)),
          ),
        ]),
        Row(children: [
          for (final w in ruWeekdaysShort)
            SizedBox(width: cell, child: Text(w, textAlign: TextAlign.center, style: Ty.caption.copyWith(color: pal.textSecondary))),
        ]),
        const SizedBox(height: 6),
        for (var w = 0; w < weeks; w++)
          SizedBox(
            height: cell,
            child: _Chain(app, h, [
              for (var i = 0; i < 7; i++)
                if (start.addDays(w * 7 + i).month == first.month) start.addDays(w * 7 + i) else null
            ], marks, cell, numbers: true, hole: pal.surface, color: Color(_color)),
          ),
      ]);
    });
  }

  List<Widget> _stats(BuildContext context, Habit h) {
    final pal = context.pal;
    final m = _marks(app, h), t = app.today, created = _createdDay(h);
    final s = habitStats(m, t);
    Widget row(List<(String, String)> items) => Row(children: [
          for (final (i, e) in items.indexed) ...[
            if (i > 0) const SizedBox(width: 8),
            Expanded(
              child: Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(color: pal.surface, borderRadius: BorderRadius.circular(Sz.cardR)),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(e.$1, style: Ty.caption.copyWith(color: pal.textSecondary)),
                  ),
                  const SizedBox(height: 8),
                  Text(e.$2, style: Ty.title.copyWith(color: pal.text, fontSize: 28, fontWeight: FontWeight.w600)),
                ]),
              ),
            ),
          ],
        ]);
    Widget head(String s) => Padding(
          padding: const EdgeInsets.fromLTRB(4, 20, 4, 8),
          child: Text(s, style: Ty.section.copyWith(color: pal.text, fontWeight: FontWeight.w500)),
        );
    return [
      head(tr('Статистика привычки')),
      row([(tr('Текущая\nсерия'), fmtScore(s.current)), (tr('Максимальная\nсерия'), fmtScore(s.max)), (tr('Общий\nсчёт'), fmtScore(s.total))]),
      head(tr('Популярность привычки')),
      row([
        (tr('Неделя'), '${habitPercent(m, t, 7, created)}%'),
        (tr('Месяц'), '${habitPercent(m, t, 30, created)}%'),
        (tr('Год'), '${habitPercent(m, t, 365, created)}%'),
      ]),
    ];
  }

  Widget _menu(BuildContext context) {
    final archived = _h?.archivedAt != null;
    return PopupMenuButton<String>(
      icon: const Icon(LucideIcons.ellipsisVertical),
      itemBuilder: (_) => [
        PopupMenuItem(value: 'archive', child: Text(archived ? tr('Восстановить из архива') : tr('Отправить в архив'))),
        PopupMenuItem(value: 'clear', child: Text(tr('Очистить историю'))),
        PopupMenuItem(value: 'delete', child: Text(tr('Удалить'), style: TextStyle(color: dangerColor))),
      ],
      onSelected: (v) async {
        final h = _h;
        if (h == null) return;
        final nav = Navigator.of(context);
        switch (v) {
          case 'archive':
            await _save();
            h.archivedAt = archived ? null : nowMs();
            await app.run((r) => r.saveHabit(h));
            if (!archived) nav.pop();
          case 'clear':
            if (await _confirm(context, tr('Очистить историю?'), tr('Все отметки и статистика будут удалены, привычка останется.'), tr('Очистить'))) {
              await app.run((r) => r.clearHabit(h.id));
            }
          case 'delete':
            if (await _confirm(context, tr('Удалить привычку?'), tr('Привычка и все её отметки будут удалены навсегда.'), tr('Удалить'))) {
              _gone = true;
              await app.run((r) => r.deleteHabit(h.id));
              nav.pop();
            }
        }
      },
    );
  }
}

Future<bool> _confirm(BuildContext context, String title, String text, String ok) async =>
    await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title),
        content: Text(text),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: Text(tr('Отменить'))),
          TextButton(onPressed: () => Navigator.pop(c, true), child: Text(ok)),
        ],
      ),
    ) ==
    true;

/// Архив привычек: тап — экран привычки, свайп вправо — восстановить, влево — удалить навсегда.
class HabitArchiveScreen extends StatelessWidget {
  const HabitArchiveScreen(this.app, {super.key});
  final AppState app;

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    return Scaffold(
      appBar: AppBar(title: Text(tr('Архив привычек'), style: Ty.title.copyWith(color: pal.text))),
      body: ListenableBuilder(
        listenable: app,
        builder: (c, _) {
          final l = app.store.habits.where((h) => h.archivedAt != null).toList();
          if (l.isEmpty) return Center(child: Text(tr('Архив пуст'), style: Ty.body.copyWith(color: pal.textSecondary)));
          return ListView(children: [
            for (final h in l)
              Dismissible(
                key: ValueKey(h.id),
                background: Container(
                  color: Colors.green.shade700,
                  alignment: Alignment.centerLeft,
                  padding: const EdgeInsets.only(left: 20),
                  child: const Icon(LucideIcons.archiveRestore, color: Colors.white),
                ),
                secondaryBackground: Container(
                  color: dangerColor,
                  alignment: Alignment.centerRight,
                  padding: const EdgeInsets.only(right: 20),
                  child: const Icon(LucideIcons.trash2, color: Colors.white),
                ),
                confirmDismiss: (d) async => d == DismissDirection.startToEnd ||
                    await _confirm(context, tr('Удалить привычку?'), tr('Привычка и все её отметки будут удалены навсегда.'), tr('Удалить')),
                onDismissed: (d) => app.run((r) => d == DismissDirection.startToEnd
                    ? r.saveHabit(h..archivedAt = null)
                    : r.deleteHabit(h.id)),
                child: ListTile(
                  leading: Container(width: 10, height: 10, decoration: BoxDecoration(color: Color(h.color), shape: BoxShape.circle)),
                  title: Text(h.title, style: Ty.body.copyWith(color: pal.text)),
                  onTap: () => openHabit(context, app, h),
                ),
              ),
          ]);
        },
      ),
    );
  }
}
