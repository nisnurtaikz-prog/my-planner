import 'package:flutter_test/flutter_test.dart';
import 'package:my_planner/core/dates.dart';
import 'package:my_planner/core/model.dart';

void main() {
  String label(String start, String end) =>
      Task(title: 't', time: LocalTime.parse(start), endTime: LocalTime.parse(end)).endLabel;

  test('окончание в тот же день — без пометки', () => expect(label('19:35', '20:35'), '20:35'));
  test('конец раньше начала — следующий день', () => expect(label('19:35', '18:35'), '18:35 (+1)'));
  test('конец равен началу — сутки, следующий день', () => expect(label('10:00', '10:00'), '10:00 (+1)'));
}
