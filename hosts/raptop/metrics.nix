# Host and systemd metrics for Prometheus in the cluster (homelab-k8s,
# apps/prometheus). The metrics page has no authentication, so only the
# cluster nodes that hold pods may reach it.
{ ... }:
{
  services.prometheus.exporters.node = {
    enable = true;
    port = 9100;
    enabledCollectors = [ "systemd" ];
  };

  networking.firewall.extraCommands = ''
    iptables -A nixos-fw -p tcp -s 192.168.1.48,192.168.1.52,192.168.1.61,192.168.1.62 --dport 9100 -j nixos-fw-accept
  '';
}
