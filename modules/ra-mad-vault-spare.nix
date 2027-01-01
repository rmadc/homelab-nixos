# A spare for the Vault in the cluster (homelab-k8s, apps/vault). It is off. Every
# night this machine fetches the newest copies of Vault from Garage (and Vault's
# image, if it lacks it), and
# "vault-spare start" turns the last one into a working Vault, with nothing else
# alive. docs/octopi-operations.md has the steps.
{ pkgs, ... }:
let
  name = "vault.ra.mad";
  own = "192.168.1.81";
  garage = "https://pitufa.ra.mad:3443";
  bucket = "vault-snapshot-bucket";
  # The version in the cluster, or newer: never older than the copy.
  image = "hashicorp/vault:2.2.2";
  # Downloading takes minutes here, and may not be possible when it is needed.
  fetchImage = "docker image inspect ${image} > /dev/null 2>&1 || docker pull -q ${image}";

  settings = pkgs.writeText "vault-spare.hcl" ''
    ui            = true
    disable_mlock = true
    api_addr      = "https://${name}"
    cluster_addr  = "http://127.0.0.1:8201"

    # Reachable only from this machine's containers; the gateway does HTTPS.
    listener "tcp" {
      tls_disable = 1
      address     = "0.0.0.0:8200"
    }

    storage "raft" {
      path    = "/vault/file"
      node_id = "vault-spare"
    }
  '';

  # What the gateway (homelab-compose, octopi/gateway) serves while the spare runs.
  site = pkgs.writeText "vault.caddy" ''
    ${name} {
      tls /sites/vault.pem /sites/vault.key
      reverse_proxy vault-spare:8200
    }
  '';

  vaultSpare = pkgs.writeShellApplication {
    name = "vault-spare";
    runtimeInputs = with pkgs; [ coreutils curl docker findutils gnugrep jq systemd ];
    text = ''
      usage() {
        echo "vault-spare status      which copies are here, and whether it runs"
        echo "vault-spare start       start from the newest copy, for real"
        echo "vault-spare rehearse    the same while the real Vault is alive; then stop"
        echo "vault-spare stop        stop, and forget everything it holds"
        exit 2
      }
      in_vault() { docker exec -e VAULT_ADDR=http://127.0.0.1:8200 "$@"; }
      state() { { in_vault vault-spare vault status -format=json || true; } | jq -r "$1"; }
      wait_for() {
        for _ in $(seq 60); do
          [ "$(state "$1" 2>/dev/null)" != "$2" ] || return 0
          sleep 1
        done
        echo "Vault did not get ready ($1). See: journalctl -u docker-vault-spare" >&2
        exit 1
      }
      reload_gateway() {
        local said
        said=$(docker exec gateway-caddy-1 caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile 2>&1) \
          || { echo "The gateway was not reloaded: $said" >&2; return 1; }
      }
      copies() { find /var/lib/vault-spare/snapshots -name 'vault-*.snap' | sort; }

      stop() {
        rm -f /var/lib/vault-spare/caddy/vault.caddy /var/lib/vault-spare/caddy/vault.pem /var/lib/vault-spare/caddy/vault.key
        reload_gateway || true
        systemctl stop docker-vault-spare
        rm -rf /var/lib/vault-spare/data
      }

      start() {
        copy=$(copies | tail -1)
        [ -n "$copy" ] || { echo "There is no copy of Vault here." >&2; exit 1; }
        [ ! -e /var/lib/vault-spare/data ] || { echo "It holds data already. First: vault-spare stop" >&2; exit 1; }
        # Better now than after typing the keys.
        reload_gateway
        # Before the service starts: the waits below are too short for a download.
        ${fetchImage}
        echo "Starting from $(basename "$copy")"
        # The user "vault" inside the image.
        install -d -m 0700 -o 100 -g 1000 /var/lib/vault-spare/data
        systemctl start docker-vault-spare
        wait_for .initialized false

        # An empty Vault needs a key of its own before it takes a copy. The copy
        # replaces both that key and that token.
        first=$(in_vault vault-spare vault operator init -key-shares=1 -key-threshold=1 -format=json)
        in_vault vault-spare vault operator unseal "$(jq -r '.unseal_keys_b64[0]' <<< "$first")" > /dev/null
        wait_for .is_self true
        docker cp -q "$copy" vault-spare:/tmp/vault.snap
        docker exec -u root vault-spare chown vault /tmp/vault.snap
        VAULT_TOKEN=$(jq -r .root_token <<< "$first")
        export VAULT_TOKEN
        in_vault -e VAULT_TOKEN vault-spare vault operator raft snapshot restore -force /tmp/vault.snap
        unset VAULT_TOKEN first
        # The restore goes on after the command ends. A restart afterwards makes sure
        # that Vault is sealed with the real keys.
        sleep 5
        systemctl restart docker-vault-spare
        wait_for .initialized true
        wait_for .sealed true

        echo "Now three of the real unseal keys. What you type stays hidden."
        while [ "$(state .sealed)" != false ]; do
          read -rsp 'Unseal Key: ' key
          echo
          # On standard input: an argument would show in the list of processes.
          printf %s "$key" | in_vault -i vault-spare vault write sys/unseal key=- > /dev/null 2>&1 \
            || echo "Vault refused. One wrong key spoils all three." >&2
          echo "Keys so far: $(state .progress) of $(state .t)"
        done
        unset key
        wait_for .is_self true

        # Its own certificate, signed by itself: the copy holds the intermediate.
        echo "Your Vault password (login ra), to make the certificate for ${name}."
        until [ -n "''${VAULT_TOKEN:-}" ]; do
          read -rsp 'Password: ' password
          echo
          VAULT_TOKEN=$(printf %s "$password" | in_vault -i vault-spare \
            vault login -token-only -method=userpass username=ra password=-) || echo "Vault refused it." >&2
        done
        unset password
        export VAULT_TOKEN
        certificate=$(in_vault -e VAULT_TOKEN vault-spare \
          vault write -format=json pki/issue/hand common_name=${name} ttl=2160h)
        in_vault -e VAULT_TOKEN vault-spare vault token revoke -self > /dev/null
        unset VAULT_TOKEN
        (
          umask 077
          jq -r '.data.certificate, .data.ca_chain[]' <<< "$certificate" > /var/lib/vault-spare/caddy/vault.pem
          jq -r '.data.private_key' <<< "$certificate" > /var/lib/vault-spare/caddy/vault.key
          cp ${site} /var/lib/vault-spare/caddy/vault.caddy
        )
        reload_gateway
        for _ in $(seq 20); do
          curl -fsS --cacert ${./ra-root-ca.crt} --resolve ${name}:443:${own} \
            https://${name}/v1/sys/health -o /dev/null 2>/dev/null && return 0
          sleep 1
        done
        echo "Vault runs, but https://${name} does not answer on this machine." >&2
        exit 1
      }

      [ "$(id -u)" -eq 0 ] || { echo "Run it as root." >&2; exit 1; }
      case "''${1:-}" in
        status)
          systemctl is-active docker-vault-spare || true
          copies | tail -5
          ;;
        start)
          if curl -fsSk --max-time 5 https://${name}/v1/sys/health -o /dev/null 2>/dev/null; then
            echo "The real Vault answers. Two live Vaults drift apart: use rehearse." >&2
            exit 1
          fi
          start
          echo "The spare Vault works. Now point the name at it:"
          echo "  naked alive: ${name} to ${own} in homelab-ansible, and deploy"
          echo "  naked dead:  dns-primary on && dns-primary set ${name} ${own}"
          ;;
        rehearse)
          # Stops it whatever happens.
          trap stop EXIT
          start
          echo "The rehearsal worked: the newest copy opens and serves https://${name}."
          ;;
        stop) stop ;;
        *) usage ;;
      esac
    '';
  };
