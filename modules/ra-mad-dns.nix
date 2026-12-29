# Local names under ra.mad, and the floating address 192.168.1.10 that moves
# between this machine (backup) and naked (primary). keepalived drops the address
# when the resolver stops answering, so the other machine takes over.
#
# BIND here is the secondary: it copies the zones from the primary on naked, so
# the records live in one place, homelab-ansible. dnsmasq only hands out
# addresses (DHCP).
{ config, pkgs, lib, ... }:
let
  # DHCP from this machine, next to naked's. Turn on only together with
  # switching off the router's default pool.
  dhcp = true;
  domain = "ra.mad";
  vip = "192.168.1.10";
  own = "192.168.1.81";
  interface = "end0";

  primary = "192.168.1.48";
  # Temporary: BIND on naked uses a side port while its dnsmasq still has 53.
  primaryPort = 5300;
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
    masters = [ "${primary} port ${toString primaryPort} key \"${transferKey}\"" ];
    allowQuery = clients;
    extraConfig = "masterfile-format text;";
  };

  # Succeeds only if the local resolver answers for the floating address's name.
  checkDns = pkgs.writeShellScript "check-dns" ''
    ${pkgs.dig}/bin/dig +short +time=1 +tries=1 @127.0.0.1 dns.${domain} A \
      | ${pkgs.gnugrep}/bin/grep -qx ${vip}
  '';
in
{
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
      ${domain} = secondaryZone domain;
      "1.168.192.in-addr.arpa" = secondaryZone "1.168.192.in-addr.arpa";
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

  services.dnsmasq = {
    enable = true;
    # Do not make this machine's own lookups go through dnsmasq.
    resolveLocalQueries = false;
    settings = {
      # No DNS: BIND has port 53.
      port = 0;
      listen-address = [ "127.0.0.1" own vip ];
      bind-interfaces = true;
      domain = domain;
    } // lib.optionalAttrs dhcp {
      # Dynamic leases. naked has its own, separate range.
      dhcp-range = "192.168.1.160,192.168.1.199,255.255.255.0,24h";
      dhcp-option = [ "option:router,192.168.1.1" "option:dns-server,${vip}" ];
      # MAC addresses stay out of this public repository. The file is copied
      # here from the private homelab-ansible repository.
      dhcp-hostsfile = "/var/lib/dnsmasq/reservations";
      # Let naked answer first.
      dhcp-reply-delay = 2;
    };
  };

  boot.kernel.sysctl."net.ipv4.ip_nonlocal_bind" = 1;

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
    allowedUDPPorts = [ 53 ] ++ lib.optional dhcp 67;
    # VRRP (protocol 112) between the two machines.
    extraCommands = ''
      iptables -A nixos-fw -p 112 -j nixos-fw-accept
    '';
  };
}
