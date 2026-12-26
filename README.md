# Numcraft

![Numcraft](icon.png)

The Numtide Minecraft server. Yes, this is serious :)

It's a place for meetings (with the voice plugin). It's a place to code with ComputerCraft. And we're also toying with the deployment of Minecraft itself.

Deployed at `arcade1.m.ntd.one`.

## How to Join

Requirements:

- A Minecraft Java Edition license. Get it on <https://minecraft.net>.
- Add yourself to the whitelist (so we don't deal with griefers).

### Join the Whitelist

1. Find your UUID on <https://mcuuid.net/>
2. Add yourself to `whitelist.toml`:
   ```toml
   [players]
   your_username = "your-uuid-here"
   ```
3. Send a PR and get it merged and deployed.

### With Nix

```bash
nix run github:numtide/numcraft
```

This launches Prism Launcher with a pre-configured Numcraft instance, with all the mods and server address pre-configured.

On first run, log in to Microsoft and the instance will be ready to play.

### Without Nix

1. Install [PrismLauncher](https://prismlauncher.org/).
2. Download [`numcraft.mrpack`](https://github.com/numtide/numcraft/releases/download/latest/numcraft.mrpack).
3. In PrismLauncher, click **Add Instance** > **Import** and select the downloaded file.
4. Log in to Microsoft and launch the instance.

## How to Deploy

The flake has a NixOS module for the server and its Slack chat bridge.
Give it the paths of the three secret files on the machine.

```nix
{ inputs, ... }:
{
  imports = [ inputs.numcraft.nixosModules.default ];

  services.numcraft = {
    enable = true;
    slackChannelId = "C09R5MZU346";
    slackUserMapping.U1UFT3X3J = "zimbatm";
    # the user minecraft must be able to read this file
    rconPasswordFile = "/run/secrets/minecraft-rcon-password";
    slackBotTokenFile = "/run/secrets/slack-bot-token";
    slackAppTokenFile = "/run/secrets/slack-app-token";
  };
}
```

The options are in [`nixos-module.nix`](nixos-module.nix).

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
