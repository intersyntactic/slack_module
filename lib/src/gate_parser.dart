/// Turns a `SlackRelay`-delivered [relay.SlackEvent] into a
/// `(SlackThread, SlackNode)` pair the receiver can feed straight into its
/// mirror.
///
/// This is the "the event carries text" side of §8.1's open decision: the
/// relay already forwards `event.text` and friends, so the parser does not
/// call `conversations.history` (per §8 Done-when rule 1: "all without the
/// receiver calling `conversations.replies` after the first-ever message of
/// the thread").
///
/// What this parser covers today:
///
///   - a [relay.SlackMessage] with no `subtype` → `SlackMessage` (the domain
///     shape; `event.mention` distinguishes app_mention from a plain message
///     at the relay layer, but both produce the same node here).
///   - a [relay.SlackMessage] with any `subtype` → `SlackEventRaw` carrying
///     the full inner event as JSON.
///   - a [relay.SlackMessageEdited] → `SlackEdit`, by
///     [parseEditedToSlackNode], on the edited message's own mission, iff its
///     locate finds that message. On a miss the event falls back to
///     `SlackEventRaw`, so the mirror keeps what Slack sent.
///   - a [relay.SlackMessageDeleted] → `SlackTombstone`, by
///     [parseDeletedToSlackNode], iff its locate finds the deleted message;
///     `SlackEventRaw` otherwise.
///
/// Slash commands ([relay.SlackCommand]) never reach this parser — they
/// don't flow into the mirror, they are consumed by the model-selection
/// surface — so there is no `parseCommandToSlackNode`; the caller routes
/// them to `onCommand` directly.
///
/// Reactions:
///
///   - [relay.SlackReactionAdded] is handled by [parseReactionAddedToSlackNode],
///     emitting a `SlackReaction`. It needs a [SlackChannelTsLocate] to
///     resolve the target message's `TurnId` and `SlackThread` in one query.
///     On a miss (the mirror has never seen the target) the parser falls
///     back to `SlackEventRaw` keyed as if the target's ts were the thread
///     anchor — correct for reactions-on-top-level messages, best-effort
///     otherwise.
///   - [relay.SlackReactionRemoved] is handled by [parseReactionRemovedToWithdraw]
///     instead, which produces a `Withdrawal<SlackReaction>`. A withdrawal is
///     not a `SlackNode`, so it cannot live in that function's return type.
library;

import 'dart:convert';

import 'package:is_shapes/is_shapes.dart';
import 'package:is_slack_relay/is_slack_relay.dart' as relay;

import 'slack_thread.dart';
import 'shapes.dart';
import 'slack_actor_id.dart';

/// Resolves `(channel, ts)` to the mirrored node's id and the mission it
/// sits on, in one query, or null when the mirror has no record of it.
/// Used by the reaction, edit and delete paths: none of those events
/// reliably names the thread the message was filed under, so its mission is
/// learned from the mirror. A null return is not an error: the parser falls
/// back to `SlackEventRaw` so nothing is dropped.
typedef SlackChannelTsLocate = ({TurnId id, SlackThread path})? Function(
  String channel,
  String ts,
);

/// Resolves `(target, emoji, by)` to the `TurnId` of the matching
/// `SlackReaction` on `target`'s path. `Withdrawal<SlackReaction>` requires
/// the exact `TurnId` of what it undoes (is_shapes doctrine: a withdraw
/// targets one node, not an anchor); Slack identifies the reaction
/// indirectly, so we need the mirror to walk and match.
typedef SlackReactionFinder = TurnId? Function({
  required TurnId target,
  required String emoji,
  required ActorId by,
});

(SlackThread, SlackNode) parseMessageToSlackNode(relay.SlackMessage event) {
  final workspace = event.workspace;
  final channel = event.channel;
  final anchor = event.threadTs;
  final path = SlackThread(
    workspace: workspace,
    channel: channel,
    threadTs: anchor,
  );

  final subtype = event.subtype;
  final raw = event.rawEvent;

  if (subtype == null) {
    // Plain message or app_mention. Fields come straight from the event.
    final userId = event.user;
    final text = event.text;
    final eventTs = event.eventTs;
    final rawThreadTs = event.rawThreadTs;
    if (userId == null || text == null || eventTs == null) {
      return (path, _raw(raw, channel, anchor, workspace, userId: userId));
    }
    return (
      path,
      SlackMessage(
        channel: channel,
        ts: eventTs,
        by: SlackActorId.forWorkspace(workspaceId: workspace, userId: userId),
        text: text,
        threadTs: rawThreadTs,
      ),
    );
  }

  // Any subtype: faithful mirror, no field loss.
  return (path, _raw(raw, channel, anchor, workspace));
}

/// Turns a [relay.SlackMessageEdited] into a `SlackEdit` on the edited
/// message's own mission, found by [locate] as a delete's is, so the edit
/// lands where the message was filed whatever thread the event names. It is
/// by whoever Slack says edited it, else the person who posted it. Falls back
/// to `SlackEventRaw` when the mirror has no such message, or the edit has no
/// text or names no person, as a bot's own edit may not: a bot's post with no
/// user is raw too, so there is no `SlackMessage` for it to edit. A raw
/// fallback sits on the message's mission when the mirror has it, else on the
/// thread the event names.
(SlackThread, SlackNode) parseEditedToSlackNode(
  relay.SlackMessageEdited event, {
  required SlackChannelTsLocate locate,
}) {
  final (workspace, channel) = (event.workspace, event.channel);
  final hit = locate(channel, event.messageTs);
  final path =
      hit?.path ??
      SlackThread(
        workspace: workspace,
        channel: channel,
        threadTs: event.threadTs,
      );
  final by = event.editedBy ?? event.author;
  final text = event.text;
  if (by == null || text == null || hit == null) {
    final raw = _raw(
      event.rawEvent,
      channel,
      path.threadTs,
      workspace,
      userId: by,
    );
    return (path, raw);
  }
  return (
    path,
    SlackEdit(
      replaces: hit.id,
      channel: channel,
      editTs: event.editTs,
      by: SlackActorId.forWorkspace(workspaceId: workspace, userId: by),
      newText: text,
    ),
  );
}

