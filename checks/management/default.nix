# The Minecraft Server Management Protocol of the real server, and the Slack
# bridge that gets the players from it.
{ pkgs, self }:
let
  inherit (pkgs) lib;
  minecraftVersion = (lib.importTOML ../../minecraft.toml).neoforge.minecraft_version;
  rconSecret = "test-secret";
  secret = "0123456789abcdefghijABCDEFGHIJ0123456789";
  file = text: "${pkgs.writeText "secret" text}";
in
pkgs.testers.runNixOSTest {
  name = "management";

  nodes.server = {
    imports = [ self.nixosModules.default ];
    services.numcraft = {
      enable = true;
      slackChannelId = "C000000000";
      slackUserMapping = { };
      rconPasswordFile = file rconSecret;
      slackBotTokenFile = file rconSecret;
      slackAppTokenFile = file rconSecret;
      management = {
        enable = true;
        secretFile = file secret;
      };
    };
    environment.systemPackages = [ pkgs.websocat ];
    virtualisation.memorySize = 4096;
    virtualisation.cores = 2;
  };

  nodes.client = { };

  testScript = ''
    import json

    start_all()
    server.wait_for_unit("minecraft-server.service")
    server.wait_for_open_port(25585)

    def call(method, secret="${secret}"):
        request = json.dumps({"jsonrpc": "2.0", "id": 7, "method": method})
        out = server.succeed(
            f"echo '{request}' | websocat -n1 --header='Authorization: Bearer {secret}' ws://127.0.0.1:25585 2>&1 || true"
        )
        print(method, out)
        return out

    def result(method):
        answer = json.loads(call(method))
        assert answer["id"] == 7 and "error" not in answer, answer
        return answer["result"]

    schema = result("rpc.discover")
    methods = [m["name"] for m in schema["methods"]]
    for name in [
        "minecraft:players",
        "minecraft:server/status",
        "minecraft:serversettings/max_players",
        "minecraft:notification/players/joined",
        "minecraft:notification/players/left",
        "minecraft:notification/server/stopping",
    ]:
        assert name in methods, f"{name} is not in {methods}"

    assert result("minecraft:players") == [], "a player without a client"
    # the management server listens before the world is loaded, and the
    # RCON listener starts last
    assert not result("minecraft:server/status")["started"]
    server.wait_for_open_port(25575)
    status = result("minecraft:server/status")
    assert status["started"] and status["version"]["name"] == "${minecraftVersion}", status
    assert status.get("players", []) == [], status
    assert result("minecraft:serversettings/max_players") == 50

    unknown = json.loads(call("minecraft:absent"))
    assert unknown["id"] == 7 and unknown["error"]["code"] == -32601, unknown

    # a wrong secret gets no answer
    assert "401" in call("minecraft:players", secret="wrong")

    # the listener is on loopback, and the firewall does not open the port
    listener = server.succeed("ss -tlnH 'sport = :25585'")
    assert "127.0.0.1" in listener and len(listener.splitlines()) == 1, listener
    client.fail("nc -z -w 5 server 25585")

    # the real bridge, with no Slack: it asks for the players at the connection
    server.wait_until_succeeds(
        "journalctl -u minecraft-slack-bridge.service | grep -F 'management: connected to ws://127.0.0.1:25585'"
    )

    # a stop with the bridge connected must not run into the stop timeout
    server.succeed("timeout 75 systemctl stop minecraft-server.service")
  '';
}
