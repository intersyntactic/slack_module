/// Helpers that mint Slack-sourced [ActorId]s in the format ruled by Nick on
/// 2026-11-06: `slack:<workspace_id>/<user_id>` for ordinary workspaces,
/// `slack:<enterprise_id>/<user_id>` for Enterprise Grid orgs. The authority
/// (workspace or enterprise) sits before the `/` because it owns the
/// id-namespace. In Grid, user identity lives at the enterprise level, so
/// using workspace id there would give one person different actor ids
/// depending on which workspace the event came through.
///
/// Every Slack-authored `ActorId` the module produces goes through here, so
/// the grammar is enforced in exactly one place — before `ActorId.parse` sees
/// the string.
library;

import 'package:is_shapes/is_shapes.dart';
import 'package:is_slack_relay/is_slack_relay.dart'
    show SlackBotId, SlackEnterpriseId, SlackUserId, SlackWorkspaceId;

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

  @override
  String toString() => '$id';
}

/// A bot known only by its bot id.
final class SlackBotMember extends SlackMember {
  const SlackBotMember(this.id);
  final SlackBotId id;

  @override
  String toString() => '$id';
}

final class SlackActorId {
  const SlackActorId._();

  /// [member] of an ordinary (non-Grid) workspace. [workspaceId] is Slack's
  /// `team_id` payload field. Null when Slack's ids hold a character an
  /// actor id can't, such as a space: Slack's ids are opaque, so it can.
  static ActorId? forWorkspace({
    required SlackWorkspaceId workspaceId,
    required SlackMember member,
  }) => ActorId.parse('slack:$workspaceId/$member');

  /// [member] of an Enterprise Grid org. [enterpriseId] is Slack's
  /// `enterprise_id` payload field. Use this instead of [forWorkspace]
  /// whenever the event carries an `enterprise_id`. Null as for
  /// [forWorkspace].
  static ActorId? forGrid({
    required SlackEnterpriseId enterpriseId,
    required SlackMember member,
  }) => ActorId.parse('slack:$enterpriseId/$member');
}
