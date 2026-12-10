import 'dart:typed_data';

import 'package:is_annotation_shapes/is_annotation_shapes.dart'
    show ApprovedVerdict, HeldOffVerdict, VerdictOnShownMessage;
import 'package:is_conversation_vocabulary/is_conversation_vocabulary.dart'
    show
        AddressInExternalSystem,
        ConversationKind,
        RepliesWithPinnedBodyFields,
        UserSaid;
import 'package:is_docking_station_api/is_docking_station_api.dart';
import 'package:is_relayed_event_vocabulary/is_relayed_event_vocabulary.dart'
    show EventKey, RelayedEvent, RelayedEventSource;
import 'package:is_shapes/is_shapes.dart' show ActorId;
import 'package:is_slack_relay/is_slack_relay.dart' as relay;

import 'slack_actor_id.dart';
import 'slack_id_segment.dart';
import 'slack_reply_endpoint.dart';

/// The Slack module's translator, for the docking station: what each event
/// the Slack relay recorded is, in the docking station's terms, in the
/// logbook's order. It describes and decides nothing.
///
/// - A message from a person, or from a bot that isn't ours, such as CI
///   posting a deploy, is [MessageSaid], with the [ConversationKind] of the
///   conversation it was said in and whether it is for our bot. A mention
///   arrives twice, as `app_mention` and as `message`; only the `message`
///   is admitted, since `app_mention` names no channel type and so no kind.
/// - A message from our own bot, the user Slack delivered the event for, is
///   [NothingToAdmit], but when it is something said, not a join or a topic
///   change, it is remembered as shown, so a reaction on it can be a
///   verdict. A bot's message when Slack named no user it was
///   delivered for is [NothingToAdmit] too: it may be ours, and admitting
///   our own replies would feed the agent its own words.
/// - ✅ or ✔️ on our bot's message, from anyone but our bot, is
///   [ShownMessageJudged] approved; ❌ is held off. Our bot's own reaction,
///   such as one it seeds for people to click, is no verdict. Any other
///   reaction, a reaction removed, an edit, a delete and a slash command are
///   [NothingToAdmit] for now.
///
/// Addresses: in a channel or a group DM each thread is its own address,
/// `slack:<channel>/<thread ts>`, sitting inside the channel's,
/// `slack:<channel>`. A DM with one person is one address, `slack:<channel>`,
/// inside none. Channel ids are global in Slack, so no workspace is in an
/// address.
///
/// Replies go to [slackReplyEndpoint]: the event's channel, and its thread,
/// which for a top-level post is the post itself. A DM with one person has
/// no thread.
final class SlackEventTranslator
    implements TranslatesRelayedEvents<SlackEventTranslatorState> {
  const SlackEventTranslator({this.read = relay.readSlackDelivery});

  /// The relay's read of one recorded delivery's bytes, the same one its
  /// gate runs after checking the signature.
  final relay.SlackDelivery Function(Uint8List bytes) read;

  @override
  RelayedEventSource get source => relay.slackEventSource;

  @override
  SlackEventTranslatorState get start => SlackEventTranslatorState.empty;

  /// [EventUnreadable] for bytes the relay reads as no delivery Slack sends.
  /// Slack's wire names no version, so no event is [TranslatorBehindRelay].
  @override
  StepTaken<SlackEventTranslatorState> step(
    SlackEventTranslatorState state,
    RelayedEvent recorded,
  ) {
    switch (read(recorded.bytes)) {
      case relay.SlackDeliveredEvent(:final event):
        final next = state.learnt(event);
        return EventTranslated(
          next,
          _translate(event, next) ?? const NothingToAdmit(),
        );
      case relay.SlackMalformed():
        return const EventUnreadable();
      case relay.SlackDeliveredInteraction() ||
          relay.SlackHandshake() ||
          relay.SlackNotCovered():
        return EventTranslated(state, const NothingToAdmit());
    }
  }

  static TranslatedEvent? _translate(
    relay.SlackEvent event,
    SlackEventTranslatorState state,
  ) {
    // From here, an id too long for the vocabulary refuses the whole event.
    final bot = event.deliveredForUser;
    final addressedTo = bot == null
        ? null
        : _actor(event, SlackUserMember(bot));
    if (bot != null && addressedTo == null) return null;
    switch (event) {
      case relay.SlackMessage(mention: true):
        return null;
      case relay.SlackMessage():
        if (_SlackSender.of(event) case _OtherSender(:final id)) {
          final ts = event.eventTs;
          if (ts == null || !_isSaid(event.subtype)) {
            return null;
          }
          final text = _withoutMentionOf(
            event.deliveredForUser,
            event.text ?? '',
          );
          if (text.isEmpty) return null;
          if ((
                _SlackPlace.of(event),
                _key('message', [SlackIdSegment.ofTs(ts)]),
                _actor(event, id),
                slackSourceMessageId(event.channel, ts),
              )
              case (final place?, final key?, final author?, final source?)) {
            return MessageSaid(
              addressInExternalSystem: place.address,
              containingAddress: place.containing,
              addressedTo: addressedTo,
              replyEndpoint: place.reply,
              conversationKind: _kindOf(event.channelType),
              forTheAgent: _whetherForTheAgent(event, place, state),
              key: key,
              node: UserSaid(author: author, source: source, text: text),
            );
          }
        }
        return null;
      case relay.SlackReactionAdded():
        final shown = state._shown[(event.channel, event.targetTs)];
        final verdict = SlackVerdictReaction.parse(event.reaction)?.verdict;
        final byOurBot = switch (event.deliveredForUser) {
          final bot? => event.user == bot,
          // No one named the delivery's recipient, so it may be ours.
          null => true,
        };
        if (byOurBot || shown == null || verdict == null) return null;
        if ((
              _actor(event, SlackUserMember(event.user)),
              _key('reaction', [
                SlackIdSegment.ofTs(event.targetTs),
                SlackIdSegment.ofUser(event.user),
                SlackIdSegment.ofTs(event.eventTs),
              ]),
              slackSourceMessageId(event.channel, event.targetTs),
            )
            case (final from?, final key?, final to?)) {
          return ShownMessageJudged(
            addressInExternalSystem: shown.address,
            containingAddress: shown.containing,
            addressedTo: addressedTo,
            replyEndpoint: shown.reply,
            from: from,
            key: key,
            to: to,
            verdict: verdict,
          );
        }
        return null;
      case relay.SlackMessageEdited() ||
          relay.SlackMessageDeleted() ||
          relay.SlackReactionRemoved() ||
          relay.SlackCommand():
        return null;
    }
  }

  /// Whether [m], said at [place], is for our bot. Slack delivers every
  /// message in a conversation the bot is in, so outside a DM it is for the
  /// bot only when it mentions it anywhere in its text, or is in a thread
  /// our bot has posted in, its own top-level post's included. Not known
  /// when the channel type isn't, since it may be a DM, or when Slack named
  /// no bot to look for a mention of.
  static WhetherForTheAgent _whetherForTheAgent(
    relay.SlackMessage m,
    _SlackPlace place,
    SlackEventTranslatorState state,
  ) {
    if (_kindOf(m.channelType) == ConversationKind.oneToOne) {
      return WhetherForTheAgent.everyMessageHereIsForTheAgent;
    }
    if (m.deliveredForUser case final bot?
        when RegExp('<@${RegExp.escape('$bot')}(\\|[^>]*)?>')
            .hasMatch(m.text ?? '')) {
      return WhetherForTheAgent.mentionsTheAgent;
    }
    if (state._threadsPostedIn[place.address] != null) {
      return WhetherForTheAgent.repliesToTheAgent;
    }
    if (m.channelType == null || m.deliveredForUser == null) {
      return WhetherForTheAgent.notKnown;
    }
    return WhetherForTheAgent.neitherMentionsNorRepliesToTheAgent;
  }

  /// The kind of conversation Slack's channel type names; [type] is null
  /// for one the relay doesn't name.
  static ConversationKind _kindOf(relay.SlackChannelType? type) =>
      switch (type) {
        relay.SlackChannelType.channel => ConversationKind.publicChannel,
        relay.SlackChannelType.group => ConversationKind.privateChannel,
        // The app's Messages tab is a DM between one person and our bot.
        relay.SlackChannelType.im ||
        relay.SlackChannelType.appHome => ConversationKind.oneToOne,
        relay.SlackChannelType.mpim => ConversationKind.groupChat,
        null => ConversationKind.notKnown,
      };

  /// A plain message, a `/me`, a thread reply also sent to the channel, a
  /// message with a file, or a bot's post: something said. A join and the
  /// rest are not; edits and deletes are events of their own. Every case is
  /// named, so a subtype the relay adds fails to compile here rather than go
  /// quietly unsaid.
  static bool _isSaid(relay.SlackMessageSubtype? subtype) => switch (subtype) {
    null ||
    relay.SlackMessageSubtype.meMessage ||
    relay.SlackMessageSubtype.threadBroadcast ||
    relay.SlackMessageSubtype.fileShare ||
    relay.SlackMessageSubtype.botMessage => true,
    relay.SlackMessageSubtype.messageReplied ||
    relay.SlackMessageSubtype.channelJoin ||
    relay.SlackMessageSubtype.channelLeave ||
    relay.SlackMessageSubtype.channelTopic ||
    relay.SlackMessageSubtype.channelPurpose ||
    relay.SlackMessageSubtype.channelName ||
    relay.SlackMessageSubtype.channelArchive ||
    relay.SlackMessageSubtype.channelUnarchive ||
    relay.SlackMessageSubtype.channelConvertToPrivate ||
    relay.SlackMessageSubtype.channelConvertToPublic ||
    relay.SlackMessageSubtype.channelPostingPermissions ||
    relay.SlackMessageSubtype.groupJoin ||
    relay.SlackMessageSubtype.groupLeave ||
    relay.SlackMessageSubtype.groupTopic ||
    relay.SlackMessageSubtype.groupPurpose ||
    relay.SlackMessageSubtype.groupName ||
    relay.SlackMessageSubtype.groupArchive ||
    relay.SlackMessageSubtype.groupUnarchive ||
    relay.SlackMessageSubtype.pinnedItem ||
    relay.SlackMessageSubtype.unpinnedItem ||
    relay.SlackMessageSubtype.reminderAdd ||
    relay.SlackMessageSubtype.ekmAccessDenied ||
    relay.SlackMessageSubtype.assistantAppThread ||
    relay.SlackMessageSubtype.huddleThread ||
    relay.SlackMessageSubtype.unnamed => false,
  };

  /// The event key of [kind] then [ids], joined by `:`; null when the event
  /// key grammar refuses it.
  static EventKey? _key(String kind, List<SlackIdSegment> ids) =>
      EventKey.parse([kind, ...ids].join(':'));

  /// [member] in [event]'s workspace, or its Enterprise Grid org when it has
  /// one; null when the actor id grammar refuses it.
  static ActorId? _actor(relay.SlackEvent event, SlackMember member) =>
      switch (event.enterprise) {
        final org? => SlackActorId.forGrid(enterpriseId: org, member: member),
        null => SlackActorId.forWorkspace(
          workspaceId: event.workspace,
          member: member,
        ),
      };

  /// [text] without [bot]'s mention at its start, `<@U…>` or `<@U…|name>`.
  /// Anyone else's mention stays: it says who the message is for.
  static String _withoutMentionOf(relay.SlackUserId? bot, String text) =>
      switch (bot) {
        final bot? => text.replaceFirst(
          RegExp('^\\s*<@${RegExp.escape('$bot')}(\\|[^>]*)?>\\s*'),
          '',
        ),
        null => text,
      }.trim();
}

