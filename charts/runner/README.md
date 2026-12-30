# Runner Helm Chart

The **Runner** chart deploys an execution **proxy agent** in the Kubernetes cluster.
It is responsible for executing deployment tasks for CSGHub.

## Features

- Acts as a proxy for deployment tasks
- Can run in integrated or standalone mode
- Configurable resources and environment variables
- Supports **Kourier** or **Gateway API** as Knative ingress provider
- Built-in EnvoyProxy integration for the Gateway API ingress mode

## Prerequisites

- Kubernetes 1.34+ (Envoy Gateway 1.10 requires 1.34+)
- Helm 3.8+
- Knative Operator 1.22+ (installed as a dependency)
- Envoy Gateway 1.10+ (if using Gateway API ingress mode)

## Ingress Modes

The chart supports two ingress modes for Knative Serving:

### Kourier (default, legacy)

```yaml
knative:
  serving:
    ingress: kourier
```

Uses Kourier as the Knative ingress provider. The application endpoint is automatically set to `kourier-internal.knative-serving.svc.cluster.local`.

### Gateway API

```yaml
knative:
  serving:
    ingress: gateway-api
```

Uses Kubernetes Gateway API with Envoy Gateway. The chart creates:

- **GatewayClass** — `csghub-gateway`
- **Gateway (listeners)** — handles external HTTP/HTTPS traffic for the runner
- **Gateway (knative)** — handles Knative internal/external traffic
- **EnvoyProxy resources** — configures envoy deployment and service for both gateways

The application endpoint is automatically set to `{release}-envoy-knative.{namespace}.svc.cluster.local`.

## Configuration

See [values.yaml](values.yaml) for the full list of configurable parameters.

### Global Configuration

| Parameter | Description | Default |
|-----------|-------------|---------|
| `global.gateway.controllerName` | GatewayClass controller name | `gateway.envoyproxy.io/gatewayclass-controller` |
| `global.gateway.service.type` | Gateway service type | `LoadBalancer` |
| `global.gateway.external.domain` | Base external domain | `csghub.example.com` |
| `global.gateway.tls.enabled` | Enable TLS termination | `false` |
| `global.image.registry` | Global image registry | `docker.io` |
| `global.chartContext.isBuiltIn` | Deployed bundled with CSGHub | `false` |

### Runner Configuration

| Parameter | Description | Default |
|-----------|-------------|---------|
| `name` | Resource name | `runner` |
| `service.type` | Service type | `ClusterIP` |
| `service.port` | Service port | `8082` |
| `region` | Cluster region | `region-0` |
| `interval` | Communication interval (seconds) | `60` |
| `namespace` | User workload namespace | `spaces` |
| `applicationEndpoint` | Knative endpoint override | `""` (auto-detected) |
| `networkInterface` | Host network interface | `""` |
| `storageClassName` | StorageClass for spaces | `""` |

### Shared Model Cache

Enterprise/SaaS images only. Models are downloaded once into one ReadWriteMany
volume and mounted read-only into inference pods. The shared `csghub` ConfigMap
(used by `server` and `temporal-worker`) must also list the inference frameworks
that use the cache in `STARHUB_SERVER_MODEL_CACHE_FRAMEWORKS`
(`runner.model.cacheFrameworks` in the `csghub` chart). Knative Serving requires
`kubernetes.podspec-init-containers: "enabled"` (enabled by default in
`knative.serving.config.features`).

| Parameter | Description | Default |
|-----------|-------------|---------|
| `modelCache.enabled` | Enable the shared model cache | `false` |
| `modelCache.claimName` | PVC in the workload namespace that holds the cache | `csghub-model-cache` |
| `modelCache.mode` | `existingClaim` (PVC already exists) or `nfs` (chart creates a static PV + PVC, kept on uninstall) | `existingClaim` |
| `modelCache.nfs.server` | NFS server address, required when `mode=nfs` | `""` |
| `modelCache.nfs.path` | Exported directory used as the cache root | `/data/model-cache` |
| `modelCache.nfs.mountOptions` | NFS mount options | `[]` |
| `modelCache.size` | Nominal capacity of the PV/PVC when `mode=nfs` | `1Ti` |
| `modelCache.waitImage` | Image with a POSIX shell for the wait and cleanup containers | runner default |
| `modelCache.prefetchTimeoutInMin` | How long a pod waits for the model download; capped 5 minutes below the model deploy timeout | `60` |
| `modelCache.prefetchJobDeadlineInMin` | How long the download Job may run before it is failed and replaced by the next deploy; longer than the pod wait so large downloads finish in the background (`0` = no limit) | `180` |
| `modelCache.prefetchJobTTL` | How long a finished prefetch or cleanup Job is kept (seconds) | `600` |
| `modelCache.gc.enabled` | Remove models no service uses any more | `true` |
| `modelCache.gc.intervalInHour` | How often cleanup runs | `24` |
| `modelCache.gc.retentionInHour` | Keep an unused model this long after its last deploy | `168` |

