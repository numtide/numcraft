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
