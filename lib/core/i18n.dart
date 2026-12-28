import 'i18n_kk.dart';

/// Язык интерфейса: 'ru' или 'kk'. Ставит PlannerApp из настройки 'lang' перед каждой сборкой дерева.
String lang = 'ru';

/// Перевод по русской строке; {0}, {1}… — подстановки из [a]. Нет перевода — русская строка.
String tr(String ru, [List<Object?> a = const []]) {
  var s = lang == 'kk' ? (kk[ru] ?? ru) : ru;
  for (var i = 0; i < a.length; i++) {
    s = s.replaceAll('{$i}', '${a[i]}');
  }
  return s;
}
