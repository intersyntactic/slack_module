/// A Slack adapter for intersyntactic.
///
/// - [SlackEventTranslator]: the docking station's translator for what the
///   Slack relay recorded, turning each delivery into a translated event.
/// - [slackReplyEndpoint] and [SlackReplyRequests]: where a reply goes and
///   how one is drawn as a `chat.postMessage` request for the airlock.
/// - [SlackActorId]: how a Slack person is named.
///
/// `is_slack_relay`, which verifies and parses inbound Slack deliveries, is
/// re-exported so a consumer needs only this import.
library;

export 'package:is_slack_relay/is_slack_relay.dart';

export 'src/slack_actor_id.dart';
export 'src/slack_event_translator.dart';
export 'src/slack_reply_endpoint.dart';
export 'src/slack_reply_requests.dart';
