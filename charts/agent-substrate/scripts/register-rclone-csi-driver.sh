#!/usr/bin/env bash
# Register the rclone CSI driver with Agent Substrate v1.1+ via ate-api-server.
# Substrate v1.1.0 replaced the ate.dev/v1 CSIDriverConfig CRD with the
# API-managed CsiDriver resource (behind --preview=ExternalVolumes).
#
# Usage:
#   ./scripts/register-rclone-csi-driver.sh [rclone-namespace] [controller-name] [controller-port] [csi-driver-name] [driver-name]
#
# Re-run is safe when the existing CsiDriver matches the requested driverName
# and controllerEndpoint; fails with a clear message on endpoint/driver drift.
set -euo pipefail

RCLONE_NAMESPACE="${1:-csi-rclone}"
CONTROLLER_NAME="${2:-csi-rclone-controller}"
CONTROLLER_PORT="${3:-10000}"
CSI_DRIVER_NAME="${4:-csi-rclone}"
DRIVER_NAME="${5:-rclone.csi.veloxpack.io}"
CONTEXT="${KUBE_CONTEXT:-}"

EXPECTED_HOST="${CONTROLLER_NAME}.${RCLONE_NAMESPACE}.svc.cluster.local"

ate=(kubectl-ate --preview)
if [[ -n "$CONTEXT" ]]; then
  ate+=( --context "$CONTEXT" )
fi

command -v kubectl-ate >/dev/null 2>&1 || {
  echo "missing required command: kubectl-ate" >&2
  exit 1
}

if existing="$("${ate[@]}" get csi-driver "$CSI_DRIVER_NAME" -o json 2>/dev/null)"; then
  parsed="$(printf '%s' "$existing" | python3 -c '
import json, sys
d = json.load(sys.stdin)
ep = d.get("controllerEndpoint") or {}
print(d.get("driverName", ""))
print(ep.get("host", ""))
print(ep.get("port", ""))
')"
  actual_driver="$(printf '%s\n' "$parsed" | sed -n '1p')"
  actual_host="$(printf '%s\n' "$parsed" | sed -n '2p')"
  actual_port="$(printf '%s\n' "$parsed" | sed -n '3p')"

  if [[ "$actual_driver" == "$DRIVER_NAME" && "$actual_host" == "$EXPECTED_HOST" && "$actual_port" == "$CONTROLLER_PORT" ]]; then
    echo "keep CsiDriver ${CSI_DRIVER_NAME} (${actual_driver} -> ${actual_host}:${actual_port})"
    exit 0
  fi

  echo "CsiDriver ${CSI_DRIVER_NAME} already exists with different settings:" >&2
  echo "  actual:   driverName=${actual_driver} controllerEndpoint=${actual_host}:${actual_port}" >&2
  echo "  expected: driverName=${DRIVER_NAME} controllerEndpoint=${EXPECTED_HOST}:${CONTROLLER_PORT}" >&2
  echo "Update it with 'kubectl ate --preview update csi-driver -f ...' or delete and re-run this script." >&2
  exit 1
fi

echo "create CsiDriver ${CSI_DRIVER_NAME} (${DRIVER_NAME} -> ${EXPECTED_HOST}:${CONTROLLER_PORT})"
"${ate[@]}" create csi-driver -f - <<EOF
metadata:
  name: ${CSI_DRIVER_NAME}
driverName: ${DRIVER_NAME}
controllerEndpoint:
  host: ${EXPECTED_HOST}
  port: ${CONTROLLER_PORT}
EOF