/// Who sent a message: our own bot, a bot that may be ours, or someone
/// else, a person or another bot, by the id they're named by.
sealed class _SlackSender {
  const _SlackSender();

  static _SlackSender? of(relay.SlackMessage m) {
    final (user, bot, ours) = (m.user, m.botId, m.deliveredForUser);
    // Before the bot id: our bot's post is ours whether Slack sent one.
    if (ours != null && user == ours) return const _OurBot();
    if (bot == null) {
      return user == null ? null : _OtherSender(SlackUserMember(user));
    }
    if (ours == null) return const _MaybeOurBot();
    return _OtherSender(switch (user) {
      final user? => SlackUserMember(user),
      // A webhook post names no user; its bot id is all there is.
      null => SlackBotMember(bot),
    });
  }
}

final class _OurBot extends _SlackSender {
  const _OurBot();
}

final class _MaybeOurBot extends _SlackSender {
  const _MaybeOurBot();
}

final class _OtherSender extends _SlackSender {
  const _OtherSender(this.id);
  final SlackMember id;
}

/// The reactions read as a verdict on something our bot showed.
enum SlackVerdictReaction {
  whiteCheckMark('white_check_mark', ApprovedVerdict()),
  heavyCheckMark('heavy_check_mark', ApprovedVerdict()),
  x('x', HeldOffVerdict());

