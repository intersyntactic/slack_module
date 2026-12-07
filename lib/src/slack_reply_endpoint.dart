import 'package:is_conversation_vocabulary/is_conversation_vocabulary.dart'
    show
        BodyFieldName,
        PinnedBodyFields,
        RepliesWithPinnedBodyFields,
        SourceMessageId;
import 'package:is_web_address_vocabulary/is_web_address_vocabulary.dart'
    show Origin, WebPath;
import 'package:is_slack_relay/is_slack_relay.dart'
    show SlackChannelId, SlackTs;

import 'slack_id_segment.dart';

/// Where every Slack reply is sent: one site for every workspace, since the
/// bot's sign-in names the workspace.
final slackReplyOrigin = Origin.parse('https://slack.com')!;

/// The one path every Slack reply is posted to.
final slackPostMessagePath = WebPath.parse('/api/chat.postMessage')!;

/// The id the trajectory knows the Slack message at [ts] in [channel] by,
/// `<channel>|<ts>`: the one a message said is given, a reaction names the
/// message it is on by, and a reply this module posted is known by. The
/// only place the form is written, so those three can't drift apart. Each
/// part is a [SlackIdSegment], with no `|` or whitespace, so no two
/// messages share an id. Null when the id is too long to be a
/// [SourceMessageId].
SourceMessageId? slackSourceMessageId(SlackChannelId channel, SlackTs ts) =>
    SourceMessageId.parse(
      '${SlackIdSegment.ofChannel(channel)}|${SlackIdSegment.ofTs(ts)}',
    );

/// `chat.postMessage`'s field naming the conversation.
final slackChannelField = BodyFieldName.parse('channel')!;

/// `chat.postMessage`'s field naming the thread.
final slackThreadField = BodyFieldName.parse('thread_ts')!;

/// `chat.postMessage`'s field holding the message's text.
final slackTextField = BodyFieldName.parse('text')!;

/// A reply in [channel], in [thread] when there is one: `chat.postMessage`
/// with `channel`, and `thread_ts` for a thread, pinned, and the text in
/// `text`. The airlock sends those fields and nothing else, so no reply
/// carries a field that would reach past the pin or the text's escaping,
/// such as `reply_broadcast`, `blocks`, `link_names` or `username`, nor,
/// for a reply with no thread, a `thread_ts` that would put it in someone
/// else's.
RepliesWithPinnedBodyFields slackReplyEndpoint(
  SlackChannelId channel, {
  SlackTs? thread,
}) => RepliesWithPinnedBodyFields.at(
  origin: slackReplyOrigin,
  path: slackPostMessagePath,
  // Two fixed field names, neither the text field, so pinning takes them.
  pinned: PinnedBodyFields.pinning({
    slackChannelField: '$channel',
    slackThreadField: ?thread?.toString(),
  }, textField: slackTextField)!,
)!;
