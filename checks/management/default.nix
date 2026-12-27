# The Minecraft Server Management Protocol of the real server, and the Slack
# bridge that gets the players from it.
{ pkgs, self }:
let
  inherit (pkgs) lib;
  minecraftVersion = (lib.importTOML ../../minecraft.toml).neoforge.minecraft_version;
  rconSecret = "test-secret";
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
      management.enable = true;
    };
    environment.systemPackages = [ pkgs.websocat ];
    virtualisation.memorySize = 4096;
    virtualisation.cores = 2;
  };

  nodes.client = { };

  testScript = ''
    import json
    import time

    start_all()
    server.wait_for_unit("minecraft-server.service")
    server.wait_for_open_port(25585)

    secret_path = "/var/lib/numcraft-management/secret"
    assert server.succeed(f"stat -c '%U %a' {secret_path}").strip() == "root 600"
    assert server.succeed("stat -c '%U %a' /var/lib/numcraft-management").strip() == "root 700"
    generated = server.succeed(f"cat {secret_path}")
    assert len(generated) == 40 and generated.isalnum() and generated.isascii(), generated
    server.fail(f"journalctl -b | grep -F {generated}")

    def call(method, secret=generated):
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
    # the management server listens before the world is loaded, and
    # "started" comes some seconds after the "Done" line
    for _ in range(60):
        status = result("minecraft:server/status")
        if status["started"]:
            break
        time.sleep(2)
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

    # the secret stays the same across a start and a boot
    server.succeed("systemctl restart numcraft-management-secret.service")
    assert server.succeed(f"cat {secret_path}") == generated
    server.shutdown()
    server.start()
    server.wait_for_unit("minecraft-server.service")
    server.wait_for_open_port(25585)
    assert server.succeed(f"cat {secret_path}") == generated
    assert "minecraft:players" in call("rpc.discover")
  '';
}
