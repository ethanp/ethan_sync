import 'package:ethan_utils/ethan_utils.dart';

/// A value an agent sent under [key], read as the type a route needs. A value
/// of another type throws an [ArgumentError] that names the key and what
/// belongs there, which `AgentApiServer` answers as a 400.
class const AgentValue(final String key, final Object given) {
  /// Trimmed, and never blank.
  String get text => switch (given) {
    final String text when text.trim().isNotEmpty => text.trim(),
    _ => throw _mustBe('text'),
  };

  bool get flag => switch (given) {
    final bool flag => flag,
    _ => throw _mustBe('true or false'),
  };

  CalendarDay get day {
    final Object given = this.given;
    final CalendarDay? day = given is String ? given.asCalendarDay : null;
    return day ?? (throw _mustBe('a date like 2026-03-08'));
  }

  /// 0 or more.
  double get amount => switch (given) {
    final num amount when amount >= 0 => amount.toDouble(),
    _ => throw _mustBe('a number, 0 or more'),
  };

  int get wholeNumber => switch (given) {
    final int number => number,
    _ => throw _mustBe('a whole number'),
  };

  int wholeNumberWithin(int min, int max) => switch (given) {
    final int number when number >= min && number <= max => number,
    _ => throw _mustBe('a whole number, $min to $max'),
  };

  /// The one of [choices] with this name.
  Choice oneOf<Choice extends Enum>(List<Choice> choices) => choices.firstWhere(
    (choice) => choice.name == given,
    orElse: () => throw _mustBe(
      'one of ${choices.map((choice) => choice.name).join(', ')}',
    ),
  );

  ArgumentError _mustBe(String expected) =>
      ArgumentError('"$key" must be $expected.');
}

extension AgentValuesByKey on Map<String, Object?> {
  AgentValue requiredValue(String key) =>
      optionalValue(key) ?? (throw ArgumentError('"$key" is required.'));

  /// Null when [key] is missing or its value is null.
  AgentValue? optionalValue(String key) => switch (this[key]) {
    null => null,
    final Object given => AgentValue(key, given),
  };

  /// Refuses a key that is not in [known], so a typo is not mistaken for a
  /// saved value.
  void refuseKeysOutside(Iterable<String> known) {
    final Set<String> unknown = keys.toSet().difference(known.toSet());
    if (unknown.isEmpty) return;
    throw ArgumentError(
      'Unknown: ${unknown.join(', ')}. Use ${known.join(', ')}.',
    );
  }
}
