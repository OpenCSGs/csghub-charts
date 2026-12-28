# Agent Substrate

Helm chart for [Agent Substrate](https://github.com/agent-substrate/substrate) **v1.1.0**.

Installs the control plane (`ateapi`, `atelet`, router/egress, …), CRDs, default `gvisor` SandboxConfig, optional bundled Postgres, and **WorkerPool** CRs from values. Substrate images use the OpenCSG ACR mirror. The API server uses the patched tag `v1.1.0-jwks.1`.

This chart is the supported install path for CSGHub staging and other clusters. Do **not** use `ate-setup` in operator runbooks.

## Requirements

| Component | Requirement |
| --- | --- |
| Kubernetes | Chart minimum 1.32+ (validated on ACK 1.34). CSGHub staging baseline 1.37+. |
| Worker nodes | CSGHub staging uses Linux kernels newer than 6.7. See [worker placement](#optional-worker-placement) for mixed clusters. |
| User namespaces | Set `user.max_user_namespaces` high enough for peak sandbox concurrency on each worker node. `15000` is an example. |
| gVisor | Workers need access to the [v9 runtime archive](#upgrade--crds) for their architecture (`release-20261207.3`). |
| Tools | Helm 3 and `kubectl-ate` v1.1.0 for identity bootstrap. |
| Object storage | The cluster must be able to access an S3, MinIO or OSS bucket. |
| Images | Nodes must be able to pull `ateapi:v1.1.0-jwks.1` and the other `v1.1.0` Substrate images from the [image repository](#upstream-pin). |
| rclone CSI (optional) | When `rcloneCsi.enabled` is true, workers need `/dev/fuse` and access to the external volume’s S3 or MinIO endpoint. |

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
| `atenet.router.replicas` | `atenet-router` Deployment replicas (default `1`) |
| `atenet.router.networkPolicy.allowedNamespaces` | Optional namespace allowlist for `atenet-router` ingress (`:8443/:8444`); empty keeps open ingress (including external Gateways/LoadBalancers), whereas a non-empty list restricts ingress strictly to pods in those namespaces |
| `atenet.router.plaintextPorts.enabled` | Expose plaintext HTTP `:80` and CONNECT `:8081` on `atenet-router` (default `false`) |
| `atenet.egress.replicas` | `atenet-egress` Deployment replicas (default `1`) |
| `atenet.egress.logLevel` | `atenet-egress` `RUST_LOG` level (default `info`) |
| `gvisor.assetBaseURL` | Base URL for the gVisor release tarballs (`<base>/releases/release/<tag>/<arch>/gvisor.tar.zstd`), read through the object-store plugin. For `backend: s3`, mirror them to `s3://<bucket>/gvisor` (no `https://`). Default empty = `gs://gvisor` |
| `atelet.snapshotDetachDelay` | atelet `--snapshot-detach-delay`: how long a suspended actor's latest snapshot stays on its node, so a resume there restores from local disk; the actor stays pinned to that node until then. Longer keeps more resumes fast and uses more node disk under `/var/lib/ate` (default `8h`; empty = upstream `30m`) |
| `atelet.tolerations` | Extra tolerations appended to the `atelet` DaemonSet (match dedicated WorkerPool node taints) |
| `credentialProvider.enabled` | Deploys the `k8s.io` credential provider and registers it with the egress gateway (default `true`) |
| `egress.csghub.*` | Built-in `csghub` egress credential provider (`enabled: true`, `host: csghub-user.csghub.svc:8099`, `mtls: true` using PodIdentity mTLS); set `enabled: false` to omit, or override `host` for a different csghub release/namespace |
| `egress.credentialProviders[]` | Extra raw egress credential providers (`uriAuthority`, `target`) appended after `k8s.io` and `csghub` |
| `otel.endpoint` | OTLP gRPC collector for `ate-otel-config` (`OTEL_EXPORTER_OTLP_ENDPOINT`); default `http://otel-collector.trace.svc:4317` (the shared collector in namespace `trace`) |
| `otel.routerAddress` | atenet-router `AGENTGATEWAY_OTLP_ADDRESS` (`host:port`); empty = `otel.endpoint` without its scheme |
| `otel.exporters.{logs,traces,metrics}` | Control plane `OTEL_*_EXPORTER` (defaults: `logs: otlp,console`, `traces: otlp`, `metrics: otlp,prometheus`) |
| `otel.workerExporters.{logs,traces,metrics}` | Worker `ATE_WORKER_OTEL_*_EXPORTER` (defaults: `otlp` for logs/traces/metrics so actor usage, lifecycle, and crash events flow out of the box) |
| `otel.extraData` | Extra `ate-otel-config` keys, e.g. `OTEL_METRIC_EXPORT_INTERVAL: "10000"` |
| `api.otelLogsExporter` | Explicit `OTEL_LOGS_EXPORTER` on `ate-api-server` (default `otlp,console`) |
| `api.allowedNamespaces` | Optional namespace names admitted to `ate-api-server:443` in addition to `ate.dev/api-access=true` |
| `rcloneCsi.enabled` | Install the optional rclone CSI controller, node DaemonSet, RBAC, and `CSIDriver` (default `false`); register the `v1.1+` `CsiDriver` via `scripts/register-rclone-csi-driver.sh` |
| `rcloneCsi.namespace` | Namespace for the rclone CSI namespaced resources and any legacy runner-managed `rcred-*` Secrets (default `csi-rclone`; empty uses the release namespace) |
| `rcloneCsi.createNamespace` | Create `rcloneCsi.namespace` (default `false`; leave false when the namespace already exists without Helm ownership labels) |
| `rcloneCsi.enableExternalVolumes` | Add `--preview=ExternalVolumes` to `ate-api-server` when rclone CSI and the control plane are enabled (default `true`) |
| `rcloneCsi.image.*` | Driver image pin `opencsg-registry.cn-beijing.cr.aliyuncs.com/opencsghq/csi-driver-rclone-csghub:20261228-csghub-amd64` (linux/amd64, includes `/usr/local/bin/csghub-cred` and credential-handle support) and OpenCSG-mirrored sidecar images; override `rcloneCsi.image.rclone.repository`/`tag`/`digest` for another registry, architecture or legacy driver |
| `rcloneCsi.driver.name` | Kubernetes `CSIDriver` name / provisioner name (`rclone.csi.veloxpack.io`) |
| `rcloneCsi.csiDriverConfig.*` | Legacy `ate.dev/v1` `CSIDriverConfig` toggle (default `false`; removed in Substrate v1.1.0, only usable on clusters upgraded from 0.2.x that still carry the legacy CRD) |
| `rcloneCsi.controller.*` | Controller Deployment/Service settings (replicas, logging, scheduling, resources, service port/type, extra args/env) |
| `rcloneCsi.node.*` | Node DaemonSet settings (logging, scheduling, update strategy, kubelet/plugin/ate paths, per-container resources) |
| `rcloneCsi.serviceAccount.create` / `rcloneCsi.rbac.create` | Create the controller/node ServiceAccounts and node `ClusterRole`/`ClusterRoleBinding` (default `true`) |

See chart `values.yaml` and `examples/values.yaml`.

## Direct Kubernetes JWKS endpoint

The chart defaults to the patched API server and the in-cluster key endpoint.
This avoids malformed or unreachable `jwks_uri` values in Kubernetes discovery.

```yaml
images:
  overrides:
    ateapi:
      tag: v1.1.0-jwks.1
identity:
  jwksURL: https://kubernetes.default.svc/openid/v1/jwks
```

The default URL applies only to the issuer `https://kubernetes.default.svc`.
Other issuers use discovery unless you supply a different direct URL.
Set `identity.jwksURL: ""` to use discovery with any issuer.

Stock v1.1.0 rejects the field. Clear it before switching to the stock image.
The API server inherits `images.repo`. Set `images.overrides.ateapi.repository`
to use a separate mirror for the API server.
When the chart manages the ConfigMap, changing the URL rolls the API pods.
With `identity.createConfigMaps: false`, edit the provider in the externally
managed `ate-api-authentication` ConfigMap and restart the API deployment.

Use a trusted HTTPS endpoint on the issuer host and port for ServiceAccount
authentication. The server requests keys directly without redirects or
discovery.

## rclone CSI external volumes (optional)

`rcloneCsi.enabled: true` installs `csi-driver-rclone` for S3-backed sandbox
external volumes and CSGDrive workspaces. The default driver pin is the CSGHub
image `opencsg-registry.cn-beijing.cr.aliyuncs.com/opencsghq/csi-driver-rclone-csghub:20261228-csghub-amd64`
(linux/amd64). It maps CSI `mountOptions` onto rclone mount flags and adds the
CSGHub credential-handle flow: the node plugin writes a per-volume
`credential_process` file under `/var/lib/ate/rclone-creds` and invokes
`/usr/local/bin/csghub-cred`, which calls the runner-local credential route.
The image supports `credentialHandle` / `credentialRunnerURL` and chunked
`configData_XX` and serves both the controller and node plugin. For another CPU
architecture or a legacy `node-publish-secret` driver, override
`rcloneCsi.image.rclone.repository`/`tag`/`digest`.

The namespaced resources (controller Deployment/Service, node DaemonSet,
ServiceAccounts, and any legacy runner-managed `rcred-*` Secrets) live in
`rcloneCsi.namespace`, which defaults to `csi-rclone` even when the release
namespace is `ate-system`. Pre-create that namespace, or set
`rcloneCsi.createNamespace: true` on a fresh install. The chart renders:

- controller `Deployment`/`Service` (`csi-rclone-controller`, port `10000`)
- node `DaemonSet` (`csi-rclone-node`) with `liveness-probe`,
  `node-driver-registrar` and `rclone` containers, kubelet socket/registration
  paths, and `Bidirectional` mounts for `/var/lib/kubelet/pods` and `/var/lib/ate`
- node `ServiceAccount` RBAC (`rclone-csi-node-role` / `rclone-csi-node-binding`)
- Kubernetes `CSIDriver` for `rclone.csi.veloxpack.io` (with node plugin socket at
  `<node.kubeletDir>/plugins/rclone.csi.veloxpack.io/csi.sock` as required by
  Substrate v1.1.0 `atelet`)
- `--preview=ExternalVolumes` on `ate-api-server` unless
  `rcloneCsi.enableExternalVolumes: false`

Substrate v1.1.0 removed the `CSIDriverConfig` CRD; `ate-api-server` reads only
API-managed `CsiDriver` records. After installing or upgrading an existing
rclone CSI deployment to v1.1.0, register `CsiDriver/csi-rclone` once per
cluster (existing rclone external volumes will not work until this runs):

```bash
./charts/agent-substrate/scripts/register-rclone-csi-driver.sh csi-rclone csi-rclone-controller 10000
kubectl ate --preview get csi-driver csi-rclone
```

Set the CSGHub runner helper identity to match the csi-rclone node plugin (see
the runner chart README):

```yaml
rcloneCsi:
  enabled: true
  image:
    rclone:
      repository: opencsg-registry.cn-beijing.cr.aliyuncs.com/opencsghq/csi-driver-rclone-csghub
      tag: "20261228-csghub-amd64"
runner:
  substrate:
    volumeCredentialHelperNamespace: "csi-rclone"
    volumeCredentialHelperServiceAccount: "csi-rclone-node-sa"
    rcloneSecretNamespace: "csi-rclone"  # legacy rcred-* Secrets only
```

The runner chart derives `STARHUB_SERVER_SUBSTRATE_VOLUME_CREDENTIAL_RUNNER_URL`
from the actual runner Service name/namespace and grants `tokenreviews` create
permission; override `runner.substrate.volumeCredentialRunnerURL` only when
the helper must reach the runner through another address. The runner also needs
`get`, `list`, `create` and `delete` on `StorageClasses` (granted by the
chart's Substrate ClusterRole). Existing rclone-backed actors should be stopped
before uninstalling the driver; remove runner-created legacy rclone
`StorageClass` resources and `rcred-*` Secrets if you plan to recreate the
driver elsewhere. The node plugin is privileged, requires `SYS_ADMIN`, and uses
`hostNetwork: true`; restrict access to `rcloneCsi.namespace`. The node plugin
mounts `/var/lib/ate` for the per-volume `rclone-creds` files, and its
ServiceAccount token is used for the helper's runner request; keep the node
pod's default ServiceAccount token mount available.

## WorkerPools

Each enabled entry under `workerPools` becomes an `ate.dev/v1` WorkerPool. The default label `opencsg.com/worker-pool: csghub-default` is the Runner selector.

### Optional worker placement

To run workers on a new node pool while existing nodes await kernel upgrades, label nodes after verifying their kernel and user namespace settings. For autoscaling, configure the label on the node pool so new nodes inherit it.

```bash
kubectl label node <node-name> opencsg.com/substrate-ready=true
kubectl get nodes -l opencsg.com/substrate-ready=true
```

Replace `nodeSelector: {}` in the target `workerPools[]` entry with the following mapping. Keep the full list of pools and their other settings because Helm replaces lists on override.

```yaml
nodeSelector:
  opencsg.com/substrate-ready: "true"
```

The default empty selector adds no placement restriction. With this selector, worker Pods stay Pending if no eligible node matches. Changing an existing pool can roll its Pods, so verify capacity before migrating workloads.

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

Chart 0.2.2 sets `gvisor-default` to v9 (gVisor `release-20261207.3`) and disables v6 and v7, following the [upstream SandboxConfig](https://github.com/agent-substrate/substrate/blob/87fda22a6f0c58525cb98b147dd883cf1f9d022d/manifests/ate-install/sandboxconfig-gvisor.yaml#L32-L79). Before upgrading, check for Actors that need v6 or v7 memory snapshots. Restoring those snapshots requires the original runtime version.

If you mirror runtime assets, copy the unmodified `gvisor.tar.zstd` files to the following paths under `gvisor.assetBaseURL` for each worker architecture in use before installing or upgrading.

- AMD64 uses `releases/release/20261207.3/x86_64/gvisor.tar.zstd`
- ARM64 uses `releases/release/20261207.3/aarch64/gvisor.tar.zstd`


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
| Substrate | v1.1.0 (`16a64bfcacc70d0c151d3a4be810fe87632f34a5`) |
| Image repo | `opencsg-registry.cn-beijing.cr.aliyuncs.com/opencsghq/agent-substrate/substrate` |