/// Turns a [relay.SlackMessageDeleted] into a `SlackTombstone` on the deleted
/// message's own mission, found by [locate], since a delete may not say which
/// thread it was in. Falls back to `SlackEventRaw` on a miss, anchored on the
/// thread when Slack named one, else the message.
(SlackThread, SlackNode) parseDeletedToSlackNode(
  relay.SlackMessageDeleted event, {
  required SlackChannelTsLocate locate,
}) {
  final (workspace, channel) = (event.workspace, event.channel);
  final hit = locate(channel, event.deletedTs);
  if (hit == null) {
    final anchor = event.threadTs ?? event.deletedTs;
    final path = SlackThread(
      workspace: workspace,
      channel: channel,
      threadTs: anchor,
    );
    return (path, _raw(event.rawEvent, channel, anchor, workspace));
  }
  return (hit.path, SlackTombstone(target: hit.id, ts: event.deletionTs));
}

/// Resolves a [relay.SlackReactionAdded] into a `(SlackThread, SlackReaction)`.
/// On a locate-miss (mirror has never seen the target) falls back to
/// `SlackEventRaw` keyed as if the target's ts were the thread anchor —
/// correct for reactions on top-level messages, best-effort otherwise.
(SlackThread, SlackNode) parseReactionAddedToSlackNode(
  relay.SlackReactionAdded event, {
  required SlackChannelTsLocate locate,
}) {
  final workspace = event.workspace;
  final channel = event.channel;
  final userId = event.user;
  final emoji = event.reaction;
  final targetTs = event.targetTs;
  final eventTs = event.eventTs;
  final raw = event.rawEvent;

  final hit = locate(channel, targetTs);
  if (hit == null) {
    // No target in the mirror — can't anchor the SlackReaction (its `target`
    // field is required). Fall back to a faithful raw record keyed on the
    // best-available mission, so nothing is dropped. target_ts is usually
    // the thread_ts for top-level reactions; for mid-thread reactions this
    // is a best-effort guess, deliberately NOT fabricating a SlackReaction.
    final path = SlackThread(
      workspace: workspace,
      channel: channel,
      threadTs: targetTs,
    );
    return (path, _raw(raw, channel, targetTs, workspace, userId: userId));
  }
  return (
    hit.path,
    SlackReaction(
      target: hit.id,
      emoji: emoji,
      by: SlackActorId.forWorkspace(workspaceId: workspace, userId: userId),
      ts: eventTs,
    ),
  );
}

/// Turns a [relay.SlackReactionRemoved] into a
/// `(SlackThread, Withdrawal<SlackReaction>)`, or null when the mirror has no
/// record of the target message or the reaction being undone.
///
/// Slack identifies the reaction indirectly by `(targetTs, reaction, user)`;
/// `Withdrawal<SlackReaction>` needs the exact `TurnId` of the original
/// `SlackReaction` node (is_shapes doctrine: a withdraw targets one node,
/// not an anchor). So the parser does two lookups: [locate] to resolve the
/// target message's id and mission, [findReaction] to resolve the specific
/// reaction node on that mission.
///
/// A null return is not an error — the mirror may be cold, or the original
/// reaction-added event may have been missed. The caller logs and drops.
(SlackThread, Withdrawal<SlackReaction>)? parseReactionRemovedToWithdraw(
  relay.SlackReactionRemoved event, {
  required SlackChannelTsLocate locate,
  required SlackReactionFinder findReaction,
}) {
  final workspace = event.workspace;
  final channel = event.channel;
  final userId = event.user;
  final emoji = event.reaction;
  final targetTs = event.targetTs;

  final target = locate(channel, targetTs);
  if (target == null) return null;
  final by = SlackActorId.forWorkspace(workspaceId: workspace, userId: userId);
  final reactionId = findReaction(target: target.id, emoji: emoji, by: by);
  if (reactionId == null) return null;
  return (target.path, Withdrawal<SlackReaction>(target: reactionId, by: by));
}

SlackEventRaw _raw(
  Map<String, Object?> raw,
  String channel,
  String anchor,
  String workspace, {
  String? userId,
}) {
  final slackEventType = raw['type'] is String
      ? raw['type'] as String
      : 'unknown';
  final ts = raw['event_ts'] is String
      ? raw['event_ts'] as String
      : (raw['ts'] is String ? raw['ts'] as String : anchor);
  final rawUser =
      userId ?? (raw['user'] is String ? raw['user'] as String : null);
  return SlackEventRaw(
    slackEventType: slackEventType,
    channel: channel,
    ts: ts,
    by: rawUser == null
        ? null
        : SlackActorId.forWorkspace(workspaceId: workspace, userId: rawUser),
    rawPayload: jsonEncode(raw),
  );
}
