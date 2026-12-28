import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart' show CupertinoPageTransitionsBuilder;
import '../core/i18n.dart';

/// Единственный источник цветов, размеров и стилей. Значения сняты с референса,
/// см. DESIGN_SYSTEM.md (там же — что измерено, а что предположено).

enum AppTheme { cosmos, dark, normal, light, gray }

Map<AppTheme, String> get themeTitles => {
  AppTheme.cosmos: tr('Космос'),
  AppTheme.dark: tr('Тёмная'),
  AppTheme.normal: tr('Обычная'),
  AppTheme.light: tr('Светлая'),
  AppTheme.gray: tr('Серая'),
};

class Palette {
  final Color bg, surface, surfaceHigh, divider, text, textSecondary, checkbox;
  final List<Color> accents; // 8 штук
  final bool isDark;
  const Palette({
    required this.bg,
    required this.surface,
    required this.surfaceHigh,
    required this.divider,
    required this.text,
    required this.textSecondary,
    required this.checkbox,
    required this.accents,
    required this.isDark,
  });
}

const palettes = {
  AppTheme.cosmos: Palette(
    bg: Color(0xFF080D21),
    surface: Color(0xFF0A1329),
    surfaceHigh: Color(0xFF111C36),
    divider: Color(0xFF0F1933),
    text: Color(0xFFFFFFFF),
    textSecondary: Color(0xFF969EB2),
    checkbox: Color(0xFF969EB2),
    accents: [
      Color(0xFF1898E3), Color(0xFFD7AD04), Color(0xFFD64242), Color(0xFFDC6E37),
      Color(0xFF26CF69), Color(0xFF9466FF), Color(0xFFD248C0), Color(0xFF8E99B0),
    ],
    isDark: true,
  ),
  AppTheme.dark: Palette(
    bg: Color(0xFF101010),
    surface: Color(0xFF181818),
    surfaceHigh: Color(0xFF202021),
    divider: Color(0xFF202021),
    text: Color(0xFFFFFFFF),
    textSecondary: Color(0xFF9A9A9A),
    checkbox: Color(0xFF8A8A8A),
    accents: [
      Color(0xFF3F8DE9), Color(0xFFDAA345), Color(0xFFE84F4A), Color(0xFFE38A47),
      Color(0xFF46BB84), Color(0xFFAA86EF), Color(0xFFE27AA4), Color(0xFF9E9E9E),
    ],
    isDark: true,
  ),
  AppTheme.normal: Palette(
    bg: Color(0xFF2B2C37),
    surface: Color(0xFF23242B),
    surfaceHigh: Color(0xFF383947),
    divider: Color(0xFF383947),
    text: Color(0xFFFFFFFF),
    textSecondary: Color(0xFFA3A4B0),
    checkbox: Color(0xFF9A9BA8),
    accents: [
      Color(0xFF07AFC8), Color(0xFFEDB225), Color(0xFFFF5255), Color(0xFFF28B40),
      Color(0xFF3EC978), Color(0xFFA27DED), Color(0xFFDE62A2), Color(0xFF9A9BA8),
    ],
    isDark: true,
  ),
  AppTheme.light: Palette(
    bg: Color(0xFFFFFFFF),
    surface: Color(0xFFF7F7F7),
    surfaceHigh: Color(0xFFF1F2F2),
    divider: Color(0xFFEBEDEF),
    text: Color(0xFF101010),
    textSecondary: Color(0xFF686868),
    checkbox: Color(0xFF9A9A9A),
    accents: [
      Color(0xFF276FC0), Color(0xFFD39F17), Color(0xFFF54A43), Color(0xFFEE852E),
      Color(0xFF349870), Color(0xFF794CCD), Color(0xFFF36398), Color(0xFF7A7A7A),
    ],
    isDark: false,
  ),
  AppTheme.gray: Palette(
    bg: Color(0xFFF7F7F7),
    surface: Color(0xFFECECEC),
    surfaceHigh: Color(0xFFF1F1F1),
    divider: Color(0xFFDFE1E3),
    text: Color(0xFF1E1E1E),
    textSecondary: Color(0xFF666666),
    checkbox: Color(0xFF909090),
    accents: [
      Color(0xFF3868A2), Color(0xFFB59230), Color(0xFFD7534E), Color(0xFFD97B36),
      Color(0xFF398D73), Color(0xFF735DB1), Color(0xFFC36584), Color(0xFF6F6F6F),
    ],
    isDark: false,
  ),
};

