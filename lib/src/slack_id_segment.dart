/// [id], one of Slack's opaque ids or timestamps, as a segment of a
/// composite id this module writes: an actor id, an address, a source
/// message id or an event key.
///
/// Percent-encoded, `%` included, so no two ids give one segment, and none
/// holds a delimiter (`/`, `|`, `:`) or whitespace. Every id Slack issues
/// today, letters, digits and `.`, is unchanged.
String slackIdSegment(Object id) => Uri.encodeComponent('$id');
