# Sends raptop's Nexus logs to Loki in the cluster.
# Alloy reads the adapter's journal and the renderer files, and keeps what Loki
# has not taken on disk until Loki answers.
{ lib, ... }:
{
  # Loki's certificate is signed by the lab's own root.
  security.pki.certificateFiles = [ ../../modules/ra-root-ca.crt ];

  services.alloy = {
    enable = true;
    extraFlags = [
      # The disk buffer in loki.write is still an experimental Alloy feature.
      "--stability.level=experimental"
      "--disable-reporting"
      "--server.http.listen-addr=127.0.0.1:12345"
    ];
  };

  # Every .alloy file in /etc/alloy is loaded.
  # nexus-files.alloy comes with the speaker deploy from the nexus-audio
  # repository, so this is a link into the client folder.
  environment.etc."alloy/nexus-files.alloy".source = "/home/ra/nexus-client/nexus-files.alloy";
  environment.etc."alloy/journal-raptop.alloy".source = ./journal-raptop.alloy;

  systemd.services.alloy = {
    environment = {
      LOKI_URL = "https://loki.clusterfuck.ra.mad/loki/api/v1/push";
      LOG_HOST = "RAPTOP";
      NEXUS_LOGS_DIR = "/home/ra/nexus-client/logs";
    };
    # The logs are in the home folder of ra, which only ra can read.
    serviceConfig = {
      DynamicUser = lib.mkForce false;
      User = "ra";
    };
  };
}
