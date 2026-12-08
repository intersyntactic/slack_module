/// Slack-sourced [ActorId]s: `slack:`, the authority's kind and id, then the
/// member's kind and id, joined by `/`, such as
/// `slack:workspace/T0TEAM/user/U0ADA` or
/// `slack:enterprise/E0ORG/bot/B0HOOK`.
///
/// The authority owns the id namespace: an ordinary workspace, or an
/// Enterprise Grid org, where a person's identity lives at the org, so one
/// person has one actor id whichever workspace an event came through. Both
/// kinds are written out because Slack's ids are opaque: nothing in a
/// workspace id or a user id says which kind it is, so two kinds with the
/// same characters must still give two actors. Each id is a
/// [SlackIdSegment], so none holds a `/`.
///
/// Every Slack-authored `ActorId` the module produces goes through here.
library;

import 'package:is_shapes/is_shapes.dart';
import 'package:is_slack_relay/is_slack_relay.dart'
    show SlackBotId, SlackEnterpriseId, SlackUserId, SlackWorkspaceId;

import 'slack_id_segment.dart';

/// Who an actor id names inside its workspace or org: a user, person or bot
/// user alike, or a bot by its bot id, for a webhook's post that names no
/// user.
sealed class SlackMember {
  const SlackMember();
}

/// A Slack user, a person or a bot user.
final class SlackUserMember extends SlackMember {
  const SlackUserMember(this.id);
  final SlackUserId id;
}

/// A bot known only by its bot id.
final class SlackBotMember extends SlackMember {
  const SlackBotMember(this.id);
  final SlackBotId id;
}

final class SlackActorId {
  const SlackActorId._();

  /// [member] of an ordinary (non-Grid) workspace. [workspaceId] is Slack's
  /// `team_id` payload field. Null when the actor id grammar refuses it.
  static ActorId? forWorkspace({
    required SlackWorkspaceId workspaceId,
    required SlackMember member,
  }) => _of('workspace/${SlackIdSegment.ofWorkspace(workspaceId)}', member);

  /// [member] of an Enterprise Grid org. [enterpriseId] is Slack's
  /// `enterprise_id` payload field. Use this instead of [forWorkspace]
  /// whenever the event carries an `enterprise_id`. Null when the actor id
  /// grammar refuses it.
  static ActorId? forGrid({
    required SlackEnterpriseId enterpriseId,
    required SlackMember member,
  }) => _of('enterprise/${SlackIdSegment.ofEnterprise(enterpriseId)}', member);

  static ActorId? _of(String authority, SlackMember member) {
    final memberPath = switch (member) {
      SlackUserMember(:final id) => 'user/${SlackIdSegment.ofUser(id)}',
      SlackBotMember(:final id) => 'bot/${SlackIdSegment.ofBot(id)}',
    };
    return ActorId.parse('slack:$authority/$memberPath');
  }
}
