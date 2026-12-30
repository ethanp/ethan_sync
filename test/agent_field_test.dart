import 'package:ethan_sync/ethan_sync.dart';
import 'package:ethan_utils/ethan_utils.dart';
import 'package:flutter_test/flutter_test.dart';

enum _Condition() {
  good,
  broken,
}

Matcher _refusal(String message) => throwsA(
  isA<ArgumentError>().having((error) => error.message, 'message', message),
);

void main() {
  test('a value reads as the type asked for', () {
    expect(const AgentValue('name', ' Fence ').text, 'Fence');
    expect(const AgentValue('done', false).flag, isFalse);
    expect(
      const AgentValue('on', '2026-03-08').day,
      CalendarDay.of(2026, 3, 8),
    );
    expect(const AgentValue('cost', 12).amount, 12.0);
    expect(const AgentValue('cents', -5).wholeNumber, -5);
    expect(
      const AgentValue('condition', 'broken').oneOf(_Condition.values),
      _Condition.broken,
    );
  });

  test('a value of another type is refused by name', () {
    expect(
      () => const AgentValue('name', '  ').text,
      _refusal('"name" must be text.'),
    );
    expect(
      () => const AgentValue('on', '2026-02-30').day,
      _refusal('"on" must be a date like 2026-03-08.'),
    );
    expect(
      () => const AgentValue('months', 0).wholeNumberWithin(1, 240),
      _refusal('"months" must be a whole number, 1 to 240.'),
    );
    expect(
      () => const AgentValue('condition', 'odd').oneOf(_Condition.values),
      _refusal('"condition" must be one of good, broken.'),
    );
  });

  test('missing and null values are absent, and unknown keys are refused', () {
    const given = <String, Object?>{'note': null};
    expect(given.optionalValue('note'), isNull);
    expect(() => given.requiredValue('id'), _refusal('"id" is required.'));
    expect(
      () => given.refuseKeysOutside(['name', 'cost']),
      _refusal('Unknown: note. Use name, cost.'),
    );
  });

  test('fields give the columns that were set, as the row stores them', () {
    final fields = [
      AgentField.text('name', 'name', isRequired: true),
      AgentField.dollars('cost', 'cost_cents'),
      AgentField.flag('isDone', 'is_done'),
      AgentField.day('dueOn', 'due_on'),
    ];
    expect(fields.columnsFrom({'cost': 12.5, 'isDone': true, 'dueOn': null}), {
      'cost_cents': 1250,
      'is_done': 1,
      'due_on': null,
    });
    expect(
      () => fields.columnsFrom({'name': null}),
      _refusal('"name" cannot be empty.'),
    );
  });
}