in
{
  virtualisation.oci-containers.containers.vault-spare = {
    inherit image;
    autoStart = false;
    cmd = [ "server" ];
    volumes = [
      "${settings}:/vault/config/vault.hcl:ro"
      "/var/lib/vault-spare/data:/vault/file"
    ];
    # The gateway's network. No port is open on this machine.
    networks = [ "proxy" ];
    extraOptions = [ "--memory=256m" ];
  };

  environment.systemPackages = [ vaultSpare ];

  systemd.tmpfiles.rules = [
    "d /var/lib/vault-spare 0700 root root -"
    "d /var/lib/vault-spare/snapshots 0700 root root -"
    "d /var/lib/vault-spare/caddy 0700 root root -"
  ];

  systemd.services.vault-spare-pull = {
    description = "Fetch the newest copies of Vault from Garage";
    wants = [ "network-online.target" ];
    after = [ "network-online.target" ];
    startAt = "03:00";
    path = with pkgs; [ coreutils docker findutils gnugrep rclone ];
    environment = {
      RCLONE_CONFIG = "";
      RCLONE_CONFIG_GARAGE_TYPE = "s3";
      RCLONE_CONFIG_GARAGE_PROVIDER = "Other";
      RCLONE_CONFIG_GARAGE_ENDPOINT = garage;
      RCLONE_CONFIG_GARAGE_REGION = "garage";
      # Garage's certificate is from the home root.
      RCLONE_CA_CERT = "${./ra-root-ca.crt}";
    };
    serviceConfig = {
      Type = "oneshot";
      # The bucket's read-only key. Not in this public repository: sent by
      # homelab-ansible/scripts/send-octopi-vault-key.ps1.
      EnvironmentFile = "/var/lib/vault-spare/garage.env";
      UMask = "0077";
      ProtectSystem = "strict";
      ReadWritePaths = [ "/var/lib/vault-spare/snapshots" ];
      ProtectHome = true;
      PrivateTmp = true;
      NoNewPrivileges = true;
    };
    # "copy", not "sync": an emptied bucket must not empty this folder. It fails
    # when the newest copy is over two days old, and then shows as a failed service.
    script = ''
      # So it is already here on the day the spare is needed.
      ${fetchImage}
      cd /var/lib/vault-spare/snapshots
      rclone copy --include 'vault-*.snap' garage:${bucket} .
      find . -name 'vault-*.snap' | sort | head -n -30 | xargs -r rm --
      find . -name 'vault-*.snap' -mtime -2 | grep -q . || {
        echo "The newest copy is over two days old." >&2
        exit 1
      }
    '';
  };
  systemd.timers.vault-spare-pull.timerConfig.Persistent = true;
}
