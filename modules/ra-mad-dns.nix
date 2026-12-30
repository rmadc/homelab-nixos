# Local names under ra.mad, and the floating address 192.168.1.10 that moves
# between this machine (backup) and naked (primary). keepalived drops the address
# when the resolver stops answering, so the other machine takes over.
#
# BIND here is the secondary: it copies the zones from the primary on naked, so
# the records live in one place, homelab-ansible. DHCP is in ra-mad-dhcp.nix.
{ config, pkgs, lib, ... }:
let
  domain = "ra.mad";
  vip = "192.168.1.10";
  own = "192.168.1.81";
  interface = "end0";

  primary = "192.168.1.48";
  # Signs zone transfers. The key is made on naked and copied here by hand,
  # readable by the group named; it never goes into this public repository.
  transferKey = "ra-mad-zone-transfer-key";
  # Where the key and the copies of the zones are kept.
  zoneDir = "/var/lib/bind";
  # Who may ask anything. localnets covers the LAN and container bridges; the
  # other range is the cluster's pods.
  clients = [ "localhost" "localnets" "10.42.0.0/16" ];

  secondaryZone = name: {
    master = false;
    file = "${zoneDir}/${name}.zone";
    masters = [ "${primary} key \"${transferKey}\"" ];
    allowQuery = clients;
    extraConfig = "masterfile-format text;";
  };

  # What this machine's copy becomes when it stands in for the primary. It starts
  # from the last copy, and only root on this machine may change it.
  primaryZone = name: {
    master = true;
    file = "${zoneDir}/${name}.zone";
    allowQuery = clients;
    extraConfig = ''
      masterfile-format text;
      update-policy local;
    '';
  };
  zone = if config.raMad.dnsPrimary then primaryZone else secondaryZone;

  # For the day naked is dead and a name has to change: docs/octopi-operations.md.
  dnsPrimary = pkgs.writeShellApplication {
    name = "dns-primary";
    runtimeInputs = with pkgs; [ coreutils dnsutils gnugrep systemd ];
    text = ''
      usage() {
        echo "dns-primary on                let this machine change ${domain}"
        echo "dns-primary set NAME ADDRESS  point a name somewhere else"
        echo "dns-primary off               go back to copying from naked"
        exit 2
      }
      naked_answers() {
        dig +short +time=2 +tries=2 @${primary} ${domain} SOA | grep -q '^naked'
      }
      [ "$(id -u)" -eq 0 ] || { echo "Run it as root." >&2; exit 1; }
      # Which system to go back to. Gone after a reboot, as the change itself is.
      before=/run/dns-primary.before
      case "''${1:-}" in
        on)
          [ ! -e "$before" ] || { echo "Already on."; exit 0; }
          if naked_answers; then
            echo "naked answers: change homelab-ansible and deploy that instead." >&2
            exit 1
          fi
          system=$(readlink -f /run/current-system)
          "$system/specialisation/dns-primary/bin/switch-to-configuration" test
          echo "$system" > "$before"
          echo "This machine may change ${domain} until it restarts. Changes made stay."
          ;;
        set)
          [ $# -eq 3 ] || usage
          [ -e "$before" ] || { echo "First: dns-primary on" >&2; exit 1; }
          case "$2" in
            *.${domain}) ;;
            *) echo "Not a name under ${domain}: $2" >&2; exit 1 ;;
          esac
          # Not "nsupdate -l": that tries IPv6 first and then fails for good.
          printf 'server 127.0.0.1\nzone ${domain}\nupdate delete %s. A\nupdate add %s. 60 A %s\nsend\n' "$2" "$2" "$3" | nsupdate -k /run/named/session.key
          echo "$2 is now $(dig +short @127.0.0.1 "$2" A)"
          echo "Put the same change in homelab-ansible, or it is lost when naked returns."
          ;;
        off)
          naked_answers || { echo "naked does not answer: there is nothing to copy." >&2; exit 1; }
          if [ -e "$before" ]; then
            "$(cat "$before")/bin/switch-to-configuration" test
          fi
          # The copy here has a higher number than naked's, so it has to go first.
          systemctl stop bind
          rm -f /var/lib/bind/ra.mad.zone /var/lib/bind/ra.mad.zone.jnl
          rm -f /var/lib/bind/1.168.192.in-addr.arpa.zone /var/lib/bind/1.168.192.in-addr.arpa.zone.jnl
          rm -f /run/dns-primary.before
          systemctl start bind
          echo "Copying from naked again."
          ;;
        *) usage ;;
      esac
    '';
  };

  # Succeeds only if the local resolver answers for the floating address's name.
  checkDns = pkgs.writeShellScript "check-dns" ''
    ${pkgs.dig}/bin/dig +short +time=1 +tries=1 @127.0.0.1 dns.${domain} A \
      | ${pkgs.gnugrep}/bin/grep -qx ${vip}
  '';
