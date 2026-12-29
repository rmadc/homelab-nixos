# DHCP for the house. Kea on octopi is the standby of a pair whose primary is on
# naked (homelab-ansible, role dhcp). Keep the settings here and there the same.
{ lib, pkgs, ... }:
let
  # Turn on together with Kea on naked. Until then octopi hands out its own small
  # range on its own, beside naked's dnsmasq.
  pair = false;

  primary = "192.168.1.48";
  own = "192.168.1.81";
  interface = "end0";

  # Two files that are not in this public repository, sent from naked by
  # homelab-ansible/scripts/send-octopi-dhcp-files.ps1. systemd reads them as
  # root and hands Kea, which runs as a throwaway user, its own copies.
  secretDir = "/var/lib/ra-mad-dhcp";
  password = "ra-mad-kea-ha-password";
  reservations = "kea-reservations.json";
  credentials = "/run/credentials/kea-dhcp4-server.service";

  peer = name: role: address: {
    inherit name role;
    url = "http://${address}:8000/";
    basic-auth-user = "ra-mad-kea-ha";
    basic-auth-password-file = "${credentials}/${password}";
  };

  highAvailability = {
    this-server-name = "octopi";
    mode = "hot-standby";
    heartbeat-delay = 10000;
    max-response-delay = 60000;
    # The two are on one switch: if the primary stops answering, take over
    # without waiting to see clients go unanswered.
    max-unacked-clients = 0;
    multi-threading = {
      enable-multi-threading = true;
      http-dedicated-listener = true;
    };
    peers = [
      (peer "naked" "primary" primary)
      (peer "octopi" "standby" own)
    ];
  };

  config = {
    Dhcp4 = {
      interfaces-config.interfaces = [ "${interface}/${own}" ];
      lease-database = { type = "memfile"; lfc-interval = 3600; };
      valid-lifetime = 86400;
      # Only the pair may refuse an address: on its own, this server does not
      # know what naked has handed out.
      authoritative = pair;
      multi-threading.enable-multi-threading = true;
      hooks-libraries = lib.optionals pair [
        { library = "libdhcp_lease_cmds.so"; }
        { library = "libdhcp_ha.so"; parameters.high-availability = [ highAvailability ]; }
      ];
      subnet4 = [{
        id = 1;
        subnet = "192.168.1.0/24";
        pools = [{ pool = if pair then "192.168.1.120 - 192.168.1.199" else "192.168.1.160 - 192.168.1.199"; }];
        option-data = [
          { name = "routers"; data = "192.168.1.1"; }
          { name = "domain-name-servers"; data = "192.168.1.10"; }
          { name = "domain-name"; data = "ra.mad"; }
        ];
        reservations = "@reservations@";
      }];
      loggers = [{
        name = "kea-dhcp4";
        severity = "INFO";
        output-options = [{ output = "stdout"; }];
      }];
    };
  };
in
{
  services.kea.dhcp4 = {
    enable = true;
    # JSON has no way to pull in a file; Kea's own include does.
    configFile = pkgs.writeText "kea-dhcp4.conf" (builtins.replaceStrings
      [ "\"@reservations@\"" ]
      [ "<?include \"${credentials}/${reservations}\"?>" ]
      (builtins.toJSON config));
  };

  systemd.tmpfiles.rules = [ "d ${secretDir} 0700 root root -" ];

  # The pair shuts down if their clocks differ by more than a minute, and octopi
  # has no battery clock: start Kea only once the time has been fetched.
  systemd.additionalUpstreamSystemUnits = [ "systemd-time-wait-sync.service" ];
  systemd.services.systemd-time-wait-sync.wantedBy = [ "multi-user.target" ];

  systemd.services.kea-dhcp4-server = {
    wants = [ "time-sync.target" ];
    after = [ "time-sync.target" ];
    serviceConfig.LoadCredential = [
      "${password}:${secretDir}/${password}"
      "${reservations}:${secretDir}/${reservations}"
    ];
  };

  networking.firewall.allowedUDPPorts = [ 67 ];
  # The pair's channel, open to naked only.
  networking.firewall.extraCommands = lib.optionalString pair ''
    iptables -A nixos-fw -p tcp -s ${primary} --dport 8000 -j nixos-fw-accept
  '';
}
