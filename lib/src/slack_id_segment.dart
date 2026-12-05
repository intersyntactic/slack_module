/// [id], one of Slack's opaque ids or timestamps, as a segment of a
/// composite id this module writes: an actor id, an address, a source
/// message id or an event key.
///
/// Letters, digits, `.`, `_` and `-` are kept; every other UTF-16 code
/// unit, `%` and unpaired surrogates included, is `%` and its four hex
/// digits. Every escape is the same width, so no two ids give one
/// segment, and none holds a delimiter (`/`, `|`, `:`) or whitespace.
/// Every id Slack issues today is unchanged.
String slackIdSegment(Object id) {
  final segment = StringBuffer();
  for (final unit in '$id'.codeUnits) {
    if (_kept(unit)) {
      segment.writeCharCode(unit);
    } else {
      segment.write('%${unit.toRadixString(16).padLeft(4, '0')}');
    }
  }
  return '$segment';
}

bool _kept(int unit) =>
    (unit >= 0x30 && unit <= 0x39) || // 0-9
    (unit >= 0x41 && unit <= 0x5a) || // A-Z
    (unit >= 0x61 && unit <= 0x7a) || // a-z
    unit == 0x2e || // .
    unit == 0x5f || // _
    unit == 0x2d; // -