/// «Тема как в системе»: пары (wiki: temy). Обычная в светлом режиме → Серая.
AppTheme systemPair(AppTheme t, Brightness b) {
  if (b == Brightness.dark) {
    return switch (t) { AppTheme.light => AppTheme.cosmos, AppTheme.gray => AppTheme.dark, _ => t };
  }
  return switch (t) { AppTheme.cosmos => AppTheme.light, AppTheme.dark => AppTheme.gray, AppTheme.normal => AppTheme.gray, _ => t };
}

/// Цвета проектов/привычек/тегов — палитра Material (совпадает с полосками на референсе).
const pickColors = [
  Color(0xFFF44336), Color(0xFFE91E63), Color(0xFF9C27B0), Color(0xFF673AB7), Color(0xFF3F51B5), Color(0xFF03A9F4),
  Color(0xFF00BCD4), Color(0xFF009688), Color(0xFF4CAF50), Color(0xFF8BC34A), Color(0xFFCDDC39), Color(0xFFFFEB3B),
  Color(0xFFFFC107), Color(0xFFFF9800), Color(0xFFFF5722), Color(0xFF795548), Color(0xFF9E9E9E), Color(0xFF607D8B),
  Color(0xFFBA68C8), Color(0xFF2F4FFD),
];

const priorityColors = {3: Color(0xFFE04848)}; // wiki: выделяется только высокий
const pomodoroColor = Color(0xFFF4523B);
const pomodoroBreakColor = Color(0xFF62C454); // перерыв (pomodoro__timerinsidetask3)
const focusTimeColor = Color(0xFF3F8DE9); // синяя карточка статистики
const dangerColor = Color(0xFFE04848);

/// Размеры (логические пиксели = pt референса).
class Sz {
  static const topBar = 56.0;
  static const titleX = 18.0;
  static const rowMinH = 73.0;
  static const rowPadV = 14.0;
  static const stripe = 2.5;
  static const checkbox = 17.0;
  static const checkboxR = 4.0;
  static const checkboxStroke = 1.5;
  static const checkboxX = 18.0;
  static const textX = 52.0;
  static const divider = 1.0;
  static const eveningH = 50.0;
  static const bottomBar = 64.0;
  static const fab = 56.0;
  static const sheetR = 16.0;
  static const cardR = 10.0;
  static const settingsRowH = 49.0;
  static const chipH = 26.0;
  static const buttonH = 40.0;
  static const icon = 24.0;
  static const iconSmall = 20.0;
  static const touch = 48.0;
}

/// Типографика (DESIGN_SYSTEM.md §2).
class Ty {
  static const _f = 'Inter';
  static const title = TextStyle(fontFamily: _f, fontSize: 20, height: 1.3, fontWeight: FontWeight.w500);
  static const taskTitle = TextStyle(fontFamily: _f, fontSize: 17, height: 22 / 17, fontWeight: FontWeight.w400);
  static const taskMeta = TextStyle(fontFamily: _f, fontSize: 13, height: 18 / 13, fontWeight: FontWeight.w400, letterSpacing: 0.1);
  static const section = TextStyle(fontFamily: _f, fontSize: 17, height: 22 / 17, fontWeight: FontWeight.w400);
  static const navLabel = TextStyle(fontFamily: _f, fontSize: 12, height: 14 / 12, fontWeight: FontWeight.w500);
  static const sheetTitle = TextStyle(fontFamily: _f, fontSize: 20, height: 1.3, fontWeight: FontWeight.w600);
  static const caption = TextStyle(fontFamily: _f, fontSize: 13, height: 16 / 13, fontWeight: FontWeight.w400);
  static const body = TextStyle(fontFamily: _f, fontSize: 16, height: 1.35, fontWeight: FontWeight.w400);
  static const button = TextStyle(fontFamily: _f, fontSize: 16, height: 1.2, fontWeight: FontWeight.w500);
}

/// Доступ к палитре и акценту из любого виджета: `context.pal`, `context.accent`.
class Tokens extends ThemeExtension<Tokens> {
  final Palette pal;
  final Color accent;
  final bool brightCalendar;
  const Tokens(this.pal, this.accent, {this.brightCalendar = false});
  @override
  Tokens copyWith({Palette? pal, Color? accent}) => Tokens(pal ?? this.pal, accent ?? this.accent, brightCalendar: brightCalendar);
  @override
  Tokens lerp(Tokens? other, double t) => t < 0.5 ? this : (other ?? this);
}