  const SlackVerdictReaction(this.emoji, this.verdict);

  /// The emoji's name as Slack sends it, without colons.
  final String emoji;

  final VerdictOnShownMessage verdict;

  /// [name] as Slack sent it, skin tone and all; null for any other emoji.
  static SlackVerdictReaction? parse(relay.SlackReactionName name) {
    final base = '$name'.split('::').first;
    for (final r in values) {
      if (r.emoji == base) return r;
    }
    return null;
  }
}

/// Where a message sits: its address, the one that address sits in, and
/// where a reply to it goes.
final class _SlackPlace {
  const _SlackPlace(this.address, this.containing, this.reply);

  final AddressInExternalSystem address;
  final AddressInExternalSystem? containing;
  final RepliesWithPinnedBodyFields reply;

  /// A DM with one person, the app's Messages tab included, is one address;
  /// anywhere else, a group DM included, each thread is one, inside its
  /// channel. Null when the address grammar refuses an address.
  static _SlackPlace? of(relay.SlackMessage m) {
    final channelSegment = SlackIdSegment.ofChannel(m.channel);
    final channel = _address([channelSegment]);
    if (channel == null) return null;
    if (m.channelType
        case relay.SlackChannelType.im || relay.SlackChannelType.appHome) {
      return _SlackPlace(channel, null, slackReplyEndpoint(m.channel));
    }
    return switch (_address([
      channelSegment,
      SlackIdSegment.ofTs(m.threadTs),
    ])) {
      final thread? => _SlackPlace(
        thread,
        channel,
        slackReplyEndpoint(m.channel, thread: m.threadTs),
      ),
      null => null,
    };
  }

