{ pkgs, lib }:
let
  data = lib.importTOML ./minecraft.toml;

  modsFor =
    side:
    lib.mapAttrs (
      _: info:
      pkgs.fetchurl {
        url = "https://cdn.modrinth.com/data/${info.modrinth_id}/versions/${info.version_id}/${info.filename}";
        inherit (info) hash;
      }
    ) (lib.filterAttrs (_: info: info.${side} or false) data.mods);

  neoforgeServer = pkgs.stdenv.mkDerivation {
    pname = "neoforge-server";
    version = data.neoforge.version;

    src = pkgs.fetchurl {
      url = data.neoforge.url;
      hash = data.neoforge.hash;

      nativeBuildInputs = [
        pkgs.jdk
        pkgs.jq
        pkgs.perl5Packages.strip-nondeterminism
        pkgs.unzip
        pkgs.zip
      ];
      downloadToTemp = true;
      # Three files in the fat installer change with time, and the hash with
      # them. Mojang adds each new version to version_manifest.json and
      # publishes the file of an old version again. serverstarter.jar is the
      # latest release on GitHub. Keep only what --install-server reads: the id
      # of our version, and its downloads, which have a SHA-1 each.
      # The libraries of the Minecraft client stay out: their list is also in
      # that file of Mojang, and the server does not need them. Without them the
      # jar is not marked as offline, so --install-server gets --offline.
      postFetch = ''
        java -jar $downloadedFile --fat fat.jar --fat-include-minecraft --fat-include-installer-libs

        manifest=maven/version_manifest.json
        version=maven/minecraft/${data.neoforge.minecraft_version}.json
        mkdir -p maven/minecraft
        echo '{"versions":[{"id":"${data.neoforge.minecraft_version}"}]}' > $manifest
        unzip -p fat.jar $version | jq -cS '{downloads}' > $version
        zip -d fat.jar $manifest $version maven/serverstarter.jar
        zip -X fat.jar $manifest $version

        mv fat.jar $out
        strip-nondeterminism -t zip $out
      '';
    };

    phases = [
      "buildPhase"
      "fixupPhase"
    ];

    nativeBuildInputs = [
      pkgs.jdk
      pkgs.makeWrapper
    ];

    buildPhase = ''
      java -jar $src --offline --install-server .
    '';

    fixupPhase = ''
      mkdir -p "$out/"{lib,bin,share}

      unix_args="$({ { grep java | tr ' ' '\n' | grep libraries ; } < run.sh ; })"
      unix_args="''${unix_args:1}"
      unix_args="''${unix_args/"libraries/"/"$out/lib/"}"

      cp -r libraries/. $out/lib/

      cp -r run.sh $out/bin/minecraft-server
      sed -i $out/bin/minecraft-server \
        -e 's~@user_jvm_args.txt~@'"$out"'/share/jvm_args.txt~' \
        -e 's~@libraries~@'"$out"'/lib~'
      sed -i "$unix_args" \
        -e 's~libraries/~'"$out/lib/"'~g' \
        -e 's~-DlibraryDirectory=libraries~-DlibraryDirectory='"$out/lib"'~'
      touch $out/share/jvm_args.txt
      patchShebangs $out/bin/minecraft-server
      wrapProgram $out/bin/minecraft-server --prefix PATH : "${pkgs.jdk}/bin"
    '';
  };

  serversDat =
    pkgs.runCommand "servers-dat"
      {
        nativeBuildInputs = [ (pkgs.python3.withPackages (ps: [ ps.nbtlib ])) ];
      }
      ''
        python3 << 'EOF'
        import os
        from nbtlib import File, Compound, List, String, Byte

        servers = File(gzipped=False)
        servers["servers"] = List[Compound]([
            Compound({
                "name": String("${data.server.name}"),
                "ip": String("${data.server.address}"),
                "acceptTextures": Byte(1),
            })
        ])

        servers.save(os.environ["out"])
        EOF
      '';
in
{
  inherit neoforgeServer serversDat;
  inherit (data) mods;

  minecraftVersion = data.neoforge.minecraft_version;
  neoforgeVersion = data.neoforge.version;
  serverAddress = data.server.address;

  whitelist = (lib.importTOML ./whitelist.toml).players;

  serverMods = modsFor "server";
  clientMods = modsFor "client";
}