The runner Role in the workload namespace already grants `get`, `list`, `create`
and `delete` on `batch/jobs` and `configmaps`/`services`/`revisions` for the
download and cleanup Jobs.

### User Volume Auto-Expansion

Enterprise/SaaS images only. The runner grows a user's volume when it is nearly
full. A volume is expanded only when its StorageClass has
`allowVolumeExpansion: true` and the capacity seen inside the pod matches the
volume size; storage that exposes the whole backend (plain NFS subdirectories,
NAS without directory quota) is left alone because expanding it changes nothing.
Volumes are never shrunk and pods are never restarted.

| Parameter | Description | Default |
|-----------|-------------|---------|
| `pvcAutoExpand.mode` | `off`, `auto` (expand only where the size is enforced) or `force` (skip the enforcement check) | `off` |
| `pvcAutoExpand.thresholdPercent` | Expand when usage reaches this percent | `80` |
| `pvcAutoExpand.step` | Added per expansion: a quantity or a percent (`25%`) | `10Gi` |
| `pvcAutoExpand.maxSize` | Never expand a volume beyond this size | `100Gi` |
| `pvcAutoExpand.intervalInMin` | How often volumes are checked | `5` |
| `pvcAutoExpand.minExpandIntervalInMin` | Minimum time between two expansions of one volume | `360` |
| `pvcAutoExpand.enforceTolerancePercent` | Allowed gap between the size seen in the pod and the volume size | `20` |
| `userPVC.initialSize` | Size of a new user volume when auto-expansion is on and the StorageClass can expand; replaces only the 50Gi default, never a size the hardware option sets | `""` (legacy size) |

With the defaults a volume grows by at most 40Gi a day (one 10Gi step per 6
hours). The 6-hour gap suits disks that reject a second resize within about 6
hours; on storage without that limit (NAS, Ceph) a lower
`minExpandIntervalInMin` is safe. Volumes already at or above `maxSize`, and
new volumes when `userPVC.initialSize` is at or above it, are never expanded.

The runner ClusterRole already includes `patch` on `persistentvolumeclaims`,
`get` on `storageclasses`, and `get` on `nodes/proxy` (used to read the kubelet
stats summary).

### Knative Serving

| Parameter | Description | Default |
|-----------|-------------|---------|
| `knative.serving.ingress` | Ingress provider | `gateway-api` |
| `knative.serving.config` | Knative `config-*` map (e.g. `config-autoscaler`, `config-domain`, `config-features`). Each top-level key is a ConfigMap the operator creates; its sub-keys are the data entries. The chart injects `network.ingress-class`, `deployment.registries-skipping-tag-resolving` and the gateway-api `gateway` block as computed defaults the user hasn't set | See `values.yaml` |

### Pod security

A `ValidatingAdmissionPolicy` denies container-escape primitives
(`privileged`, `hostNetwork`, `hostPID`, `hostIPC` and node-exposing
`hostPath` volumes) for every Pod and ephemeral-container update in the spaces
namespace, whichever controller or ServiceAccount creates it. The policy is
only installed when spaces is a dedicated namespace; with
`mergingNamespace: single` it is skipped because the release namespace also
hosts platform components. The namespace also gets Pod Security Admission
labels when the chart creates it; pre-existing namespaces must be labelled
manually.

| Parameter | Description | Default |
|-----------|-------------|---------|
| `podSecurity.enabled` | Render the admission policy and binding (Kubernetes 1.30+) | `true` |
| `podSecurity.admission.enforce` | PSA enforce label for a newly created spaces Namespace; empty skips the label | `baseline` |
| `podSecurity.admission.warn` / `audit` | PSA warn/audit labels for a newly created spaces Namespace | `restricted` |
| `podSecurity.deniedHostPathPrefixes` | Denied `hostPath` prefixes; the exact path `/` is always denied | node filesystem prefixes |

Workflow Pods also get safe defaults through
`argo.controller.workflowDefaults` (`RuntimeDefault` seccomp at the Workflow
spec level). These are defaults a Workflow can override; container-level
hardening is enforced by the admission policy, not by workflow defaults.

### Agent Substrate integration & usage receiver

