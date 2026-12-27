{ self }:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.numcraft;
  packages = self.packages.${pkgs.stdenv.hostPlatform.system};
  profile = "${config.users.users.minecraft.home}/.local/state/nix/profiles/numcraft";
  game = if cfg.useProfile then profile else packages.server;
  managementCredential = lib.optional cfg.management.enable "management-secret:/var/lib/numcraft-management/secret";
in
{
  options.services.numcraft = {
    enable = lib.mkEnableOption "the Numtide Minecraft server with a Slack chat bridge";

    useProfile = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Start the game from the Nix profile
        `~/.local/state/nix/profiles/numcraft` of the user minecraft. That
        user can put a new version into it and restart the server, with no
        new system and without root. The package `server` of this flake is
        only the first version.
      '';
    };

    rconPasswordFile = lib.mkOption {
      type = lib.types.str;
      description = "Path of the file with the RCON password. The user minecraft must be able to read it.";
    };

    management.enable = lib.mkEnableOption ''
      the Minecraft Server Management Protocol on 127.0.0.1:25585. The
      firewall does not open the port. The Slack bridge then gets the
      players from it and not from RCON. The machine makes the secret at
      the first start and keeps it in `/var/lib/numcraft-management/secret`.
      The game in the profile must be a version that reads
      `MANAGEMENT_SECRET_FILE`
    '';

    slackChannelId = lib.mkOption {
      type = lib.types.str;
      description = "ID of the Slack channel that the bridge joins to the game chat.";
      example = "C0123456789";
    };

    slackUserMapping = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      description = "Minecraft user names by Slack user ID.";
      example = {
        U0123456789 = "steve";
      };
    };

    slackBotTokenFile = lib.mkOption {
      type = lib.types.str;
      description = "Path of the file with the Slack bot token (xoxb-...). Only root needs to read it.";
    };

    slackAppTokenFile = lib.mkOption {
      type = lib.types.str;
      description = "Path of the file with the Slack app-level token for Socket Mode (xapp-...). Only root needs to read it.";
    };
  };

  config = lib.mkIf cfg.enable {
    services.minecraft-server = {
      enable = true;
      eula = true;
      package = packages.server;
      # the package writes server.properties; this is for who reads a port here
      serverProperties = import ./server/properties.nix;
    };

    # voice chat
    networking.firewall.allowedUDPPorts = [ 24454 ];

    # not openFirewall: it opens rcon.port too, and RCON has no encryption
    # and no rate limit
    networking.firewall.allowedTCPPorts = [ 25565 ];

    systemd.services.minecraft-server = {
      # `${game}` can be a profile: nothing here may depend on its content
      preStart = lib.mkForce ''
        export RCON_PASSWORD_FILE=${cfg.rconPasswordFile}
        ${lib.optionalString cfg.management.enable ''
          export MANAGEMENT_SECRET_FILE=$CREDENTIALS_DIRECTORY/management-secret
          export MANAGEMENT_PORT=25585
        ''}
        ${game}/bin/numcraft-install
      '';

      # not jvmOpts: the unit puts those after the program name, where the
      # start script hands them to the game, not to the JVM. Without a heap
      # size the JVM takes a quarter of the memory of the host.
      environment.JDK_JAVA_OPTIONS = "-Xms1G -Xmx2G";

      serviceConfig = {
        ExecStart = lib.mkForce "${game}/bin/numcraft-server";
        LoadCredential = managementCredential;
        # the group of the log files must be able to read them
        UMask = lib.mkForce "0027";
        # the nixpkgs module filters system calls, and a refused call kills
        # the process: "sed -i" calls fchown, the JVM calls perf_event_open
        SystemCallErrorNumber = "EPERM";
      };
    };

    systemd.services.numcraft-management-secret = lib.mkIf cfg.management.enable {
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
          "${config.nix.package}/bin/nix-env -p ${profile} --set ${packages.server}"
        ];
      };
    };

    # a `stop` in the console of the game is not enough for a new version:
    # the bridge must stop first (see partOf), and only systemd does that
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

    # the bridge has its own user. From the server it gets only the log
    # directory, through the group minecraft-logs: the directory is setgid,
    # so each log file gets that group.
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

    systemd.services.minecraft-slack-bridge = {
      description = "Minecraft to Slack bidirectional bridge";
      after = [
        "minecraft-server.service"
        "network-online.target"
      ];
      wants = [ "network-online.target" ];
      # the server waits forever for open RCON clients at shutdown, and the
      # bridge is one. With partOf and After=, systemd stops the bridge
      # first; without, a stop runs into the stop timeout and SIGKILL.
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
        MANAGEMENT_PORT = "25585";
        MANAGEMENT_SECRET_FILE = "%d/management-secret";
      };

      serviceConfig = {
        Type = "simple";
        User = "minecraft-slack-bridge";
        Group = "minecraft-slack-bridge";

        # the directory: the server makes a new latest.log at each start
        BindReadOnlyPaths = [ "/var/lib/minecraft/logs:/run/minecraft-logs" ];
        InaccessiblePaths = [ "/var/lib/minecraft" ];

        LoadCredential = [
          "slack-bot-token:${cfg.slackBotTokenFile}"
          "slack-app-token:${cfg.slackAppTokenFile}"
          "rcon-password:${cfg.rconPasswordFile}"
        ]
        ++ managementCredential;

        ExecStart = lib.getExe packages.slack-bridge;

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
