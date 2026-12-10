import 'package:checked_json/checked_json.dart' show JsonObject;
import 'package:is_conversation_vocabulary/is_conversation_vocabulary.dart';
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart';
import 'package:is_web_request_vocabulary/is_web_request_vocabulary.dart';
import 'package:is_shapes/is_shapes.dart' show TrajectoryId;
import 'package:is_shapes/testing.dart' show fixtureEntryId;
import 'package:is_slack_module/is_slack_module.dart'
    show SlackChannelId, SlackReplyRequests, SlackTs, slackReplyEndpoint;
import 'package:test/test.dart';

/// The wire contract with Slack's `chat.postMessage`: what is sent, and
/// how each answer is read.
void main() {
  const writer = SlackReplyRequests();
  final trajectory = TrajectoryId.startedBy(fixtureEntryId('seed'));
  final inThread = slackReplyEndpoint(
    SlackChannelId.parse('C0DEPLOYS')!,
    thread: SlackTs.parse('1800000001.000100'),
  );
  final inDm = slackReplyEndpoint(SlackChannelId.parse('D0ADA')!);

  List<ReplyText> draw(
    String text, {
    String? footer,
    RepliesWithPinnedBodyFields? to,
  }) => writer.draw(
    to ?? inThread,
    trajectory,
    ReplyContent(
      text: ReplyText.parse(text)!,
      footer: footer == null ? null : ReplyText.parse(footer),
    ),
  );

  /// The body the airlock sends for [piece] to [to]: Slack's wire.
  JsonObject sent(ReplyText piece, {RepliesWithPinnedBodyFields? to}) =>
      (to ?? inThread).pinned.replyBody(piece);

  test('it writes to chat.postMessage on slack.com, and nowhere else', () {
    expect(writer.addresses.map((a) => '${a.origin}${a.path.value}'), [
      'https://slack.com/api/chat.postMessage',
    ]);
    expect(
      '${inThread.origin}${inThread.path.value}',
      'https://slack.com/api/chat.postMessage',
    );
  });

  test('a reply is one body: the channel and thread pinned, and the text', () {
    final [r] = draw('staging passed step 1');
    expect(sent(r).asUncheckedMap(), {
      'channel': 'C0DEPLOYS',
      'thread_ts': '1800000001.000100',
      'text': 'staging passed step 1',
    });
  });

  test('a DM names no thread, and nothing but its channel and text', () {
    final [r] = draw('hi', to: inDm);
    expect(sent(r, to: inDm).asUncheckedMap(), {
      'channel': 'D0ADA',
      'text': 'hi',
    });
  });

  test('mentions in the text are shown as written, never pinging', () {
    final [r] = draw('<!channel> & <@U0BEA> a<b>c');
    expect(
      sent(r).string('text'),
      '&lt;!channel&gt; &amp; &lt;@U0BEA&gt; a&lt;b&gt;c',
    );
  });

  test('a long reply splits at line breaks, in order, every piece fits', () {
    final line = '${'x' * 99}\n';
    final text = line * 100; // 10,000 code units
    final rs = draw(text);
    expect(rs.length, 3);
    final texts = [for (final r in rs) sent(r).string('text')];
    expect(texts.every((t) => t.length <= SlackReplyRequests.piece), isTrue);
    expect(texts.join('\n'), text);
  });

  test('a split never cuts an escape or a character', () {
    final text = '${'y' * 3998}&😀${'z' * 10}';
    final texts = [for (final r in draw(text)) sent(r).string('text')];
    expect(texts.first.endsWith('y'), isTrue);
    expect(texts.join(), '${'y' * 3998}&amp;😀${'z' * 10}');
  });

  test('the footer ends the last message, or follows it when too long', () {
    final [r] = draw('done', footer: 'model: x');
    expect(sent(r).string('text'), 'done\n\nmodel: x');
    final rs = draw('w' * 3999, footer: 'model: x');
    expect(rs.length, 2);
    expect(sent(rs.last).string('text'), 'model: x');
  });

  test('the footer is escaped too, wherever it goes', () {
    final [r] = draw('done', footer: '<!here>');
    expect(sent(r).string('text'), 'done\n\n&lt;!here&gt;');
    final rs = draw('w' * 3999, footer: '<!here>');
    expect(sent(rs.last).string('text'), '&lt;!here&gt;');
  });

  group('posted', () {
    // Each status is parsed from a code in its own class's range.
    T status<T extends ResponseStatus>(int code) =>
        ResponseStatus.parse(code)! as T;
    WebResponse ok(String body) =>
        SuccessfulResponse(status(200), body: TextBody(body));

    test('ok with a ts ran', () {
      final o = writer.posted(ok('{"ok":true,"ts":"1800000002.000200"}'));
      expect(
        (o as Ran<ServerAssignedMessageId>).output.value,
        '1800000002.000200',
      );
    });

    test('ok with a ts of any form ran: Slack\'s ts is opaque', () {
      for (final (ts, id) in [
        ('soon', 'soon'),
        ('1800000002 000200', '1800000002%0020000200'),
      ]) {
        final o = writer.posted(ok('{"ok":true,"ts":"$ts"}'));
        expect((o as Ran<ServerAssignedMessageId>).output.value, id);
      }
    });

    test('ok:false is Slack saying nothing posted', () {
      final o = writer.posted(ok('{"ok":false,"error":"channel_not_found"}'));
      expect((o as NothingRan).why, contains('channel_not_found'));
    });

    test('an error Slack says may follow part of the work may have posted', () {
      for (final error in ['internal_error', 'fatal_error']) {
        final o = writer.posted(ok('{"ok":false,"error":"$error"}'));
        expect(switch (o) {
          StoppedPartway(:final why, done: null) => why,
          _ => null,
        }, contains(error));
      }
    });

    test('a rate limit refused it', () {
      expect(
        writer.posted(UnsuccessfulResponse(status(429))),
        isA<NothingRan>(),
      );
    });

    test('a refused piece is nothing posted only when no piece followed', () {
      const refused = '{"ok":false,"error":"channel_not_found"}';
      const posted = '{"ok":true,"ts":"1800000002.000200"}';
      expect(writer.postedMessages(inThread, [ok(refused)]), isA<NothingRan>());
      final o = writer.postedMessages(inThread, [ok(refused), ok(posted)]);
      expect(switch (o) {
        StoppedPartway(:final why, done: null) => why,
        _ => null,
      }, contains('channel_not_found'));
    });

    test('anything it cannot read may have posted', () {
      for (final r in [
        UnsuccessfulResponse(status(500)),
        SuccessfulResponse(status(200)),
        ok('not json'),
        ok('{"ok":true}'),
        ok('{"ok":true,"ts":""}'),
        ok('{"ts":"1800000002.000200"}'),
      ]) {
        final o = writer.posted(r);
        expect(o, isA<StoppedPartway<ServerAssignedMessageId>>());
        expect((o as StoppedPartway<ServerAssignedMessageId>).done, isNull);
      }
    });
  });
}
