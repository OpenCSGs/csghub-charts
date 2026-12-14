# rclone CSI

Helm chart for the [rclone CSI driver](https://github.com/veloxpack/csi-driver-rclone)
and its Agent Substrate `CSIDriverConfig`. It installs the controller and node
plugin in a dedicated namespace (`csi-rclone` by default) so the CSGHub runner
can create S3-backed `StorageClass` resources for sandbox external volumes and
CSGDrive workspaces.

The chart pins `csi-driver-rclone` `v0.5.1`, which supports dynamic
`csi.storage.k8s.io/node-publish-secret-*` parameters and maps CSI
`mountOptions` onto rclone mount flags. Keep the driver image pinned to a tested
release or digest.

## Prerequisites

- Linux worker nodes with `/dev/fuse` available. Nodes must reach the S3/MinIO
  endpoint configured in a `StorageClass` and trust its CA (or set
  `no_check_certificate = true`).
- The `ate.dev/v1` `CSIDriverConfig` CRD installed by the `agent-substrate`
  chart when `csiDriverConfig.enabled` is true (the default). Set
  `csiDriverConfig.enabled=false` to install only the driver and Kubernetes
  `CSIDriver` when the CRD is not present.
- A dedicated namespace such as `csi-rclone`. The node plugin runs privileged
  with `SYS_ADMIN` and mounts `/var/lib/ate` and `/var/lib/kubelet/pods` with
  `Bidirectional` propagation so FUSE mounts are visible to `atelet`.

## Install

```bash
helm install rclone-csi ./charts/rclone-csi \
  --namespace csi-rclone --create-namespace
```

The default values mirror the installation used for Agent Substrate external
volumes:

- namespace `csi-rclone`
- controller Deployment and Service `csi-rclone-controller` on port `10000`
- node DaemonSet `csi-rclone-node` with the `csi-rcloneplugin` kubelet socket
- `CSIDriver` and `CSIDriverConfig` named `rclone.csi.veloxpack.io`
- `controllerEndpoint`
  `dns:///csi-rclone-controller.csi-rclone.svc.cluster.local:10000`
- `nodeSocketOverride`
  `unix:///var/lib/kubelet/plugins/csi-rcloneplugin/csi.sock`

If you install the driver in another namespace or release namespace, keep the
runner `substrate.rcloneSecretNamespace` aligned with it and leave the derived
endpoints consistent with the controller Service and kubelet socket path.

## Values

| Key | Purpose | Default |
| --- | --- | --- |
| `image.rclone.repository` / `tag` / `digest` | Driver image; pin a tested release or digest | `ghcr.io/veloxpack/csi-driver-rclone` / `v0.5.1` |
| `image.livenessProbe.*` | Node liveness probe sidecar image | `registry.k8s.io/sig-storage/livenessprobe:v2.18.0` |
| `image.nodeDriverRegistrar.*` | Node driver registrar sidecar image | `registry.k8s.io/sig-storage/csi-node-driver-registrar:v2.16.0` |
| `driver.name` | Kubernetes `CSIDriver` name / provisioner name | `rclone.csi.veloxpack.io` |
| `driver.volumeLifecycleModes` | Supported CSIDriver lifecycle modes | `Persistent`, `Ephemeral` |
| `csiDriverConfig.enabled` | Render the Agent Substrate `CSIDriverConfig` | `true` |
| `csiDriverConfig.controllerEndpoint` | Override substrate controller endpoint | derived from controller Service |
| `csiDriverConfig.nodeSocketOverride` | Override substrate node socket path | derived from `node.kubeletDir` and `node.pluginDirName` |
| `controller.*` | Controller replicas, logging, scheduling, resources, service port/type, extra args/env | names above, port `10000`, `hostNetwork: true` |
| `node.*` | Node logging, scheduling, update strategy, kubelet/plugin paths, `ateBaseDir`, per-container resources | `/var/lib/kubelet`, `csi-rcloneplugin`, `/var/lib/ate`, `hostNetwork: true` |
| `serviceAccount.create` | Create controller and node ServiceAccounts | `true` |
| `rbac.create` | Create the node `ClusterRole` and `ClusterRoleBinding` | `true` |

## Agent Substrate and CSGHub setup

1. Install the Agent Substrate CRDs and control plane before this chart if you
   use `csiDriverConfig.enabled=true`.
2. Enable the `ExternalVolumes` preview on `ate-api-server` by adding
   `--preview=ExternalVolumes` to its container args and waiting for rollout.
3. In the `csghub`/`runner` values set:

   ```yaml
   runner:
     substrate:
       rcloneSecretNamespace: "csi-rclone"
   ```

   The runner needs `get`, `list`, `create` and `delete` on `StorageClasses` and
   `get`, `create`, `update` and `delete` on `Secrets` in the rclone namespace.
   `runner.substrate.rcloneSecretNamespace` grants the namespaced Secret RBAC in
   the runner chart.
4. Create an actor with an `external.rclone` volume or a pre-created
   `StorageClass` with provisioner `rclone.csi.veloxpack.io`.

## Verification

```bash
kubectl -n csi-rclone get pods
# controller: 1/1; node DaemonSet pods: liveness-probe, node-driver-registrar, rclone

kubectl get csidriver rclone.csi.veloxpack.io
kubectl get csidriverconfig rclone.csi.veloxpack.io
```

After an rclone-backed actor starts, check on the worker node:

```bash
mount | grep fuse.rclone
```

## Security notes

- The node plugin is privileged and needs `SYS_ADMIN`; restrict who can edit
  the namespace and its workloads.
- The default manifests use `hostNetwork: true`; keep it unless you have
  verified the driver works without it on your cluster networking setup.
- Prefer reader/writer `node-publish-secret-name` / `node-publish-secret-namespace`
  Secret references (the runner manages `rcred-*` Secrets) over inline
  `configData` credentials in `StorageClass` parameters. Anyone who can read
  `StorageClass` objects can read inline parameters.
- Mount a read-only volume with `StorageClass.mountOptions: ["read-only"]`; the
  driver maps CSI mount options to rclone mount flags.

## Uninstall

```bash
helm uninstall rclone-csi --namespace csi-rclone
```

Remove any runner-created rclone `StorageClass` resources and `rcred-*` Secrets
before uninstalling if you plan to recreate the driver elsewhere. Existing
FUSE mounts on worker nodes should be released by stopping the actors that use
them.