in
{
  options.raMad.dnsPrimary = lib.mkOption {
    type = lib.types.bool;
    default = false;
    description = "Whether this machine stands in for naked as the primary.";
  };

  config = {
    # Built ahead, so that "dns-primary on" needs no network and no other machine.
    specialisation.dns-primary.configuration.raMad.dnsPrimary = true;
    environment.systemPackages = [ dnsPrimary ];

    services.bind = {
      enable = true;
      # The key file only exists on this machine, so the configuration cannot be
      # checked at build time. It is checked when the service starts instead.
      checkConfig = false;
      listenOn = [ "127.0.0.1" own vip ];
      listenOnIpv6 = [ "none" ];
      cacheNetworks = clients;
      # Everything outside our zones goes to the operator's resolvers, as handed
      # out by the router, without DNSSEC checking.
      forward = "only";
      forwarders = [ "80.58.61.250" "80.58.61.254" ];
      extraOptions = ''
        dnssec-validation no;
        allow-transfer { none; };
        notify no;
      '';
      extraConfig = ''
        include "${zoneDir}/${transferKey}.conf";
      '';
      zones = {
        ${domain} = zone domain;
        "1.168.192.in-addr.arpa" = zone "1.168.192.in-addr.arpa";
      };
    };

    # This machine's own lookups do not go through its resolver.
    networking.resolvconf.useLocalResolver = false;

    # The key is copied in by hand, before the group may exist on a new machine, so
    # its owner and mode are set here. root owns the directory, because tmpfiles
    # will not touch a root file inside another user's directory; named writes its
    # zone copies through the group, and the sticky bit keeps it off the key.
    systemd.tmpfiles.rules = [
      "d ${zoneDir} 1770 root named -"
      "z ${zoneDir}/${transferKey}.conf 0640 root named -"
    ];
    systemd.services.bind.preStart = lib.mkAfter ''
      ${config.services.bind.package}/bin/named-checkconf ${config.services.bind.configFile}
    '';

    # keepalived runs the health check as this user and ignores the check if it
    # does not exist, which would let a machine with a dead resolver keep the
    # floating address.
    users.users.keepalived_script = {
      isSystemUser = true;
      group = "keepalived_script";
    };
    users.groups.keepalived_script = { };

    services.keepalived = {
      enable = true;
      vrrpScripts.check_dns = {
        script = "${checkDns}";
        interval = 2;
        fall = 2;
        rise = 2;
      };
      vrrpInstances.DNS = {
        state = "BACKUP";
        inherit interface;
        virtualRouterId = 53;
        priority = 100;
        virtualIps = [ { addr = "${vip}/24"; } ];
        trackScripts = [ "check_dns" ];
      };
    };

    networking.firewall = {
      allowedTCPPorts = [ 53 ];
      allowedUDPPorts = [ 53 ];
      # VRRP (protocol 112) between the two machines.
      extraCommands = ''
        iptables -A nixos-fw -p 112 -j nixos-fw-accept
      '';
    };
  };
}
