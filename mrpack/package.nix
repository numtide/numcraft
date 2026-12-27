# the archive holds no jar: the launcher downloads the mods at the import
{ pkgs, lib }:
let
  minecraft = import ../minecraft.nix { inherit pkgs lib; };

  modrinthIndex = builtins.toJSON {
    formatVersion = 1;
    game = "minecraft";
    versionId = "1.0.0";
    name = "Numcraft";
    dependencies = {
      minecraft = minecraft.minecraftVersion;
      neoforge = minecraft.neoforgeVersion;
    };
    files = lib.mapAttrsToList (
      name: file:
      let
        info = minecraft.mods.${name};
      in
      {
        inherit name;
        path = "mods/${info.filename}";
        env = {
          client = "required";
          server = if info.server or false then "required" else "unsupported";
        };
        downloads = [ file.url ];
      }
    ) minecraft.clientMods;
  };
in
pkgs.runCommand "numcraft.mrpack"
  {
    nativeBuildInputs = [
      pkgs.zip
      pkgs.jq
    ];
    passAsFile = [
      "index"
      "mods"
    ];
    mods = builtins.toJSON minecraft.clientMods;
    index = modrinthIndex;
  }
  ''
    mkdir -p staging/overrides

    cp "$indexPath" staging/modrinth.index.json

    for _mod_name in $(jq --raw-output 'keys | .[]' < "$modsPath") ; do
      _mod_file=$(jq --arg mod_name "$_mod_name" --raw-output '.[$mod_name]' < "$modsPath")
      _sha1=$(( sha1sum | cut -f 1 -d ' ' ) < "$_mod_file")
      _sha512=$(( sha512sum | cut -f 1 -d ' ' ) < "$_mod_file")
      _file_size=$( stat --format %s "$_mod_file")

      jq \
        --arg mod_name "$_mod_name" \
        --arg sha1 "$_sha1" \
        --arg sha512 "$_sha512" \
        --arg file_size "$_file_size" \
        '
          ( .files[] | select(.name == $mod_name) ) |= ( . + {
              "hashes": {
                "sha1": $sha1,
                "sha512": $sha512
              },
              "fileSize": $file_size | tonumber
            } | del(.name) )
        ' < staging/modrinth.index.json > staging/modrinth.index.json.tmp
      mv staging/modrinth.index.json.tmp staging/modrinth.index.json
    done

    cp ${../icon.png} staging/icon.png
    cp ${minecraft.serversDat} staging/overrides/servers.dat
    (cd staging && zip -r "$out" .)
  ''
