{ pkgs, lib }:
let
  minecraft = import ../minecraft.nix { inherit pkgs lib; };

  # OverrideNativeWorkarounds + UseNativeGLFW: Prism then loads its own
  # glfw-minecraft, not the libglfw of the LWJGL natives jar. That one calls
  # dlopen("libwayland-client.so.0") with no path, which fails on NixOS. GLFW
  # then falls back to X11/GLX and dies in the fmlearlywindow of NeoForge.
  instanceCfg = pkgs.writeText "instance.cfg" ''
    [General]
    ConfigVersion=1.2
    iconKey=default
    name=Numcraft
    InstanceType=OneSix
    JoinServerOnLaunch=true
    JoinServerOnLaunchAddress=${minecraft.serverAddress}
    OverrideNativeWorkarounds=true
    UseNativeGLFW=true
  '';

  mmcPackJson = pkgs.writeText "mmc-pack.json" (
    builtins.toJSON {
      formatVersion = 1;
      components = [
        {
          uid = "net.minecraft";
          version = minecraft.minecraftVersion;
          important = true;
        }
        {
          uid = "net.neoforged";
          version = minecraft.neoforgeVersion;
        }
      ];
    }
  );
in
pkgs.writeShellScriptBin "numcraft-client" ''
  set -euo pipefail

  instance_dir="''${XDG_DATA_HOME:-$HOME/.local/share}/PrismLauncher/instances/Numcraft"
  mods_dir="$instance_dir/.minecraft/mods"
  mkdir -p "$mods_dir"

  # --no-preserve: Prism Launcher and the game write to these files
  cp -f --no-preserve=all ${instanceCfg} "$instance_dir/instance.cfg"
  cp -f --no-preserve=all ${mmcPackJson} "$instance_dir/mmc-pack.json"
  cp -f --no-preserve=all ${minecraft.serversDat} "$instance_dir/.minecraft/servers.dat"

  # only the links: a mod that the player added stays
  find "$mods_dir" -type l -delete
  ln -sf ${lib.escapeShellArgs (lib.attrValues minecraft.clientMods)} "$mods_dir/"

  exec ${pkgs.prismlauncher}/bin/prismlauncher --launch Numcraft "$@"
''
