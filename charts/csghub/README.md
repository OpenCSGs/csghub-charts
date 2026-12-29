# CSGHub Helm Charts

This repository contains the Helm charts for deploying **CSGHub** components in Kubernetes clusters.

For detailed installation and configuration instructions, please refer to the official documentation:

- [Prerequisites](https://opencsg.com/docs/en/csghub/101/install/kubernetes/prerequisites)
- [Quick Start](https://opencsg.com/docs/en/csghub/101/install/kubernetes/quick_install)
- [Standard Deployment Guide](https://opencsg.com/docs/en/csghub/101/install/kubernetes/standard)

---

## Chart Components

| Chart       | Description |
|------------|-------------|
| **common** | Provides shared **Helm templates (tpl)** used by other charts. It does not deploy a service on its own. |
| **[csgship](https://opencsg.com/docs/en/csghub/101/install/kubernetes/csgship)** | Backend service for the IDE coding assistant **CodeSouler**, responsible for handling data shipping and task management. |
| **[dataflow](https://opencsg.com/docs/en/csghub/101/install/kubernetes/dataflow)** | A dataset processing chart, mainly for data preprocessing, cleaning, and transformation; integrates with **Label Studio** for labeling tasks. |
| **[runner](https://opencsg.com/docs/en/csghub/101/install/kubernetes/runner)** | Acts as a proxy deployed in the Kubernetes cluster, responsible for executing deployment tasks. |
| **agentichub** | Bundled agent orchestration hub. Provides **agenticflow**, **csgbot** and other agent components. |

---

## Key Updates

- The runner is now an agent, supporting both integrated and standalone deployments.
- Dataflow charts have been refactored to the latest version.
- Agent-sandbox upgraded to `0.5.4` with `v1beta1` storage-version CRDs; `crds_install.sh` now installs both gateway and agent-sandbox CRDs.
- Cross-chart `domain.*` and `endpoint.*` defines (csghub / minio / casdoor / aigateway) consolidated into the **common** library chart.

## External NATS

The default deployment includes NATS. To use an existing NATS server with
JetStream enabled, set the shared connection in your values file:

```yaml
global:
  nats:
    enabled: false
    external:
      url: "nats://USER:PASSWORD@nats.example.com:4222"
```

Alternatively, use `host`, `port` (default `4222`), `user` and `password` under
`global.nats.external`. The chart URL-encodes credentials supplied as separate
fields; credentials in a complete URL must already be URL-encoded. Omit `user`
and `password` for a server without authentication. `url` takes precedence over
the separate fields, and an external address is required when `enabled: false`.

This configuration is shared by the core backend services, XNet and bundled
CSGShip. External mode omits the built-in NATS StatefulSet, Service, ConfigMap
and Secret, skips the server's built-in NATS HTTP health wait, and removes
CSGShip's reference to the built-in NATS Secret. External servers do not need to
expose monitoring port 8222; the application establishes the NATS connection.
Standalone CSGShip continues to use its existing `billing.nats` settings.

When switching an existing installation, migrate JetStream data separately
before changing the connection. Existing PVCs and the retained NATS Secret are
not migrated by this setting. Connecting to an external cluster does not change
the application's JetStream stream replication settings.

## External Casdoor

The default deployment includes a bundled Casdoor instance. To point CSGHub at
a Casdoor instance you operate yourself, set `global.casdoor.enabled: false`
and supply the endpoint, JWT signing certificate Secret and application
credentials:

```yaml
global:
  casdoor:
    enabled: false
    external:
      endpoint: "https://sso.example.com"
      existingSecret: "csghub-casdoor-cert"
      applications:
        portal:
          clientId: "<portal client id>"
          clientSecret: "<portal client secret>"
```

The keys under `applications` are roles, not Casdoor application names: the
applications of an external instance can be named anything. `portal` is the
application the CSGHub portal logs into, `admin` the one used by the Temporal
and Superset consoles, and `csgship` the CSGShip one.

The chart then creates no Casdoor objects. You must pre-create the organization,
applications, JWT signing certificate and first administrator in your Casdoor
instance. The full step-by-step procedure is in the
[external Casdoor guide](https://opencsg.com/docs/en/csghub/101/install/management/external-casdoor);
the FDW grants and read-only verification script are in
[`scripts/external-casdoor`](../../scripts/external-casdoor).

## CSGDrive integration

CSGDrive personal drive support for Agent Substrate workspaces is EE/SaaS only
and is disabled by default. Enable it after the drive IAM/S3 endpoints and the
CSI rclone driver are ready (enable `rcloneCsi.enabled` in the
`agent-substrate` chart):

```yaml
server:
  csgdrive:
    enabled: true
    iamEndpoint: "https://drive-iam.example.com"
    s3Endpoint: "https://drive.example.com"
    region: "us-east-1"
    stsDurationSeconds: 43200
    refreshBeforeSeconds: 300
    mountCapacityBytes: 1073741824
    maxUploadBytes: 104857600
runner:
  substrate:
    # Optional: derive the helper URL from the runner Service when empty.
    volumeCredentialRunnerURL: ""
    # Must match the csi-rclone node ServiceAccount and namespace.
    volumeCredentialHelperNamespace: "csi-rclone"
    volumeCredentialHelperServiceAccount: "csi-rclone-node-sa"
```

The API service and the CSI rclone driver need network access to `s3Endpoint`,
and browsers need access to it for presigned downloads. For each mounted
workspace, Hub persists only the SHA-256 hash of the opaque credential handle in
`substrate_volume_credentials`, while the runner writes the handle into
`ExternalVolumeClass` parameters and never stores STS keys. The `csi-rclone`
node plugin writes a `credential_process` entry that calls the runner-local
credential route with its ServiceAccount token; the runner verifies that token
via `TokenReview` and exchanges the handle with Hub for short-lived STS
credentials. The runner chart grants the required `tokenreviews` permission and
derives the helper URL from the runner Service automatically.

`runner.substrate.rcloneSecretNamespace` is retained for legacy volumes that
use runner-managed `rcred-*` Secrets; new credential-handle mounts do not create
Kubernetes Secrets. The `agent-substrate` chart's `rcloneCsi` node image must
be the CSGHub build that includes `csghub-cred` and supports `credentialHandle`.

## Agent Substrate usage events

Agent Substrate (the separate `agent-substrate` chart, EE/SaaS) reports each
actor's usage and lifecycle as OTLP log events (`ate.actor.usage_sampled`,
`ate.actor.state_changed`, `ate.actor.crashed`). These events power idle-guard
and crash observability (authoritative billing lives in control-plane accounting).
With `global.substrate.enabled: true`, this chart:

- turns on the runner's OTLP/HTTP usage receiver (port `4318`, Service port
  `substrate-otlp`), mounts projected Substrate PodIdentity/ServiceDNS CA/API
  token volumes, adds Substrate RBAC, and restricts receiver ingress strictly
  to the collector pods;
- enables the `user` CredentialProvider gRPC port (`8099`) with mTLS enabled by
  default (`podcert` projected volumes, `OPENCSG_USER_SERVER_GRPC_*` env vars,
  and a `NetworkPolicy` admitting `:8099` only from `atenet-egress` in `ate-system`).
  **Prerequisite for `mode: podcert`**: install `agent-substrate` and run
  `charts/agent-substrate/scripts/bootstrap-identity.sh` first so the
  cluster-scoped `podcert.ate.dev` signers and `ClusterTrustBundle`s exist
  before `user` pods start (otherwise use `user.grpc.mtls.mode: secret` with
  `existingSecret`, or dev-only `user.grpc.insecure: true`);
- installs an OpenTelemetry collector (upstream `opentelemetry-collector`
  chart 0.141.1, `otelcol-contrib` 0.141.0 from the OpenCSG ACR mirror) as
  `<release>-opentelemetry-collector`. It forwards the three actor events
  unsampled to `<release>-runner` and exposes Prometheus metrics on `:8889`.
  Log forwarding to Loki and trace forwarding to Tempo default to `nop` (matching
  `loki.enabled: false` / `tempo.enabled: false`) and activate when
  `global.substrate.otel.lokiEnabled: true` / `tracesEnabled: true` or a custom
  `lokiEndpoint` / `tracesEndpoint` is set. Its NetworkPolicy admits OTLP from
  namespace `ate-system` and scraping from pods in the release namespace.

Setting `environments.STARHUB_SERVER_SUBSTRATE_ENABLED: "true"` also enables
the User CredentialProvider on port `8099` with the same mTLS prerequisites
and NetworkPolicy. The server-specific flag in `server.environments` takes
precedence over the shared environment. Set `user.grpc.port` to a positive
port to override the default or `user.grpc.enabled: false` to opt out.

Point the agent-substrate release at the collector:

```yaml
# agent-substrate values
otel:
  endpoint: http://csghub-opentelemetry-collector.csghub.svc:4317  # <release>-opentelemetry-collector.<namespace>
```

## User Ed25519 JWT signing & Service Auth (EE/SaaS)

Trusted internal services (such as `agentichub-server` and `agenticflow-mcp`)
exchange dedicated per-service secrets with `user` (`POST /api/v1/internal/service-auth/token`)
for short-lived Ed25519 Service JWTs (`X-Service-Auth: Bearer <service+jwt>`).
`server` and `aigateway` verify those JWTs offline against `user`'s
`/.well-known/jwks.json` endpoint derived from `STARHUB_SERVER_USER_HOST` /
`STARHUB_SERVER_USER_PORT` — no static `STARHUB_SERVER_ACTOR_IDENTITY_TRUSTED_PEERS`
CIDR list is required.

Configure `user.serviceAuth` and `user.jwtSigning` (scoped strictly to the
`user` Deployment via a dedicated `<release>-user-auth` Secret or an
`existingSecret`, never in the shared `core` ConfigMap, because non-user
services fail closed if `STARHUB_JWT_SIGNING_PRIVATE_KEY` is set):

```yaml
user:
  jwtSigning:
    # Optional: supply an existing Secret instead of the chart-managed seed.
    existingSecret: ""
    secretKey: "jwt-signing-private-key"
  serviceAuth:
    secrets:
      agentichub-server: "<32+ char secret>"
      agenticflow-mcp:
        - "<current 32+ char secret>"
        - "<previous 32+ char secret>"
```

Setting `user.serviceAuth.secrets` or `user.serviceAuth.existingSecret`
automatically enables `user.jwtSigning` on EE/SaaS so `user` can mint Service
JWTs. Set `user.jwtSigning.enabled: true` to provision the signing key without
Service Auth, or `false` to opt out explicitly.

Then restart `ate-controller` (this re-creates the worker pods of every
WorkerPool); see the agent-substrate README.

To use another collector instead, set `opentelemetry-collector.enabled: false`
and list its namespace in `runner.substrate.usageReceiver.networkPolicy.namespaces`.
If agent-substrate runs in another namespace, change the collector's
`networkPolicy.allowIngressFrom`. If you change the runner's receiver port,
change the collector's `alternateConfig.exporters.otlphttp/runner.endpoint` too.

## Gateway API TCPRoute

The Git SSH route (`gitlab-shell`) is a `TCPRoute`. Its `apiVersion` is detected
from the target cluster: `gateway.networking.k8s.io/v1` when the CRD serves it,
otherwise `gateway.networking.k8s.io/v1alpha2`.

Render-only pipelines (`helm template`, GitOps) cannot query the cluster. When
the target is known to serve `v1`, either tell Helm about it:

```bash
helm template ... --api-versions gateway.networking.k8s.io/v1/TCPRoute
```

or set the value explicitly:

```yaml
global:
  gateway:
    tcpRouteAPIVersion: "gateway.networking.k8s.io/v1"
```

On a fresh cluster, apply the Gateway API CRDs first
(`scripts/crds_install.sh`). CRDs installed by the same release are not visible
while Helm renders, so a chart-managed fresh install renders `v1alpha2`; the
bundled Gateway API v1.6.1 still serves it.

## Support

For issues related to upgrades, deployments, or data migration, please [create an issue](https://github.com/OpenCSGs/csghub-charts/issues) in this repository.

---

_The CSGHub Support Team_