  /// `slack:` and [ids], joined by `/`.
  static AddressInExternalSystem? _address(List<SlackIdSegment> ids) =>
      AddressInExternalSystem.parse('slack:${ids.join('/')}');
}

/// What the Slack translator carries from one event to the next: our bot's
/// messages, by channel and ts, with where each sits.
///
/// Never changed: [learnt] gives a new one when there is something new.
final class SlackEventTranslatorState {
  const SlackEventTranslatorState._(this._shown, this._threadsPostedIn);

  /// Before any event.
  static const empty = SlackEventTranslatorState._(
    _UnchangeableMap._([]),
    _UnchangeableMap._([]),
  );

  final _UnchangeableMap<(relay.SlackChannelId, relay.SlackTs), _SlackPlace>
  _shown;

  /// The addresses of the threads our bot has posted in, its own top-level
  /// posts' included, since each anchors a thread.
  final _UnchangeableMap<AddressInExternalSystem, ()> _threadsPostedIn;

  /// This, with [event] remembered when it is something our bot said; a
  /// join, a topic change and the rest are not, so a reaction on one is no
  /// verdict.
  SlackEventTranslatorState learnt(relay.SlackEvent event) {
    if (event case relay.SlackMessage(:final eventTs?)
        when _SlackSender.of(event) is _OurBot &&
            SlackEventTranslator._isSaid(event.subtype)) {
      final place = _SlackPlace.of(event);
      if (place == null) return this;
      return SlackEventTranslatorState._(
        _shown.adding((event.channel, eventTs), place),
        _threadsPostedIn.adding(place.address, ()),
      );
    }
    return this;
  }
}

/// A map no one can change, where [adding] an entry shares the entries
/// already here instead of copying them all.
///
/// The entries sit in maps, oldest and largest first, each larger than the
/// next; adding puts the entry in a map of its own, then merges it into the
/// one before while that one is no larger, the way a binary counter
/// carries. Over n adds each entry is copied about log n times, and a
/// lookup reads about log n maps.
final class _UnchangeableMap<K, V extends Object> {
  const _UnchangeableMap._(this._maps);

  final List<Map<K, V>> _maps;

  /// The value at [key], the newest when it was added more than once.
  V? operator [](K key) {
    for (final map in _maps.reversed) {
      if (map[key] case final value?) return value;
    }
    return null;
  }

  /// This, with [value] at [key].
  _UnchangeableMap<K, V> adding(K key, V value) {
    final maps = [..._maps];
    var newest = <K, V>{key: value};
    while (maps.isNotEmpty && maps.last.length <= newest.length) {
      newest = {...maps.removeLast(), ...newest};
    }
    return _UnchangeableMap._(
      List.unmodifiable([...maps, Map<K, V>.unmodifiable(newest)]),
    );
  }
}
