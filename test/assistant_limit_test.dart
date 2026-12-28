import 'package:flutter_test/flutter_test.dart';
import 'package:my_planner/services/assistant.dart';

void main() {
  test('429 Groq: какой лимит и через сколько повторить', () {
    expect(
      rateLimitMessage('Rate limit reached … on requests per day (RPD): Limit 100, Used 100. Please try again in 14m24s. Need more'),
      'Дневной лимит запросов исчерпан, повторите через 14 мин 24 с',
    );
    expect(rateLimitMessage('… tokens per minute (TPM) … Please try again in 5.2s.'), 'Лимит запросов исчерпан, повторите через 5 с');
    expect(rateLimitMessage('Resource exhausted'), 'Лимит запросов исчерпан, попробуйте позже');
  });

  test('отменённое кнопкой — в начале следующего сообщения', () {
    expect(undoneText('Где A?', const []), 'Где A?');
    expect(undoneText('Где A?', ['Удалил «A»', 'Создал «B»']),
        '(Пользователь отменил кнопкой: Удалил «A»; Создал «B». Этих изменений больше нет, всё как до них.)\n\nГде A?');
  });

  test('лимит посреди хода: Gemini получает просьбу с пометкой, что уже сделано', () {
    expect(handoffText('Ертең A және B қос', const []), 'Ертең A және B қос');
    expect(
      handoffText('Ертең A және B қос', ['Создал «A»']),
      'Ертең A және B қос\n\n(Часть этой просьбы уже выполнена: Создал «A». Это не повторяй — сделай только остальное.)',
    );
  });
}
