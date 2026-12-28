# Log shippers

The Alloy files that send each machine's logs to Loki. Loki, Grafana and
Prometheus run in the cluster
([homelab-k8s](https://github.com/rmadc/homelab-k8s)).

| File | For | Reads |
|---|---|---|
| `alloy/nexus-files.alloy` | Any speaker | The Nexus log files, from `NEXUS_LOGS_DIR`, host label from `LOG_HOST` |
| `alloy/install-alloy-windows.ps1` | A Windows speaker | Installs Alloy (SHA-256 checked) in `~\alloy` and starts it at logon as the task `Nexus Alloy` |
| `alloy/journal-raptop.alloy` | RAPTOP | The `nexus-adapter.service` journal |
| `alloy/docker-octopi.alloy` | octopi | The Docker logs of the `nexus-audio` Compose project, through `containers/alloy-octopi/` |

A sender must trust the lab's root certificate (`modules/ra-root-ca.crt`).

On Windows the install needs one elevated run, to register the Event Log source
`Alloy`:

```powershell
pwsh install-alloy-windows.ps1 -LokiUrl https://loki.clusterfuck.ra.mad/loki/api/v1/push -LogHost THINKPAD
```

Alloy's own log is `~\alloy\logs\alloy.log`. It keeps the lines Loki has not
taken on disk and sends them later; Loki accepts them for up to 30 days.
