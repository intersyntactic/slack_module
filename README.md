# is_slack_module

Slack for intersyntactic. A message in Slack can start or join a conversation
with an agent, a ✅ or ❌ on the agent's message is a verdict, and the agent's
reply goes back to the thread it came from.

A module, by intersyntactic's own shape: it depends on intersyntactic's
packages, and nothing in the core depends on it.

## How a message travels

```
Slack ──▶ slack_relay ──▶ logbook ──▶ docking station ──▶ trajectory ──▶ airlock ──▶ Slack
          (verifies,       (records     (runs this          (the agent      (grants the
           records the      every        package's           loop's turn)    reply; this
           raw delivery)    delivery)    SlackEventTranslator)               package draws it)
```

- `SlackEventTranslator` reads each delivery the relay recorded and says what it is
  in the docking station's terms: something said (and whether it's for the agent),
  a verdict on a message the agent showed, or nothing to admit. It decides and sends
  nothing.
- `slackReplyEndpoint` says where a reply may go: `chat.postMessage` with the
  channel and thread pinned and the text in `text`. The airlock builds each
  request from those fields and nothing else, so no reply can be aimed anywhere else.
- `SlackReplyRequests`, also run as the `slack-reply-drawing` program, splits a
  granted reply into the text of each message, escaped so it pings no one, and
  reads back what each one posted.

Credentials live with the airlock's drivers, not here.

## Running the tests

```
dart pub get
dart analyze --fatal-infos
dart test
```

Releases are tagged `is_slack_module-v<version>`; the package isn't on pub.dev.
