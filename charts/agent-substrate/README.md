# Agent Substrate

Helm chart for [Agent Substrate](https://github.com/agent-substrate/substrate) **v1.0.0**.

Installs the control plane (`ateapi`, `atelet`, router/egress, …), CRDs, default `gvisor` SandboxConfig, optional bundled Postgres, and **WorkerPool** CRs from values. Images default to the OpenCSG ACR mirror.

This chart is the supported install path for CSGHub staging and other clusters. Do **not** use `ate-setup` in operator runbooks.

## Requirements

- Kubernetes 1.32+ (validated against ACK 1.34)
- Helm 3
- `kubectl-ate` **v1.0.0** (identity bootstrap only)
- Object storage bucket (S3 / MinIO / OSS-compatible) reachable from the cluster
- Nodes that can pull `opencsg-registry.cn-beijing.cr.aliyuncs.com/opencsghq/agent-substrate/substrate/*:v1.0.0`

## Install

```bash
# 1) Identity + namespaces (once per cluster)
#    Creates ate-system and podcertificate-controller-system if missing,
#    then CA/JWT pool Secrets via kubectl-ate (formats Helm cannot invent).
#    Re-run is safe: existing Secrets are kept.
./charts/agent-substrate/scripts/bootstrap-identity.sh ate-system

# 2) Copy examples/values.yaml, set objectStore.bucket/endpoint/region,
#    and either create the Secret (below) or set accessKey/secretKey.
# 3) Install. Keep namespace.create=false (default).
helm dependency update ./charts/agent-substrate
helm upgrade --install agent-substrate ./charts/agent-substrate \
  --namespace ate-system --create-namespace \
  -f path/to/your-values.yaml \
  --wait --timeout 20m
```

`--create-namespace` is a safety net if the release NS is missing; bootstrap
normally creates it. Do **not** set `namespace.create: true` after bootstrap
unless you first adopt those Namespaces with Helm ownership labels.

### Object store (configure once)

`bucket`, `endpoint`, and `region` have **no chart defaults** — set them in
your values file (copy `examples/values.yaml` and fill them in).
`snapshotLocation` defaults to `gs://{{ bucket }}/` when omitted (`gs://` is
required even for S3).

**Create a Secret in the release namespace** (preferred; same `OBJECT_STORE_*`
keys as csghub/runner), then point values at it:

```bash
# Create the bucket in your S3/OSS console first, then:
kubectl -n ate-system create secret generic substrate-objectstore \
  --from-literal=OBJECT_STORE_ENDPOINT=https://oss-cn-beijing.aliyuncs.com \
  --from-literal=OBJECT_STORE_ACCESS_KEY='...' \
  --from-literal=OBJECT_STORE_SECRET_KEY='...' \
  --from-literal=OBJECT_STORE_REGION=cn-beijing \
  --from-literal=OBJECT_STORE_BUCKET=my-agent-substrate-bucket
```

```yaml
objectStore:
  backend: s3
  bucket: my-agent-substrate-bucket
  endpoint: https://oss-cn-beijing.aliyuncs.com
  region: cn-beijing
  pathStyle: true
  existingSecret: substrate-objectstore
```

**Or** omit `existingSecret` and set `accessKey` / `secretKey` in values so
the chart creates `<release>-objectstore` (do not commit real credentials):

```yaml
objectStore:
  backend: s3
  bucket: my-agent-substrate-bucket
  endpoint: https://oss-cn-beijing.aliyuncs.com
  region: cn-beijing
  pathStyle: true
  accessKey: "..."
  secretKey: "..."
```

If CSGHub already has an `OBJECT_STORE_*` Secret in another namespace, copy it
into `ate-system` (Helm cannot mount cross-namespace) and set `existingSecret`
to that name.

### PostgreSQL (bundled by default)

Leave `postgres.bundled: true`. The chart:

1. Deploys the Postgres StatefulSet
2. Runs Substrate role/schema setup on the postgres `postStart` hook
3. Writes cert-auth DSNs into `ate-api-server-secret-envvars`

Keep `api.postgres.schema: substrate` and the default `substrate_*` roles.
For an external database set `postgres.bundled: false` and
`postgres.external.existingSecret` instead.

## Values (high level)

| Key | Purpose |
| --- | --- |
| `namespace.create` | Chart-managed Namespaces (release + `podcertificate-controller-system`); default **false** — use bootstrap / `--create-namespace` |
| `images.repo` / `images.tag` | Substrate image prefix and tag |
| `objectStore.*` | S3/GCS for `objectstore-plugin` + `snapshotLocation` (CSGHub `OBJECT_STORE_*` Secret keys) |
| `agentgateway.requestParking.*` | Capacity park window (default `30s` / `1024` / `100ms` / `1.1`) |
| `agentgateway.requestTimeout` | Until response headers; size ≥ wakeupProbe + park budget (default `300s`) |
| `agentgateway.egressRequestTimeout` | Per upstream request from actors through the egress gateway (HTTPS-intercepted and HTTP), incl. LLM calls (default `3600s`; empty = agentgateway default) |
| `actorDefaults.wakeupProbe.timeoutSeconds` | Suggested ActorTemplate probe timeout (default `120`) |
| `actorDefaults.egress.allowAll` | Ships allow-all egress policy YAML in ConfigMap (default `true`) |
| `postgres.bundled` | Bundled Postgres StatefulSet (default `true`); auto DSNs + role setup |
| `postgres.image.*` | Bundled image (ACR `opencsghq/postgres:18-alpine`, Substrate digest) |
| `workerPools[]` | `WorkerPool` CRs (`enabled`, name, replicas, labels, resources, tolerations) |
| `workerPools[].hpa` | Optional HPA on the pool (`enabled: false` by default) |
| `atenet.dataplane` | `agentgateway` (default) |
| `atenet.router.replicas` | `atenet-router` Deployment replicas (default `2`) |
| `atenet.router.plaintextPorts.enabled` | Expose plaintext HTTP `:80` and CONNECT `:8081` on `atenet-router` (default `false`) |
| `atenet.egress.replicas` | `atenet-egress` Deployment replicas (default `3`) |
| `atenet.egress.logLevel` | `atenet-egress` `RUST_LOG` level (default `info`) |
| `gvisor.assetBaseURL` | Base URL for the gVisor release tarballs (`<base>/releases/release/<tag>/<arch>/gvisor.tar.zstd`), read through the object-store plugin. For `backend: s3`, mirror them to `s3://<bucket>/gvisor` (no `https://`). Default empty = `gs://gvisor` |
| `atelet.snapshotDetachDelay` | atelet `--snapshot-detach-delay`: how long a suspended actor's latest snapshot stays on its node, so a resume there restores from local disk; the actor stays pinned to that node until then. Longer keeps more resumes fast and uses more node disk under `/var/lib/ate` (default `8h`; use `15m` for high-churn bench/batch; empty = upstream `30m`) |
| `atelet.tolerations` | Extra tolerations appended to the `atelet` DaemonSet (match dedicated WorkerPool node taints, e.g. `dedicated=scion-bench:NoSchedule`) |
| `credentialProvider.enabled` | Deploys the `k8s.io` credential provider and registers it with the egress gateway (default `true`) |
| `egress.csghub.*` | Built-in `csghub` egress credential provider (`enabled`, `host: csghub-user.csghub.svc:8099`, `mtls: true` using PodIdentity mTLS) |
| `egress.credentialProviders[]` | Extra raw egress credential providers (`uriAuthority`, `target`) appended after `k8s.io` and `csghub` |
| `otel.endpoint` | OTLP gRPC collector for `ate-otel-config` (`OTEL_EXPORTER_OTLP_ENDPOINT`); default `http://otel-collector.trace.svc:4317` (the shared collector in namespace `trace`) |
| `otel.routerAddress` | atenet-router `AGENTGATEWAY_OTLP_ADDRESS` (`host:port`); empty = `otel.endpoint` without its scheme |
| `otel.exporters.{logs,traces,metrics}` | Control plane `OTEL_*_EXPORTER` (defaults: `logs: otlp,console`, `traces: otlp`, `metrics: otlp,prometheus`) |
| `otel.workerExporters.{logs,traces,metrics}` | Worker `ATE_WORKER_OTEL_*_EXPORTER` (defaults: `otlp` for logs/traces/metrics so actor usage, lifecycle, and crash events flow out of the box) |
| `otel.extraData` | Extra `ate-otel-config` keys, e.g. `OTEL_METRIC_EXPORT_INTERVAL: "10000"` |
| `api.otelLogsExporter` | Explicit `OTEL_LOGS_EXPORTER` on `ate-api-server` (default `otlp,console`) |
| `api.allowedNamespaces` | Optional namespace names admitted to `ate-api-server:443` in addition to `ate.dev/api-access=true` |

See chart `values.yaml`, `examples/values.yaml`, and `examples/values-scion-bench.yaml` (100-agent benchmark overlay).

## WorkerPools

Each enabled entry under `workerPools` becomes an `ate.dev/v1` WorkerPool. The default label `opencsg.com/worker-pool: csghub-default` is the Runner selector. Set `enabled: true` on `scion-agent-pool` (or layer `examples/values-scion-bench.yaml`) for dedicated 32C/66Gi benchmark nodes tainted `dedicated=scion-bench:NoSchedule`.

### Optional HPA

Set `workerPools[].hpa.enabled: true` to create an `autoscaling/v2` HPA that
scales the WorkerPool via `/scale` on
`ate_workerpool_workers{state=at_capacity}` (External AverageValue, default
`0.7` ≈ 30% idle headroom).

Prerequisites (not installed by this chart):

1. Prometheus scrapes `ate-api-server` `:9090/metrics`
2. prometheus-adapter exposes `ate_workerpool_workers` on `external.metrics.k8s.io`

When HPA is enabled, Helm uses `lookup` to keep the live `spec.replicas` on
upgrade so it does not reset the HPA; first install uses `hpa.minReplicas`.
Align `replicas` with `hpa.minReplicas` in values. The metric is most accurate
when workers are near one actor each; multi-slot workers understate fill.

## Telemetry (OTLP)

`otel.*` renders ConfigMap `ate-otel-config`. Every control plane component
reads it via `envFrom`, and `ate-controller` copies it into the worker pods it
creates. The atenet-router gateway takes the same collector from
`otel.routerAddress` (derived from `otel.endpoint` when empty).

To send the per-actor events `ate.actor.usage_sampled`, `ate.actor.state_changed`,
and `ate.actor.crashed` to a collector in namespace `trace` (enabled by default in `values.yaml`):

```yaml
otel:
  endpoint: http://otel-collector.trace.svc:4317
  exporters:
    logs: "otlp,console"
    traces: otlp
    metrics: "otlp,prometheus"
  workerExporters:
    logs: otlp
    traces: otlp
    metrics: otlp
  extraData:
    OTEL_METRIC_EXPORT_INTERVAL: "10000"
```

> **Restart after a change.** `helm upgrade` updates the ConfigMap but does not
> restart its consumers (their pod templates do not change). Run
> `kubectl -n ate-system rollout restart deploy/ate-controller` (and the other
> consumers: `ate-api-server`, `atelet`, `atenet-router`, `atenet-egress`).
> Restarting `ate-controller` re-creates the worker pods of **every WorkerPool**,
> so plan it as a WorkerPool rollout.

### Forwarding actor events to CSGHub runner

The workers export over OTLP gRPC through the atelet relay to `otel.endpoint`.
The collector must have a `logs` pipeline that forwards the actor events to the
runner's OTLP/HTTP receiver (runner chart `substrate.usageReceiver.port`, see
[runner README](../runner/README.md)). The csghub chart can install one with
`global.substrate.enabled: true`; then set `otel.endpoint` to
`http://<csghub release>-opentelemetry-collector.<csghub namespace>.svc:4317`
(see the [csghub README](../csghub/README.md#agent-substrate-usage-events)).
For a separate
[opentelemetry-collector](https://github.com/open-telemetry/opentelemetry-helm-charts)
Helm release, such as the shared one in namespace `trace`, add to its values (collector 0.141+;
filter conditions **drop** what they match, so this keeps only the three actor lifecycle/usage events
unsampled for idle-guard and crash observability; authoritative billing lives in control-plane accounting):

```yaml
config:
  exporters:
    otlphttp/runner:
      # <runner-svc>.<ns>.svc:<substrate.usageReceiver.port>; the exporter
      # appends /v1/logs.
      endpoint: http://csghub-runner.csghub.svc:4318
      compression: gzip
  processors:
    filter/ate-actor-events:
      error_mode: ignore
      logs:
        log_record:
          - 'event_name != "ate.actor.usage_sampled" and event_name != "ate.actor.state_changed" and event_name != "ate.actor.crashed"'
  service:
    pipelines:
      logs:
        receivers: [otlp]
        processors: [memory_limiter, filter/ate-actor-events, batch]
        exporters: [otlphttp/runner]
```

The runner receiver reads at most 8 MiB per request; keep the `batch` processor
size well below that (the defaults are fine). Restrict who can reach the
receiver with the runner chart's NetworkPolicy, since it is unauthenticated.

## Upgrade / CRDs

Helm installs CRDs from `crds/` on first install only. CRD upgrades require a reviewed apply of newer CRD YAML from the pinned Substrate release.

## Actor defaults (wakeup + egress)

Helm installs ConfigMap `agent-substrate-actor-defaults` with:

- `wakeupProbe.timeoutSeconds` — set this on each ActorTemplate container probe
  (Substrate API default is 30; chart default is **120**)
- `egress-allow-all.yaml` — when `actorDefaults.egress.allowAll` is true

ActorTemplate / Actor / EgressPolicy are Substrate API objects. Create them with
Runner or `kubectl-ate`. Example allow-all apply:

```bash
kubectl ate create egress-policy -a <atespace> \
  -f charts/agent-substrate/examples/egress-allow-all.yaml
```

## Out of scope

- Creating ActorTemplate / Actor / EgressPolicy resources via Helm
- microVM sandbox class
- Embedding as a `csghub` umbrella subchart (planned later, disabled by default)

## Upstream pin

| Field | Value |
| --- | --- |
| Substrate | v1.0.0 (`b34fbee742906494b5eb4f1f36987176bf8770a4`) |
| Image repo | `opencsg-registry.cn-beijing.cr.aliyuncs.com/opencsghq/agent-substrate/substrate` |
