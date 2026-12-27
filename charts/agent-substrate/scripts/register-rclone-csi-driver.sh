#!/usr/bin/env bash
# Register the rclone CSI driver with Agent Substrate v1.1+ via ate-api-server.
# Substrate v1.1.0 replaced the ate.dev/v1 CSIDriverConfig CRD with the
# API-managed CsiDriver resource (behind --preview=ExternalVolumes).
#
# Usage:
#   ./scripts/register-rclone-csi-driver.sh [rclone-namespace] [controller-name] [controller-port] [csi-driver-name] [driver-name]
#
# Re-run is safe: an existing CsiDriver with the same name is kept.
set -euo pipefail

RCLONE_NAMESPACE="${1:-csi-rclone}"
CONTROLLER_NAME="${2:-csi-rclone-controller}"
CONTROLLER_PORT="${3:-10000}"
CSI_DRIVER_NAME="${4:-csi-rclone}"
DRIVER_NAME="${5:-rclone.csi.veloxpack.io}"
CONTEXT="${KUBE_CONTEXT:-}"

ate=(kubectl-ate --preview)
if [[ -n "$CONTEXT" ]]; then
  ate+=( --context "$CONTEXT" )
fi

command -v kubectl-ate >/dev/null 2>&1 || {
  echo "missing required command: kubectl-ate" >&2
  exit 1
}

if "${ate[@]}" get csi-driver "$CSI_DRIVER_NAME" >/dev/null 2>&1; then
  echo "keep CsiDriver ${CSI_DRIVER_NAME}"
  exit 0
fi

echo "create CsiDriver ${CSI_DRIVER_NAME} (${DRIVER_NAME} -> ${CONTROLLER_NAME}.${RCLONE_NAMESPACE}.svc.cluster.local:${CONTROLLER_PORT})"
"${ate[@]}" create csi-driver -f - <<EOF
metadata:
  name: ${CSI_DRIVER_NAME}
driverName: ${DRIVER_NAME}
controllerEndpoint:
  host: ${CONTROLLER_NAME}.${RCLONE_NAMESPACE}.svc.cluster.local
  port: ${CONTROLLER_PORT}
EOF
