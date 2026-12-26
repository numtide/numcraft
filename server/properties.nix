# server.properties of the game
{
  accepts-transfers = false;
  allow-flight = false;
  allow-nether = true;
  broadcast-console-to-ops = true;
  # each command of the bridge and of a script would be a line in the chat
  broadcast-rcon-to-ops = false;
  bug-report-link = "";
  difficulty = "normal";
  enable-command-block = false;
  enable-jmx-monitoring = false;
  enable-query = false;
  enable-rcon = true;
  enable-status = true;
  enforce-secure-profile = true;
  enforce-whitelist = false;
  entity-broadcast-range-percentage = 100;
  force-gamemode = false;
  function-permission-level = 2;
  gamemode = "survival";
  generate-structures = true;
  generator-settings = "{}";
  hardcore = false;
  hide-online-players = false;
  initial-disabled-packs = "";
  initial-enabled-packs = "vanilla";
  level-name = "world";
  level-seed = "numtide's amazing world";
  level-type = "minecraft:normal";
  log-ips = true;
  max-chained-neighbor-updates = 1000000;
  max-players = 50;
  max-tick-time = 60000;
  max-world-size = 29999984;
  motd = "Numtide Realm";
  network-compression-threshold = 256;
  online-mode = true;
  op-permission-level = 4;
  # Never pause: a paused server loads no chunk, so a command sent
  # through RCON while no player is online cannot change the world.
  pause-when-empty-seconds = -1;
  player-idle-timeout = 0;
  prevent-proxy-connections = false;
  pvp = true;
  "query.port" = 25565;
  rate-limit = 0;
  "rcon.password" = ""; # numcraft-install puts the secret here
  "rcon.port" = 25575;
  region-file-compression = "deflate";
  require-resource-pack = false;
  resource-pack = "";
  resource-pack-id = "";
  resource-pack-prompt = "";
  resource-pack-sha1 = "";
  server-ip = "";
  server-port = 25565;
  simulation-distance = 10;
  spawn-monsters = true;
  spawn-protection = 16;
  sync-chunk-writes = true;
  text-filtering-config = "";
  text-filtering-version = 0;
  use-native-transport = true;
  view-distance = 10;
  white-list = true;
}
