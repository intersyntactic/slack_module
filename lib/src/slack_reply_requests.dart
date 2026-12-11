import 'package:checked_json/checked_json.dart' show JsonObject;
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart'
    show NothingRan, Outcome, Ran, StoppedPartway;
import 'package:is_web_request_vocabulary/is_web_request_vocabulary.dart'
    show
        RedirectNotFollowedResponse,
        ResponseStatus,
        SuccessfulResponse,
        TextBody,
        UnsuccessfulResponse,
        WebResponse;
import 'package:is_airlock_api/is_airlock_api.dart'
    show WritesPinnedBodyReplyRequests;
import 'package:is_shapes/is_shapes.dart' show TrajectoryId;
import 'package:is_conversation_vocabulary/is_conversation_vocabulary.dart'
    show
        RepliesWithPinnedBodyFields,
        ReplyContent,
        ReplyText,
        ServerAssignedMessageId,
        SourceMessageId;
import 'package:is_web_address_vocabulary/is_web_address_vocabulary.dart'
    show Origin, WebPath;
import 'package:is_slack_relay/is_slack_relay.dart'
    show SlackChannelId, SlackTs;

import 'slack_id_segment.dart';
import 'slack_reply_endpoint.dart';

/// The text of each `chat.postMessage` that posts a reply in a Slack
/// conversation, and what each one posted. Pure: no token, no sending.
///
/// The text is escaped, so `<!channel>` or `<@U…>` in a reply is shown as
/// written and never pings anyone. A reply longer than [piece] is split
/// into several messages, at a line break where there is one, then a
/// space, and never inside an escape or a character. The footer ends the
/// last message, or is a message of its own when it won't fit there.
final class SlackReplyRequests implements WritesPinnedBodyReplyRequests {
  const SlackReplyRequests();

  /// The most UTF-16 code units one message carries: Slack's advice for a
  /// message's text, which it truncates far above this.
  static const piece = 4000;

  @override
  Set<({Origin origin, WebPath path})> get addresses => {
    (origin: slackReplyOrigin, path: slackPostMessagePath),
  };

  /// The text of each message that posts [content] in [to]'s conversation,
  /// in order. The airlock puts each in a body with [to]'s pinned fields
  /// and nothing else. Each is [content]'s text escaped (`&`, `<`, `>`), so
  /// it differs from the decided text where the decided text would have
  /// mentioned someone or the channel: escaping only takes that power away.
  /// A piece that [ReplyText.parse] calls blank (whitespace or format
  /// characters such as U+200B only) is not sent, so the only other text
  /// lost is text nobody can see.
  @override
  List<ReplyText> draw(
    RepliesWithPinnedBodyFields to,
    TrajectoryId trajectory,
    ReplyContent content,
  ) {
    final pieces = _split(_escaped(content.text.value));
    if (content.footer case final footer?) {
      final last = '${pieces.last}\n\n${_escaped(footer.value)}';
      if (last.length <= piece) {
        pieces.last = last;
      } else {
        pieces.addAll(_split(_escaped(footer.value)));
      }
    }
    // _split keeps no blank piece and a footer only adds text, so none drops.
    return [for (final text in pieces) ?ReplyText.parse(text)];
  }

  /// [Ran] with the message's id, its ts as a [SlackIdSegment], which every
  /// ts Slack issues today is unchanged by.
  @override
  Outcome<ServerAssignedMessageId> posted(WebResponse response) =>
      switch (_postedTs(response)) {
        Ran(output: final ts) => switch (ServerAssignedMessageId.parse(
          '${SlackIdSegment.ofTs(ts)}',
        )) {
          final id? => Ran(id),
          null => const StoppedPartway(why: _unnamed, done: null),
        },
        NothingRan(:final why) => NothingRan(why),
        StoppedPartway(:final why) => StoppedPartway(why: why, done: null),
      };

  /// Why a message Slack posted has no id: its ts is too long to name it by.
  static const _unnamed =
      'Slack posted the message with a ts too long to '
      'name it by';

  /// What [response] says was posted: the ts Slack gave the message.
  static Outcome<SlackTs> _postedTs(WebResponse response) => switch (response) {
    // Slack's rate limit refuses the request before reading it.
    UnsuccessfulResponse(
      status: ResponseStatus(code: 429),
      refusedBecause: final why,
    ) =>
      NothingRan('Slack rate-limited the message: ${why ?? '429'}'),
    SuccessfulResponse(:final status, body: TextBody(:final text)) =>
      switch (_SlackAnswer.parse(text)) {
        _Posted(:final ts) => Ran(ts),
        _Refused(:final error) => NothingRan('Slack refused: $error'),
        _FailedPartway(:final error) => StoppedPartway(
          why: 'Slack answered ${error.wire}, so the message may have posted',
          done: null,
        ),
        null => StoppedPartway(
          why: 'Slack answered $status with no answer to read',
          done: null,
        ),
      },
    SuccessfulResponse(:final status) => StoppedPartway(
      why: 'Slack answered $status with no body kept',
      done: null,
    ),
    UnsuccessfulResponse(:final status, refusedBecause: final why) =>
      StoppedPartway(
        why:
            'Slack answered $status${why == null ? '' : ': $why'}, so the '
            'message may have posted',
        done: null,
      ),
    RedirectNotFollowedResponse(:final status) => StoppedPartway(
      why: 'Slack answered $status, a redirect, so the message may have posted',
      done: null,
    ),
  };

