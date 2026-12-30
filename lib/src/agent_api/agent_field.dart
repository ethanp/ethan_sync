import 'package:ethan_utils/ethan_utils.dart';

import 'agent_value.dart';

/// One field of a record as an agent API names it, tied to its column.
/// [toColumn] checks a given value and returns what the row stores.
class const AgentField({
  required final String key,
  required final String column,
  required final Object Function(Object given) toColumn,
  final Object Function(Object stored) toJson = _same,
  final bool isRequired = false,

  /// The app's name for the table [toColumn]'s value is an id in, if it
  /// points at a record.
  final Enum? refersTo,
}) {
  factory text(String key, String column, {bool isRequired = false}) =>
      AgentField(
        key: key,
        column: column,
        isRequired: isRequired,
        toColumn: (given) => AgentValue(key, given).text,
      );

  factory oneOf(
    String key,
    String column,
    List<Enum> choices, {
    bool isRequired = false,
  }) => AgentField(
    key: key,
    column: column,
    isRequired: isRequired,
    toColumn: (given) => AgentValue(key, given).oneOf(choices).name,
  );

  factory day(String key, String column, {bool isRequired = false}) =>
      AgentField(
        key: key,
        column: column,
        isRequired: isRequired,
        toColumn: (given) => AgentValue(key, given).day.isoDate,
      );

  factory flag(String key, String column) => AgentField(
    key: key,
    column: column,
    isRequired: true,
    toColumn: (given) => AgentValue(key, given).flag ? 1 : 0,
    toJson: (stored) => stored == 1,
  );

  /// Dollars in JSON, cents in the row.
  factory dollars(String key, String column) => AgentField(
    key: key,
    column: column,
    toColumn: (given) => (AgentValue(key, given).amount * 100).round(),
    toJson: (stored) => (stored as int) / 100,
  );

  factory amount(String key, String column) => AgentField(
    key: key,
    column: column,
    toColumn: (given) => AgentValue(key, given).amount,
  );

  factory wholeNumber(
    String key,
    String column, {
    required int min,
    required int max,
  }) => AgentField(
    key: key,
    column: column,
    toColumn: (given) => AgentValue(key, given).wholeNumberWithin(min, max),
  );

  factory reference(
    String key,
    String column,
    Enum refersTo, {
    bool isRequired = false,
  }) => AgentField(
    key: key,
    column: column,
    isRequired: isRequired,
    refersTo: refersTo,
    toColumn: (given) => AgentValue(key, given).text,
  );

  static Object _same(Object value) => value;

  Object? columnValueOf(Object? given) {
    if (given != null) return toColumn(given);
    if (isRequired) throw ArgumentError('"$key" cannot be empty.');
    return null;
  }
}

extension AgentFieldList on List<AgentField> {
  /// The columns [given] sets. An unknown key is refused.
  Map<String, Object?> columnsFrom(Map<String, Object?> given) {
    given.refuseKeysOutside(mapL((field) => field.key));
    return {
      for (final field in this)
        if (given.containsKey(field.key))
          field.column: field.columnValueOf(given[field.key]),
    };
  }
}