The runner (EE/SaaS images) can integrate with Agent Substrate (mounting
projected PodIdentity / ServiceDNS CA / bound API token volumes and RBAC) and
run an OTLP/HTTP logs receiver (`POST /v1/logs`) for the per-actor events Agent
Substrate workers export (`ate.actor.usage_sampled`, `ate.actor.state_changed`,
`ate.actor.crashed`). An OpenTelemetry collector forwards them to it.

| Parameter | Description | Default |
|-----------|-------------|---------|
| `global.substrate.enabled` | Set by the csghub umbrella: turns on projected identity volumes, Substrate RBAC, receiver port `4318` (when `port` is `0`), and admits the umbrella's bundled collector (`app.kubernetes.io/name: opentelemetry-collector`, `app.kubernetes.io/instance: <release>`) | `false` |
| `substrate.enabled` | Standalone toggle for projected Substrate identity volumes and RBAC | `false` |
| `substrate.namespace` | Agent Substrate control-plane namespace | `ate-system` |
| `substrate.identity.projectedVolumes.enabled` | Mount `/run/podidentity.podcert.ate.dev`, `/run/servicedns-ca`, and `/run/ate-api` projected volumes when Substrate is enabled | `true` |
| `substrate.identity.projectedVolumes.apiAudience` | Bound ServiceAccountToken audience override (defaults to `api.<substrate.namespace>.svc`) | `""` |
| `substrate.rbac.enabled` | Grant `ClusterTrustBundle` reads, `WorkerPool` management (`get`/`list`/`watch`/`create`/`patch`/`update`), `StorageClass` CRUD, `TokenReview` creation, `pods`/`pods/log` reads in `substrate.namespace`, and idle-reclaimer `Lease` access in the release namespace when Substrate is enabled | `true` |
| `substrate.rbac.legacyTokenMint` | Allow token creation for the Substrate client and PodCertificateRequest access | `true` |
| `substrate.networkPolicy.enabled` | Create a NetworkPolicy in `substrate.namespace` admitting Runner pods in the release namespace to `ate-api-server:443` when Substrate is enabled | `true` |
| `substrate.usageReceiver.port` | Receiver port. Sets `STARHUB_SERVER_SUBSTRATE_IDLE_CPU_LISTEN`, adds container and Service port `substrate-otlp`. Must differ from `8082`. `0` = off (or `4318` with `global.substrate.enabled`) | `0` |
| `substrate.usageReceiver.networkPolicy.enabled` | While the receiver is on, add a NetworkPolicy that admits its port only from the collector | `true` |
| `substrate.usageReceiver.networkPolicy.namespaces` | Collector namespaces allowed to reach the receiver port | `["trace"]` |
| `substrate.usageReceiver.networkPolicy.podLabels` | `matchLabels` for the collector pods in those namespaces (required unless `allowAllPodsInNamespace: true`) | `{ app.kubernetes.io/name: opentelemetry-collector }` |
| `substrate.usageReceiver.networkPolicy.allowAllPodsInNamespace` | Explicit opt-in to admit all pods in `namespaces` when `podLabels` is empty | `false` |
| `substrate.volumeCredentialRunnerURL` | Runner base URL written into rclone `ExternalVolumeClass` for the CSI `csghub-cred` helper. Empty derives `http://<runner-service>.<release-namespace>.svc:<service.port>` | `""` |
| `substrate.volumeCredentialHelperNamespace` | Namespace of the csi-rclone node ServiceAccount whose token the runner validates with `TokenReview`. Empty keeps the server default (`csi-rclone`) | `""` |
| `substrate.volumeCredentialHelperServiceAccount` | ServiceAccount name of the csi-rclone node plugin whose token the runner validates with `TokenReview`. Empty keeps the server default (`csi-rclone-node-sa`) | `""` |

Setting `environments.STARHUB_SERVER_SUBSTRATE_ENABLED: "true"` in Runner
(`runner.environments` in the umbrella chart) enables the same Substrate RBAC
as `substrate.enabled`. The flag alone leaves projected volumes and telemetry off.
Both bindings use the deployment's ServiceAccount.

By default Runner can read ClusterTrustBundles, manage WorkerPools
(`get`/`list`/`watch`/`create`/`patch`/`update`), manage StorageClasses
cluster-wide, create TokenReviews for the csi-rclone helper, read pods and
`pods/log` in `ate-system`, manage
the `csghub-runner-substrate-idle` Lease in the release namespace, create
tokens for `ate-client`, and create, get and delete PodCertificateRequests in
`ate-system`. `STARHUB_SERVER_SUBSTRATE_SA_NAMESPACE` overrides
`substrate.namespace` and `STARHUB_SERVER_SUBSTRATE_CLIENT_SA` selects the client
ServiceAccount. Set `substrate.rbac.legacyTokenMint: false` to omit the token
minting and PodCertificateRequest permissions while retaining cluster, pod log,
and idle-reclaimer Lease permissions. Set `substrate.rbac.enabled` to `false` to omit the Substrate RBAC
block, or `rbac.create` to `false` to manage all Runner RBAC externally.

