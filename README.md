# Numcraft

![Numcraft](icon.png)

The Numtide Minecraft server: a place for meetings, with voice chat, and a place to code with ComputerCraft.

## How to Join

You need a Minecraft Java Edition license from <https://minecraft.net> and an entry in the whitelist.

### Join the Whitelist

1. Find your UUID on <https://mcuuid.net/>.
2. Add yourself to `whitelist.toml`:
   ```toml
   [players]
   your_username = "your-uuid-here"
   ```
3. Send a PR. You can join after its deployment.

### With Nix

```bash
nix run github:numtide/numcraft
```

This starts Prism Launcher with a Numcraft instance that has the mods and the server address. Log in to Microsoft at
the first start.

### Without Nix

1. Install [PrismLauncher](https://prismlauncher.org/).
2. Download [`numcraft.mrpack`](https://github.com/numtide/numcraft/releases/download/latest/numcraft.mrpack).
3. In PrismLauncher, click **Add Instance** > **Import** and select the downloaded file.
4. Log in to Microsoft and launch the instance.

## Slides in the Game

[`computercraft/pres.lua`](computercraft/pres.lua) shows a HedgeDoc Markdown pad as slides on a monitor attached to a
ComputerCraft computer. A line with only `---` separates two slides. The pad server is set at the top of the file.
On a computer in the game:

```console
> wget https://raw.githubusercontent.com/numtide/numcraft/main/computercraft/pres.lua pres.lua
> pres <padId>
```

## How to Deploy

The flake has a NixOS module for the server and its Slack chat bridge.
Give it the paths of the three secret files on the machine.

```nix
{ inputs, ... }:
{
  imports = [ inputs.numcraft.nixosModules.default ];

  services.numcraft = {
    enable = true;
    slackChannelId = "C0123456789";
    slackUserMapping.U0123456789 = "steve";
    # the user minecraft must be able to read this file
    rconPasswordFile = "/run/secrets/minecraft-rcon-password";
    slackBotTokenFile = "/run/secrets/slack-bot-token";
    slackAppTokenFile = "/run/secrets/slack-app-token";
  };
}
```

The options are in [`nixos-module.nix`](nixos-module.nix). The bridge is in [`slack-bridge`](slack-bridge/README.md).

### Update without a new system

With `useProfile`, the game starts from a Nix profile in the home of the user `minecraft`:

```nix
services.numcraft.useProfile = true;
```

The package `server` is the whole game: the server, the mods, the data pack, the whitelist and the properties. As
`minecraft`, put a new one into the profile and restart the server. The system does not change, and it needs no root:

```console
$ nix-env -p ~/.local/state/nix/profiles/numcraft --set /nix/store/…-numcraft-1.21.11-21.11.48
$ systemctl restart minecraft-server
```

`nix-env -p … --rollback` goes back. It does not change the world: a new version of Minecraft converts the world for
good, and a mod that goes away takes its blocks with it. Make a copy of the world first.

## How to Update the Mods

`minecraft.toml` pins NeoForge and each mod. This command compares it with NeoForge and Modrinth:

```bash
nix run .#update            # report the updates
nix run .#update -- --write # apply them to minecraft.toml
```
