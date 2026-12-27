# minecraft-slack-bridge

A little tool that lets us know in Slack whenever someone plays on the
Minecraft server, and bridges the chat.

## How it works

This is all very eventually-consistent.

The bridge has two modes for the players. The chat comes from the server log
in the two modes.

- RCON mode, the default. It tails the server log for joins and leaves, and
  polls the player list over RCON every few seconds to catch what the log
  missed. The server has one answer buffer for all RCON clients, so the bridge
  accepts only an answer that has the full form of a list.
- Management mode. It connects to the [Minecraft Server Management
  Protocol][msmp] of the server (Minecraft 1.21.9 and later), which is
  JSON-RPC 2.0 over a WebSocket. It asks for the player list at each
  connection and every 30 seconds, and the server sends a notification for
  each join and leave. The joins and leaves of the log are not used. No other
  client can change these answers.

In management mode, a lost connection changes nothing at first. The bridge
connects again after 1 second, then 2, up to 30. The names get their
strikethrough when the server says that it stops, or when the connection
stays away for 1 minute.

[msmp]: https://minecraft.wiki/w/Minecraft_Server_Management_Protocol

- When the first player joins, it posts a message on Slack.
- When players join or leave, it updates the message with the names of the
  players. A name gets a strikethrough when the player leaves.
- When the server stops, it strikes through all the names. Whether the
  server is up is a job for the monitoring, not for Slack.
- Each chat line of the game goes as a reply in the thread of that message, as
  the player with their avatar.
- Each reply in that thread goes to the game, for the Slack users of the
  mapping. Messages elsewhere in the channel stay out.

The server gets at most one new message a day. The later sessions of the day
update that message, so the channel stays quiet. A session that runs over
midnight keeps the message it started with. A restart of the bridge in the
middle of the day posts a fresh message.

NOTE: If the message doesn't show up, check that the bot is invited to the
channel.

## Commands

A message in the channel that starts with one of these is a command. The
answer goes in the thread of that message.

- `!status`: the players, the version, the tick rate and the uptime of the
  server.
- `!help`: the list of the commands.

Each Slack user gets one command in five seconds. A command is not relayed
to the game.

## Configuration

The NixOS module in `nixos-module.nix` sets this up. The Go program reads:

- `SLACK_BOT_TOKEN_FILE`: the token of the Slack bot (xoxb-…).
- `SLACK_APP_TOKEN_FILE`: the app-level token for Socket Mode (xapp-…).
- `SLACK_CHANNEL_ID`: the channel of the presence message.
- `USER_MAPPING_FILE`: JSON that maps Slack user IDs to Minecraft names.
- `RCON_HOST`, `RCON_PORT`, `RCON_PASSWORD_FILE`: the RCON of the server. The
  chat from Slack and the tick rate of `!status` always go through it.
- `MANAGEMENT_HOST`, `MANAGEMENT_PORT`, `MANAGEMENT_SECRET_FILE`: the
  management server. Set them for the management mode. The bridge connects
  with `ws://`, without TLS, so the host must be loopback.
- `MINECRAFT_LOG_PATH`: the `latest.log` of the server.

The module option `services.numcraft.management.enable` sets the management
mode for the server and the bridge. The machine makes a random secret of 40
letters and digits at the first start, and keeps it in
`/var/lib/numcraft-management/secret`, which only root can read. The two
units get it as a systemd credential. To use your own secret, set
`management.secretFile` to the path of a file with 40 letters and digits.
`management.port` is 25585 by default. `numcraft-install` then adds this to
`server.properties`:

```properties
management-server-enabled=true
management-server-host=127.0.0.1
management-server-port=25585
management-server-secret=<the content of the file>
management-server-tls-enabled=false
```

TLS is off because the listener is on loopback only, and the firewall does
not open the port.

The bot needs the `chat:write` and `chat:write.customize` scopes, and the
`message.channels` event in Socket Mode.

## Development

```console
$ CGO_ENABLED=0 go test ./...
$ nix build .#slack-bridge
```
