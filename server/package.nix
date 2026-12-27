# the module and the profile know only these two programs: `numcraft-install`
# fills the current directory, `numcraft-server` starts the game there
{
  lib,
  pkgs,
  imagemagick,
  runCommand,
  symlinkJoin,
  writeShellApplication,
  writeText,
}:
let
  minecraft = import ../minecraft.nix { inherit pkgs lib; };

  properties = writeText "server.properties" (
    lib.generators.toKeyValue { } (import ./properties.nix)
  );
  whitelist = writeText "whitelist.json" (
    builtins.toJSON (lib.mapAttrsToList (name: uuid: { inherit name uuid; }) minecraft.whitelist)
  );
  eula = writeText "eula.txt" "eula=true\n";
  icon = runCommand "server-icon.png" { nativeBuildInputs = [ imagemagick ]; } ''
    convert ${../icon.png} -resize 64x64 $out
  '';

  install = writeShellApplication {
    name = "numcraft-install";
    text = ''
      ln -sf ${eula} eula.txt
      ln -sf ${whitelist} whitelist.json
      ln -sf ${icon} server-icon.png

      rm -rf mods
      mkdir mods
      ln -s ${lib.escapeShellArgs (lib.attrValues minecraft.serverMods)} mods

      # a copy: the server refuses a data pack behind a symbolic link
      # that allowed_symlinks.txt does not list
      mkdir -p world/datapacks
      rm -rf world/datapacks/numcraft
      cp -r --no-preserve=mode ${../datapack} world/datapacks/numcraft

      # a copy: the server writes this file again at each start
      rm -f server.properties
      while IFS= read -r line; do
        if [[ $line == rcon.password=* ]]; then
          line="rcon.password=$(cat "$RCON_PASSWORD_FILE")"
        fi
        printf '%s\n' "$line"
      done < ${properties} > server.properties

      if [[ -n ''${MANAGEMENT_SECRET_FILE:-} ]]; then
        # no TLS: the listener is on loopback only
        cat >> server.properties <<EOF
      management-server-enabled=true
      management-server-host=127.0.0.1
      management-server-port=$MANAGEMENT_PORT
      management-server-secret=$(cat "$MANAGEMENT_SECRET_FILE")
      management-server-tls-enabled=false
      EOF
      fi
    '';
  };

  start = writeShellApplication {
    name = "numcraft-server";
    text = ''exec ${minecraft.neoforgeServer}/bin/minecraft-server "$@"'';
  };
in
symlinkJoin {
  name = "numcraft-${minecraft.minecraftVersion}-${minecraft.neoforgeVersion}";
  paths = [
    install
    start
  ];
  meta.mainProgram = "numcraft-server";
}
