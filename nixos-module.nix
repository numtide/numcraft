{ self }:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.numcraft;
  profile = "${config.users.users.minecraft.home}/.local/state/nix/profiles/numcraft";
  game = if cfg.useProfile then profile else cfg.package;
  slackBridgePackage = self.packages.${pkgs.stdenv.hostPlatform.system}.slack-bridge;
  generateSecret = cfg.management.enable && cfg.management.secretFile == null;
  managementSecretFile =
    if generateSecret then "/var/lib/numcraft-management/secret" else cfg.management.secretFile;
  managementCredential = lib.optional cfg.management.enable "management-secret:${managementSecretFile}";
in
{
  options.services.numcraft = {
    enable = lib.mkEnableOption "the Numtide Minecraft server with a Slack chat bridge";

    package = lib.mkOption {
      type = lib.types.package;
      default = self.packages.${pkgs.stdenv.hostPlatform.system}.server;
      defaultText = lib.literalExpression "numcraft.packages.\${system}.server";
      description = "The game: the server, the mods, the data pack, the whitelist and the properties.";
    };

    useProfile = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Start the game from the Nix profile `numcraft` of the user
        minecraft, `~/.local/state/nix/profiles/numcraft`. That user can
        then put a new version into it and restart the server, with no new
        system and without root. `package` is only the first version.
      '';
    };

    slackChannelId = lib.mkOption {
      type = lib.types.str;
      description = "Slack channel ID to bridge messages to/from";
      example = "C09R5MZU346";
    };

    memory = {
      min = lib.mkOption {
        type = lib.types.strMatching "[1-9][0-9]*[MG]";
        default = "1G";
        description = "Start size of the Java heap of the server (-Xms)";
      };

      max = lib.mkOption {
        type = lib.types.strMatching "[1-9][0-9]*[MG]";
        default = "2G";
        description = "Largest size of the Java heap of the server (-Xmx)";
      };
    };

    slackUserMapping = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      description = "Mapping of Slack user IDs to Minecraft usernames";
      example = {
        U1UFT3X3J = "zimbatm";
      };
    };

    rconPasswordFile = lib.mkOption {
      type = lib.types.str;
      description = "Path of the file with the RCON password. The user minecraft must be able to read it.";
    };

    management = {
      enable = lib.mkEnableOption ''
        the Minecraft Server Management Protocol on 127.0.0.1, with no TLS
        because it is on loopback only. The Slack bridge then gets the
        players from it and not from RCON. The game in `package`, or in the
        profile, must be a version that knows `MANAGEMENT_SECRET_FILE`
      '';

      port = lib.mkOption {
        type = lib.types.port;
        default = 25585;
        description = "Port of the management server on 127.0.0.1. The firewall does not open it.";
      };

      secretFile = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
        description = ''
          Path of the file with the secret of the management server: 40
          letters and digits. Only root needs to read it. With `null`,
          the machine makes a random secret at the first start and keeps
          it in `/var/lib/numcraft-management/secret`.
        '';
      };
    };

    slackBotTokenFile = lib.mkOption {
      type = lib.types.str;
      description = "Path of the file with the Slack Bot OAuth Token (xoxb-...). Only root needs to read it.";
    };

    slackAppTokenFile = lib.mkOption {
      type = lib.types.str;
      description = "Path of the file with the Slack App-Level Token for Socket Mode (xapp-...). Only root needs to read it.";
    };
  };

  config = lib.mkIf cfg.enable {
    # `${game}` can be the path of a profile, so nothing here may depend on its content
    systemd.services.minecraft-server.preStart = lib.mkForce ''
      export RCON_PASSWORD_FILE=${cfg.rconPasswordFile}
      ${lib.optionalString cfg.management.enable ''
        export MANAGEMENT_SECRET_FILE=$CREDENTIALS_DIRECTORY/management-secret
        export MANAGEMENT_PORT=${toString cfg.management.port}
      ''}
      ${game}/bin/numcraft-install
    '';
    systemd.services.minecraft-server.serviceConfig.ExecStart =
      lib.mkForce "${game}/bin/numcraft-server";

    systemd.services.minecraft-server.serviceConfig.LoadCredential = managementCredential;

    systemd.services.numcraft-management-secret = lib.mkIf generateSecret {
      description = "Make the secret of the management server";
      before = [
        "minecraft-server.service"
        "minecraft-slack-bridge.service"
      ];
      requiredBy = [
        "minecraft-server.service"
        "minecraft-slack-bridge.service"
      ];
      path = [ pkgs.coreutils ];
      script = ''
        set -o pipefail
        cd "$STATE_DIRECTORY"
        if [[ ! -e secret ]]; then
          # no reader that stops early: tr would fail on the closed pipe
          secret=$(head -c 256 /dev/urandom | base64 -w0 | tr -dc A-Za-z0-9)
          [[ ''${#secret} -ge 40 ]]
          printf %s "''${secret:0:40}" > secret.tmp
          mv secret.tmp secret
        fi
      '';
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        StateDirectory = "numcraft-management";
        StateDirectoryMode = "0700";
        UMask = "0077";
      };
    };

    systemd.services.numcraft-seed = lib.mkIf cfg.useProfile {
      description = "Put a first version of the game into its profile";
      before = [ "minecraft-server.service" ];
      requiredBy = [ "minecraft-server.service" ];
      unitConfig.ConditionPathExists = "!${profile}";
      serviceConfig = {
        Type = "oneshot";
        User = "minecraft";
        Group = "minecraft";
        ExecStart = [
          "${pkgs.coreutils}/bin/mkdir -p ${dirOf profile}"
          "${config.nix.package}/bin/nix-env -p ${profile} --set ${cfg.package}"
        ];
      };
    };

    # A `stop` in the console of the game is not enough for a new version: the
    # bridge must stop first, see below, and only systemd does that.
    security.polkit = lib.mkIf cfg.useProfile {
      enable = true;
      extraConfig = ''
        polkit.addRule(function(action, subject) {
          if (action.id == "org.freedesktop.systemd1.manage-units" &&
              action.lookup("unit") == "minecraft-server.service" &&
              action.lookup("verb") == "restart" &&
              subject.user == "minecraft") {
            return polkit.Result.YES;
          }
        });
      '';
    };

    # Voice chat UDP port
    networking.firewall.allowedUDPPorts = [ 24454 ];

    # Not openFirewall: it opens rcon.port too. RCON has no transport
    # encryption and no rate limit, and the bridge reaches it on
    # loopback.
    networking.firewall.allowedTCPPorts = [ 25565 ];

    services.minecraft-server = {
      enable = true;
      eula = true;
      inherit (cfg) package;
      # the package brings the whitelist and the properties; this is for who reads a port here
      serverProperties = import ./server/properties.nix;
    };

    # The bridge has its own user. From the server it gets only the
    # log directory, through the group minecraft-logs: the directory
    # is setgid, so each log file gets that group, and with a mask of
    # 0077 the server would create them unreadable for it.
    users.groups.minecraft-logs = { };
    users.groups.minecraft-slack-bridge = { };
    users.users.minecraft-slack-bridge = {
      isSystemUser = true;
      group = "minecraft-slack-bridge";
      extraGroups = [ "minecraft-logs" ];
    };
    systemd.tmpfiles.rules = [
      "d /var/lib/minecraft/logs 2750 minecraft minecraft-logs -"
    ];
    # Not jvmOpts: the unit puts those after the program name, where the
    # start script hands them to the game, not to the JVM. Without a
    # heap size the JVM takes a quarter of the memory of the host.
    systemd.services.minecraft-server.environment.JDK_JAVA_OPTIONS =
      "-Xms${cfg.memory.min} -Xmx${cfg.memory.max}";

    systemd.services.minecraft-server.serviceConfig.UMask = lib.mkForce "0027";

    # The nixpkgs module filters system calls. Without this, a
    # refused call kills the process: "sed -i" calls fchown and
    # the JVM calls perf_event_open.
    systemd.services.minecraft-server.serviceConfig.SystemCallErrorNumber = "EPERM";

    # Slack bridge for Numcraft
    systemd.services.minecraft-slack-bridge = {
      description = "Minecraft to Slack bidirectional bridge";
      after = [
        "minecraft-server.service"
        "network-online.target"
      ];
      wants = [
        "network-online.target"
      ];
      # The server waits forever for open RCON client threads on
      # shutdown, and the bridge keeps one open. Without partOf, a
      # stop with the bridge connected runs into the stop timeout
      # and SIGKILL. With it and After=, systemd stops the bridge
      # first.
      partOf = [ "minecraft-server.service" ];
      wantedBy = [
        "multi-user.target"
        "minecraft-server.service"
      ];

      environment = {
        SLACK_BOT_TOKEN_FILE = "%d/slack-bot-token";
        SLACK_APP_TOKEN_FILE = "%d/slack-app-token";
        RCON_PASSWORD_FILE = "%d/rcon-password";
        SLACK_CHANNEL_ID = cfg.slackChannelId;
        USER_MAPPING_FILE = pkgs.writers.writeJSON "user-mapping.json" cfg.slackUserMapping;
        RCON_HOST = "127.0.0.1";
        RCON_PORT = "25575";
        MINECRAFT_LOG_PATH = "/run/minecraft-logs/latest.log";
      }
      // lib.optionalAttrs cfg.management.enable {
        MANAGEMENT_HOST = "127.0.0.1";
        MANAGEMENT_PORT = toString cfg.management.port;
        MANAGEMENT_SECRET_FILE = "%d/management-secret";
      };

      serviceConfig = {
        Type = "simple";
        User = "minecraft-slack-bridge";
        Group = "minecraft-slack-bridge";

        # The directory and not the file: the server starts a new
        # latest.log at each start.
        BindReadOnlyPaths = [ "/var/lib/minecraft/logs:/run/minecraft-logs" ];
        InaccessiblePaths = [ "/var/lib/minecraft" ];

        LoadCredential = [
          "slack-bot-token:${cfg.slackBotTokenFile}"
          "slack-app-token:${cfg.slackAppTokenFile}"
          "rcon-password:${cfg.rconPasswordFile}"
        ]
        ++ managementCredential;

        ExecStart = lib.getExe slackBridgePackage;

        Restart = "always";
        RestartSec = "10s";

        CapabilityBoundingSet = "";
        LockPersonality = true;
        MemoryDenyWriteExecute = true;
        NoNewPrivileges = true;
        PrivateDevices = true;
        PrivateTmp = true;
        ProtectClock = true;
        ProtectControlGroups = true;
        ProtectHome = true;
        ProtectHostname = true;
        ProtectKernelLogs = true;
        ProtectKernelModules = true;
        ProtectKernelTunables = true;
        ProtectProc = "invisible";
        ProtectSystem = "strict";
        # AF_UNIX is for name resolution through nscd
        RestrictAddressFamilies = [
          "AF_INET"
          "AF_INET6"
          "AF_UNIX"
        ];
        RestrictNamespaces = true;
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
        SystemCallArchitectures = "native";
        SystemCallFilter = [
          "@system-service"
          "~@privileged"
        ];
        SystemCallErrorNumber = "EPERM";
        UMask = "0077";
      };
    };
  };
}