```yaml
substrate:
  usageReceiver:
    port: 4318
    networkPolicy:
      namespaces: [trace]
      podLabels:
        app.kubernetes.io/name: opentelemetry-collector
```

The receiver is unauthenticated, so keep the NetworkPolicy on (it needs a CNI
that enforces NetworkPolicy). The policy selects the runner pods, so it also
admits the runner API port `8082` from any source; any other port on the runner
pods is closed while it exists. A value set for
`STARHUB_SERVER_SUBSTRATE_IDLE_CPU_LISTEN` in `environments` is replaced by
this port while the receiver is on.

The collector then needs a `logs` pipeline exporting to
`http://<release>-runner.<namespace>.svc:<port>`, and Agent Substrate must
export worker logs to that collector. Both are described in the
[agent-substrate README](../agent-substrate/README.md#forwarding-actor-events-to-csghub-runner).

### Agent Substrate rclone credential handles

Agent Substrate workspace mounts backed by CSGDrive (EE/SaaS) use opaque
per-volume credential handles. The `csi-rclone` node plugin writes a
`credential_process` configuration and calls the runner-local credential route;
the runner validates the CSI ServiceAccount token via `TokenReview`, then
exchanges the handle with Hub for short-lived CSGDrive STS credentials.

The runner chart wires the helper URL from the actual runner Service name and
namespace, and grants the runner `create` on `authentication.k8s.io/tokenreviews`.
Set the helper identity and URL explicitly only when the defaults do not match
your install (for example a custom csi-rclone namespace or ServiceAccount).

| Parameter | Description | Default |
|-----------|-------------|---------|
| `substrate.volumeCredentialRunnerURL` | Base URL written into rclone `ExternalVolumeClass` for the `csghub-cred` helper. Sets `STARHUB_SERVER_SUBSTRATE_VOLUME_CREDENTIAL_RUNNER_URL`; empty derives `http://<runner-service>.<release-namespace>.svc:<service.port>` | `""` |
| `substrate.volumeCredentialHelperNamespace` | Namespace of the csi-rclone node ServiceAccount whose token the runner validates. Sets `STARHUB_SERVER_SUBSTRATE_VOLUME_CREDENTIAL_HELPER_NAMESPACE`; empty keeps the server default (`csi-rclone`) | `""` |
| `substrate.volumeCredentialHelperServiceAccount` | Name of the csi-rclone node ServiceAccount whose token the runner validates. Sets `STARHUB_SERVER_SUBSTRATE_VOLUME_CREDENTIAL_HELPER_SERVICE_ACCOUNT`; empty keeps the server default (`csi-rclone-node-sa`) | `""` |

The csi-rclone node image must include the CSGHub `csghub-cred` helper and
support `credentialHandle` / `credentialRunnerURL` parameters. See the
`agent-substrate` chart README for the image override.

`substrate.rcloneSecretNamespace` is retained only for legacy volumes that use
runner-managed `rcred-*` Secrets. It sets
`STARHUB_SERVER_SUBSTRATE_RCLONE_SECRET_NAMESPACE` and grants Secret RBAC in
that namespace; empty keeps the server default (`csi-rclone`) and grants no
Secret RBAC. The namespace must exist before installing or upgrading.

## Installation

```bash
helm repo add csghub https://charts.opencsg.com/csghub
helm install my-runner csghub/runner --values values.yaml
```

## Dependencies

| Dependency | Version | Condition |
|------------|---------|-----------|
| common | 0.2.6 | always |
| reloader | 2.2.14 | `reloader.enabled` |
| prometheus | 29.14.0 | `prometheus.enabled` |
| envoy (gateway-helm) | 1.10.1 | `envoy.enabled` |
| lws | v0.6.1 | `lws.enabled` |
| argo-workflows | 0.47.5 | `argo.enabled` |
| knative-operator | 1.22.1 | `knative.enabled` |
| volcano | 1.14.3 | `volcano.enabled` |
| agent-sandbox | 0.5.4 | `agent-sandbox.enabled` |

## Support

For issues related to upgrades, deployments, or data migration, please [create an issue](https://github.com/OpenCSGs/csghub-charts/issues) in this repository.

---

_The CSGHub Support Team_