  /// What a reply to [to] posted, from the [responses] to its requests in
  /// the order [draw] wrote them: [Ran] with each message's id, as
  /// [slackSourceMessageId] writes it, so a later reaction on one names
  /// the same id. [NothingRan] when Slack says the first posted nothing and
  /// no piece was sent after it, or there was no response at all.
  /// [StoppedPartway] otherwise, with `done` the ids of the messages posted
  /// before the first that didn't, null when none is.
  Outcome<List<SourceMessageId>> postedMessages(
    RepliesWithPinnedBodyFields to,
    List<WebResponse> responses,
  ) {
    final channel = SlackChannelId.parse(
      to.pinned.pinned(slackChannelField) ?? '',
    );
    if (channel == null) {
      return const StoppedPartway(
        why: 'the reply endpoint names no Slack channel',
        done: null,
      );
    }
    if (responses.isEmpty) return const NothingRan('no request was sent');
    final ids = <SourceMessageId>[];
    Outcome<List<SourceMessageId>> stopped(String why) =>
        StoppedPartway(why: why, done: ids.isEmpty ? null : ids);
    for (final (i, response) in responses.indexed) {
      switch (_postedTs(response)) {
        case Ran(output: final ts):
          final id = slackSourceMessageId(channel, ts);
          if (id == null) return stopped(_unnamed);
          ids.add(id);
        // A response after this one means a later piece was sent, and may
        // have posted.
        case NothingRan(:final why):
          final last = i == responses.length - 1;
          return ids.isEmpty && last ? NothingRan(why) : stopped(why);
        case StoppedPartway(:final why):
          return stopped(why);
      }
    }
    return Ran(ids);
  }

  /// [text] with Slack's three control characters escaped, as Slack asks.
  static String _escaped(String text) => text
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;');

  /// [text] in pieces of at most [piece] code units, none of them blank as
  /// [ReplyText.parse] means it.
  static List<String> _split(String text) {
    final pieces = <String>[];
    var rest = text;
    while (rest.length > piece) {
      final cut = _cutIn(rest);
      pieces.add(rest.substring(0, cut));
      rest = rest.substring(cut);
      if (rest.startsWith('\n')) rest = rest.substring(1);
    }
    pieces.add(rest);
    return [
      for (final p in pieces)
        if (ReplyText.parse(p) != null) p,
    ];
  }

  /// Where to end the first piece of [text], which is longer than [piece].
  static int _cutIn(String text) {
    final head = text.substring(0, piece);
    var cut = head.lastIndexOf('\n');
    if (cut < piece ~/ 2) cut = head.lastIndexOf(' ');
    if (cut < piece ~/ 2) cut = piece;
    // Not inside an escape such as `&amp;`.
    final amp = text.lastIndexOf('&', cut - 1);
    if (amp >= 0 && amp > cut - 5 && !text.substring(amp, cut).contains(';')) {
      cut = amp;
    }
    // Not between the two halves of a surrogate pair.
    final before = text.codeUnitAt(cut - 1);
    if (before >= 0xD800 && before <= 0xDBFF) cut -= 1;
    return cut;
  }
}

/// What Slack's answer to `chat.postMessage` says, read once from its body.
sealed class _SlackAnswer {
  const _SlackAnswer();

  /// [body] as Slack's answer; null when it is no answer Slack gives, so
  /// whether the message posted can't be told.
  static _SlackAnswer? parse(String body) {
    try {
      final answer = JsonObject.decode(body);
      if (!answer.boolean('ok')) {
        final error = answer.stringOrNull('error');
        return switch (_ErrorAfterPartOfTheWork.parse(error)) {
          final partway? => _FailedPartway(partway),
          null => _Refused(error ?? 'no error named'),
        };
      }
      return switch (SlackTs.parse(answer.stringOrNull('ts') ?? '')) {
        final ts? => _Posted(ts),
        null => null,
      };
    } on FormatException {
      return null;
    }
  }
}

final class _Posted extends _SlackAnswer {
  const _Posted(this.ts);
  final SlackTs ts;
}

/// Slack said no, and posted nothing.
final class _Refused extends _SlackAnswer {
  const _Refused(this.error);
  final String error;
}

/// Slack said no with an error it documents as possibly coming after part
/// of the work was done, so the message may have posted.
final class _FailedPartway extends _SlackAnswer {
  const _FailedPartway(this.error);
  final _ErrorAfterPartOfTheWork error;
}

/// The `chat.postMessage` errors Slack documents with "It's possible some
/// aspect of the operation succeeded before the error was raised."
enum _ErrorAfterPartOfTheWork {
  internalError('internal_error'),
  fatalError('fatal_error');

  const _ErrorAfterPartOfTheWork(this.wire);

  /// The error as Slack writes it.
  final String wire;

  /// The case Slack writes as [error]; null when it is none of them.
  static _ErrorAfterPartOfTheWork? parse(String? error) =>
      values.where((e) => e.wire == error).firstOrNull;
}
