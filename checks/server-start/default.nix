{ pkgs, self }:
let
  inherit (pkgs) lib;

  minecraftVersion = (lib.importTOML ../../minecraft.toml).neoforge.minecraft_version;

  secret = "test-secret";
  secretFile = "${pkgs.writeText "secret" secret}";

  profile = "/var/lib/minecraft/.local/state/nix/profiles/numcraft";
  game = self.packages.${pkgs.stdenv.hostPlatform.system}.server;
  nextGame = pkgs.runCommand "numcraft-next" { } ''
    mkdir -p $out/bin
    ln -s ${game}/bin/numcraft-install $out/bin/
    cat > $out/bin/numcraft-server <<'EOF'
    #!${pkgs.runtimeShell}
    echo "this is the next version"
    exec ${game}/bin/numcraft-server "$@"
    EOF
    chmod +x $out/bin/numcraft-server
  '';
in
pkgs.testers.runNixOSTest {
  name = "server-start";

  nodes.server = {
    imports = [ self.nixosModules.default ];
    services.numcraft = {
      enable = true;
      useProfile = true;
      slackChannelId = "C000000000";
      slackUserMapping = { };
      rconPasswordFile = secretFile;
      slackBotTokenFile = secretFile;
      slackAppTokenFile = secretFile;
    };
    environment.systemPackages = [ pkgs.mcrcon ];
    virtualisation.additionalPaths = [ nextGame ];
    virtualisation.memorySize = 4096;
    virtualisation.cores = 2;
  };

  nodes.client.environment.systemPackages = [ pkgs.mcstatus ];

  testScript = ''
    start_all()
    server.wait_for_unit("minecraft-server.service")
    # the RCON listener starts last, after the world is loaded
    server.wait_for_open_port(25575)

    # the heap size reaches the JVM: it is in the environment of the java
    # process, and the launcher names what it picked up
    java = server.succeed("pgrep -u minecraft -x java").strip()
    assert "JDK_JAVA_OPTIONS=-Xms1G -Xmx2G" in server.succeed(f"tr '\\0' '\\n' < /proc/{java}/environ")
    server.succeed(
        "journalctl -u minecraft-server.service | grep -F 'Picked up JDK_JAVA_OPTIONS: -Xms1G -Xmx2G'"
    )

    # the Slack bridge has no Slack here, but it polls RCON all the same
    server.wait_until_succeeds(
        "journalctl -u minecraft-server.service | grep -F 'RCON Client /127.0.0.1'"
    )

    # The bridge has its own user. It follows the server log through a
    # read-only view of the log directory, and it sees nothing else of the
    # server.
    server.wait_until_succeeds(
        "journalctl -u minecraft-slack-bridge.service | grep -F 'log: following /run/minecraft-logs/latest.log'"
    )
    server.wait_until_succeeds(
        "journalctl -u minecraft-slack-bridge.service | grep -F 'rcon: connected to 127.0.0.1:25575'"
    )
    bridge_pid = server.succeed("systemctl show -p MainPID --value minecraft-slack-bridge.service").strip()
    assert server.succeed(f"stat -c %U /proc/{bridge_pid}").strip() == "minecraft-slack-bridge"
    assert server.succeed("stat -c '%U:%G %a' /var/lib/minecraft/logs/latest.log").strip() == "minecraft:minecraft-logs 640"
    as_bridge = f"nsenter --mount --target {bridge_pid} runuser -u minecraft-slack-bridge --"
    server.succeed(f"{as_bridge} head -c 1 /run/minecraft-logs/latest.log")
    server.fail(f"{as_bridge} touch /run/minecraft-logs/new")
    server.fail(f"{as_bridge} ls /var/lib/minecraft")
    # outside the unit, the user gets no further than the log directory
    server.fail("runuser -u minecraft-slack-bridge -- cat /var/lib/minecraft/server.properties")
    server.fail("runuser -u minecraft-slack-bridge -- touch /var/lib/minecraft/logs/new")

    players = server.succeed("mcrcon -H 127.0.0.1 -P 25575 -p ${secret} list")
    assert "players online" in players, players

    status = client.succeed("mcstatus server:25565 status")
    print(status)
    assert "${minecraftVersion}" in status, status

    def rcon(command):
        return server.succeed(f"mcrcon -H 127.0.0.1 -P 25575 -p ${secret} '{command}'")

    def expect(command, text):
        out = rcon(command)
        assert text in out, f"{command}: {out}"

    expect("datapack list enabled", "file/numcraft")
    # the load function ran, and the dimension exists
    expect("execute in numcraft:lab run forceload query 0 0", "is marked for force loading")
    expect("function numcraft:tick", "Running function numcraft:tick")

    def passes(command):
        server.wait_until_succeeds(
            f"mcrcon -H 127.0.0.1 -P 25575 -p ${secret} '{command}' | grep -F 'Test passed'", timeout=60
        )

    # the void biome has no spawn list, so no mob spawns in the lab
    passes("execute in numcraft:lab if biome 0 -60 0 minecraft:the_void")

    # The traveller is an armor stand: the test has no game client. It has
    # armor and hand slots, so it goes through the same save, wipe and restore
    # functions as a player.
    me = "execute as @e[tag=traveller]"
    vault = "execute in numcraft:vault"
    rcon("execute in minecraft:overworld run forceload add 0 0")
    passes("execute in minecraft:overworld if loaded 8 100 8")
    passes(f"{vault} if loaded 0 1 0")
    rcon("execute in minecraft:overworld positioned 8 100 8 run function numcraft:portal/set_hub")
    rcon("execute in minecraft:overworld run summon minecraft:armor_stand 8 100 8 {Tags:[\"traveller\"],NoGravity:1b}")
    rcon("item replace entity @e[tag=traveller,limit=1] armor.head with minecraft:diamond_helmet")
    rcon("item replace entity @e[tag=traveller,limit=1] weapon.offhand with minecraft:torch 5")
    passes(f"{me} at @s if dimension minecraft:overworld")

    # a vault that holds items with no traveller in the lab: no entry, nothing wiped
    rcon(f"{me} run function numcraft:lab/allocate")
    rcon(f"{vault} run setblock 0 1 0 minecraft:barrel")
    rcon(f"{vault} run item replace block 0 1 0 container.0 with minecraft:stone")
    print(rcon(f"{me} run function numcraft:portal/to_lab"))
    passes(f"{me} at @s if dimension minecraft:overworld unless entity @s[tag=numcraft.in_lab] if items entity @s armor.head minecraft:diamond_helmet")
    rcon(f"{vault} run data modify block 0 1 0 Items set value []")
    rcon(f"{me} run scoreboard players set @s numcraft.cooldown 0")

    # entry: the state goes to the vault, the traveller is empty
    print(rcon(f"{me} run function numcraft:portal/to_lab"))
    passes(f"{me} at @s if dimension numcraft:lab if entity @s[tag=numcraft.in_lab]")
    passes(f"{me} unless items entity @s armor.head * unless items entity @s weapon.offhand *")
    passes(f"{vault} if items block 0 2 0 container.9 minecraft:diamond_helmet if items block 0 2 0 container.13 minecraft:torch")

    # exit: what the traveller took in the lab is gone, the state is back, the vault is empty
    rcon("item replace entity @e[tag=traveller,limit=1] armor.chest with minecraft:netherite_chestplate")
    rcon("item replace entity @e[tag=traveller,limit=1] armor.head with minecraft:golden_helmet")
    print(rcon(f"{me} run function numcraft:portal/to_hub"))
    passes(f"{me} at @s if dimension minecraft:overworld unless entity @s[tag=numcraft.in_lab]")
    passes(f"{me} if items entity @s armor.head minecraft:diamond_helmet if items entity @s weapon.offhand minecraft:torch unless items entity @s armor.chest *")
    passes(f"{vault} unless data block 0 1 0 Items[0] unless data block 0 2 0 Items[0] unless data block 0 3 0 Items[0]")

    # a second exit restores nothing: the diamond helmet must not come from an empty vault
    rcon("item replace entity @e[tag=traveller,limit=1] armor.head with minecraft:leather_helmet")
    rcon(f"{me} run function numcraft:lab/leave")
    passes(f"{me} if items entity @s armor.head minecraft:leather_helmet")

    # an end portal next to a traveller in the lab does not last
    rcon("execute in numcraft:lab run setblock 2 -58 2 minecraft:end_portal")
    passes("execute in numcraft:lab if block 2 -58 2 minecraft:end_portal")
    rcon("execute in numcraft:lab positioned 0 -60 0 run function numcraft:lab/no_portals")
    passes("execute in numcraft:lab unless block 2 -58 2 minecraft:end_portal")

    # the macro lines of a function are parsed only when it runs
    xp = rcon(f"{me} run function numcraft:lab/restore_xp {{levels:3,points:2}}")
    print(xp)
    assert "instantiate" not in xp and "Unknown" not in xp and "Incorrect" not in xp, xp

    # Named portals. A pair inside one dimension first.
    ow = "execute in minecraft:overworld"
    lab = "execute in numcraft:lab"
    end = lambda name, e: "@e[type=minecraft:marker,tag=numcraft.portal,nbt={data:{name:\"" + name + "\",end:\"" + e + "\"}},limit=1]"
    rcon(ow + " run tp @e[tag=traveller] 8.5 100 8.5")
    rcon("item replace entity @e[tag=traveller,limit=1] armor.head with minecraft:diamond_helmet")
    passes(me + " at @s if dimension minecraft:overworld unless entity @s[tag=numcraft.in_lab] if items entity @s armor.head minecraft:diamond_helmet")
    rcon(ow + " positioned 8.5 100 2.5 run function numcraft:portal/set {name:\"mine\"}")
    rcon(ow + " positioned 2.5 100 8.5 run function numcraft:portal/set {name:\"mine\"}")
    expect("data get storage numcraft:portal pairs.mine.a.dim", "minecraft:overworld")
    expect("data get storage numcraft:portal pairs.mine.b.z", "8.5")
    print(rcon(me + " at " + end("mine", "a") + " run function numcraft:portal/use"))
    passes(me + " at @s if entity " + end("mine", "b")[:-1] + ",distance=..0.1]")
    passes(me + " if entity @s[tag=numcraft.on_portal]")
    print(rcon(me + " at " + end("mine", "b") + " run function numcraft:portal/use"))
    passes(me + " at @s if entity " + end("mine", "a")[:-1] + ",distance=..0.1]")

    # A pair that crosses into the lab uses the entry and the exit of the lab.
    rcon(ow + " positioned 12.5 100 12.5 run function numcraft:portal/set {name:\"show\"}")
    rcon(lab + " positioned 4.5 -60 4.5 run function numcraft:portal/set {name:\"show\"}")
    expect("data get storage numcraft:portal pairs.show.b.dim", "numcraft:lab")
    print(rcon(me + " at " + end("show", "a") + " run function numcraft:portal/use"))
    passes(me + " at @s if dimension numcraft:lab if entity @s[tag=numcraft.in_lab] unless items entity @s armor.head *")
    passes(me + " at @s if entity " + end("show", "b")[:-1] + ",distance=..0.1]")
    print(rcon(me + " at " + end("show", "b") + " run function numcraft:portal/use"))
    passes(me + " at @s if dimension minecraft:overworld unless entity @s[tag=numcraft.in_lab] if items entity @s armor.head minecraft:diamond_helmet")

    # no portal end in the vault dimension
    rcon("execute in numcraft:vault positioned 0.5 5 0.5 run function numcraft:portal/set {name:\"bad\"}")
    expect("data get storage numcraft:portal pairs.bad", "Found no elements")

    rcon("function numcraft:portal/remove {name:\"mine\"}")
    expect("data get storage numcraft:portal pairs.mine", "Found no elements")
    passes("execute unless entity @e[type=minecraft:marker,tag=numcraft.portal,nbt={data:{name:\"mine\"}}]")
    passes("execute if entity " + end("show", "a"))
    expect(me + " run function numcraft:portal/list", "function numcraft:portal/list")

    # Plots. Plot 0 has its corners at 48 32 and 79 63, and its centre at 64 48.
    rcon(lab + " run forceload add 48 32 79 63")
    passes(lab + " if loaded 48 -61 32")
    passes(lab + " if loaded 79 -61 63")
    print(rcon(me + " run function numcraft:lab/claim"))
    passes("execute if score @e[tag=traveller,limit=1] numcraft.plot matches 0")
    passes(me + " at @s if dimension numcraft:lab if entity @s[tag=numcraft.in_lab,tag=numcraft.plot_pending]")
    passes(me + " at @s positioned 64 -60 48 if entity @s[distance=..1]")
    print(rcon(me + " run function numcraft:lab/plot_try"))
    passes(lab + " if block 48 -60 32 minecraft:sea_lantern")
    passes(lab + " if block 79 -60 63 minecraft:sea_lantern")
    passes(lab + " if block 60 -61 32 minecraft:white_concrete")
    passes(lab + " if block 79 -61 50 minecraft:white_concrete")
    passes(lab + " if block 60 -61 40 minecraft:grass_block")
    passes(lab + " positioned 64 -56 48 if entity @e[type=minecraft:text_display,tag=numcraft.plot_label,distance=..1]")
    passes(lab + " unless entity @e[type=minecraft:item_display,tag=numcraft.head,distance=0..]")
    passes(me + " unless entity @s[tag=numcraft.plot_pending]")
    rcon(lab + " run tp @e[tag=traveller] 0.5 -60 0.5")
    print(rcon(me + " run function numcraft:lab/home"))
    passes(me + " at @s positioned 64 -60 48 if entity @s[distance=..1]")
    # a second claim of the same owner gives no second plot; a second owner gets plot 1
    rcon(me + " run function numcraft:lab/claim")
    passes("execute if score @e[tag=traveller,limit=1] numcraft.plot matches 0")
    rcon(lab + " run summon minecraft:armor_stand 0.5 -60 0.5 {Tags:[\"second\"],NoGravity:1b}")
    rcon("execute as @e[tag=second] run function numcraft:lab/claim")
    passes("execute if score @e[tag=second,limit=1] numcraft.plot matches 1")
    passes("execute as @e[tag=second] at @s positioned 104 -60 48 if entity @s[distance=..1]")

    # A player who changes the name has no score under the new name. The
    # vault and the plot of the traveller must come back all the same.
    third = "execute as @e[tag=third]"
    rcon("execute in minecraft:overworld run summon minecraft:armor_stand 8.5 100 8.5 {Tags:[\"third\"],NoGravity:1b,equipment:{head:{id:\"minecraft:iron_helmet\"}}}")
    rcon(f"{third} run function numcraft:lab/enter")
    rcon(f"{third} run scoreboard players set @s numcraft.plot 7")
    rcon(f"{third} run function numcraft:lab/state_save")
    passes(f"{third} if entity @s[tag=numcraft.in_lab] unless items entity @s armor.head *")
    passes(f"{third} if score @s numcraft.id matches 2 if score @s numcraft.plot matches 7")
    passes(f"{vault} if items block 2 2 0 container.9 minecraft:iron_helmet")
    rcon("scoreboard players reset @e[tag=third,limit=1]")
    passes(f"{third} unless score @s numcraft.id matches 0..")
    rcon(f"{third} run function numcraft:lab/leave")
    passes(f"{third} unless entity @s[tag=numcraft.in_lab] if items entity @s armor.head minecraft:iron_helmet")
    passes(f"{third} if score @s numcraft.id matches 2 if score @s numcraft.plot matches 7")
    passes(f"{vault} unless data block 2 2 0 Items[0]")
    # the vault of another traveller stays as it is
    passes(f"{vault} if block 0 1 0 minecraft:barrel")

    # a traveller with the tag and no vault number anywhere keeps everything
    rcon("execute in minecraft:overworld run summon minecraft:armor_stand 8.5 100 8.5 {Tags:[\"lost\",\"numcraft.in_lab\"],NoGravity:1b,equipment:{head:{id:\"minecraft:iron_helmet\"}}}")
    rcon("execute as @e[tag=lost] run function numcraft:lab/leave")
    passes("execute as @e[tag=lost] if entity @s[tag=numcraft.in_lab] if items entity @s armor.head minecraft:iron_helmet")


    client.fail("nc -z -w 5 server 25575")

    # the user minecraft can put a new version into the profile and restart the
    # game, and no other service. It goes back in the same way.
    assert "${game}" == server.succeed("readlink -f ${profile}").strip()
    as_minecraft = "cd / && runuser -u minecraft --"
    restart = "timeout 75 systemctl --no-ask-password restart"
    server.fail(f"{as_minecraft} {restart} minecraft-slack-bridge.service")
    server.fail(f"{as_minecraft} systemctl --no-ask-password stop minecraft-server.service")
    server.fail("journalctl -u minecraft-server.service | grep -F 'this is the next version'")
    server.succeed(f"{as_minecraft} nix-env -p ${profile} --set ${nextGame}")
    server.succeed(f"{as_minecraft} {restart} minecraft-server.service")
    server.wait_until_succeeds("journalctl -u minecraft-server.service | grep -F 'this is the next version'")
    server.wait_for_open_port(25575)
    expect("datapack list enabled", "file/numcraft")
    server.wait_for_unit("minecraft-slack-bridge.service")
    server.succeed(f"{as_minecraft} nix-env -p ${profile} --rollback")
    assert "${game}" == server.succeed("readlink -f ${profile}").strip()

    # a stop with the bridge connected must not run into the stop timeout
    server.succeed("timeout 75 systemctl stop minecraft-server.service")
  '';
}