extension TokensX on BuildContext {
  Tokens get tok => Theme.of(this).extension<Tokens>()!;
  Palette get pal => tok.pal;
  Color get accent => tok.accent;
}

ThemeData buildTheme(AppTheme t, int accentIndex, {bool brightCalendar = false}) {
  final p = palettes[t]!;
  final accent = p.accents[accentIndex.clamp(0, 7)];
  final scheme = ColorScheme(
    brightness: p.isDark ? Brightness.dark : Brightness.light,
    primary: accent,
    onPrimary: Colors.white,
    secondary: accent,
    onSecondary: Colors.white,
    error: dangerColor,
    onError: Colors.white,
    surface: p.bg,
    onSurface: p.text,
    surfaceContainerHighest: p.surfaceHigh,
    surfaceContainer: p.surface,
    outline: p.divider,
  );
  final base = ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    fontFamily: 'Inter',
    scaffoldBackgroundColor: p.bg,
    canvasColor: p.bg,
    dividerColor: p.divider,
    splashFactory: InkRipple.splashFactory,
    extensions: [Tokens(p, accent, brightCalendar: brightCalendar)],
  );
  return base.copyWith(
    appBarTheme: AppBarTheme(
      backgroundColor: p.bg,
      foregroundColor: p.text,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      toolbarHeight: Sz.topBar,
      titleSpacing: Sz.titleX,
      titleTextStyle: Ty.title.copyWith(color: p.text),
      iconTheme: IconThemeData(color: p.textSecondary, size: Sz.iconSmall),
      actionsIconTheme: IconThemeData(color: accent, size: Sz.iconSmall),
    ),
    listTileTheme: ListTileThemeData(
      minTileHeight: Sz.settingsRowH,
      minLeadingWidth: 22,
      horizontalTitleGap: 12,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16),
      iconColor: p.textSecondary,
      textColor: p.text,
      titleTextStyle: Ty.body.copyWith(color: p.text),
      subtitleTextStyle: Ty.caption.copyWith(color: p.textSecondary),
    ),
    filledButtonTheme: FilledButtonThemeData(style: FilledButton.styleFrom(
      minimumSize: const Size(48, Sz.buttonH),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
      textStyle: Ty.button,
    )),
    chipTheme: ChipThemeData(
      backgroundColor: p.surfaceHigh,
      side: BorderSide.none,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
      labelStyle: Ty.caption.copyWith(color: p.textSecondary),
      padding: EdgeInsets.zero,
      labelPadding: const EdgeInsets.symmetric(horizontal: 6),
    ),
    datePickerTheme: DatePickerThemeData(
      backgroundColor: p.bg,
      surfaceTintColor: Colors.transparent,
      dayStyle: Ty.caption,
      weekdayStyle: Ty.caption.copyWith(color: p.textSecondary),
      headerHeadlineStyle: Ty.title,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Sz.sheetR)),
    ),
    textTheme: base.textTheme.apply(bodyColor: p.text, displayColor: p.text, fontFamily: 'Inter'),
    dividerTheme: DividerThemeData(color: p.divider, thickness: Sz.divider, space: Sz.divider),
    iconTheme: IconThemeData(color: p.textSecondary, size: Sz.icon),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: p.surface,
      modalBackgroundColor: p.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(Sz.sheetR))),
      showDragHandle: false,
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: p.surfaceHigh,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Sz.cardR)),
      textStyle: Ty.taskTitle.copyWith(color: p.text),
    ),
    dialogTheme: DialogThemeData(backgroundColor: p.surface, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14))),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: p.surfaceHigh,
      contentTextStyle: Ty.body.copyWith(color: p.text),
      actionTextColor: accent,
      behavior: SnackBarBehavior.floating,
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? Colors.white : p.textSecondary),
      trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? accent : p.surfaceHigh),
      trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
    ),
    inputDecorationTheme: InputDecorationTheme(
      hintStyle: Ty.taskTitle.copyWith(color: p.textSecondary),
      border: InputBorder.none,
      isDense: true,
    ),
    textSelectionTheme: TextSelectionThemeData(cursorColor: accent, selectionHandleColor: accent, selectionColor: accent.withValues(alpha: 0.35)),
    radioTheme: RadioThemeData(fillColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? accent : p.checkbox)),
    progressIndicatorTheme: ProgressIndicatorThemeData(color: accent),
    pageTransitionsTheme: const PageTransitionsTheme(builders: {
      TargetPlatform.android: CupertinoPageTransitionsBuilder(),
      TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
    }),
  );
}
