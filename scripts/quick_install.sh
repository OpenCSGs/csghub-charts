#!/usr/bin/env bash
set -Eeuo pipefail

################################################################################
# quick_install.sh - Improved dry-run support
# Usage: ./quick_install.sh --domain example.com [--mode csghub|runner] [...]
################################################################################

LOG_FILE="./quick-install.log"
KUBECONFIG="/root/.kube/config"
export DEBIAN_FRONTEND=noninteractive

# Default values
DOMAIN=""
DATA_DIR="/var/lib/rancher/k3s"

MODE="csghub"
EXTERNAL_URL=""
HUB_API_TOKEN=""

ENABLE_NVIDIA_GPU=false
ENABLE_NFS_PV=true

INSTALL_CN=false
HOSTS_ALIAS=true

DEVEL=false
EXTRA_ARGS=()
CHART_PACKAGE=""

DRY_RUN=false
VERBOSE=false

GHPROXY=""

INTERFACE=""
TIMEOUT=300

K3S_SERVER=""
K3S_TOKEN=""
K3S_VERSION="v1.36.5+k3s1"


################################################################################
# Logging and Error Handling
################################################################################
log() {
  local level="$1"; shift
  local msg="$*"
  local ts
  ts="$(date +'%F %T')"
  local color reset="\033[0m"
  case "$level" in
    INFO) color="\033[0;32m" ;;
    WARN) color="\033[0;33m" ;;
    ERRO) color="\033[0;31m" ;;
    ATTE) color="\033[0;34m" ;;
    CMD)  color="\033[0;36m" ;;
    *) color="\033[0m" ;;
  esac

  # Output to terminal with color
  echo -e "${color}[${ts}] [$level] $msg${reset}"

  # Only log to file when not in dry-run mode
  if [[ "${DRY_RUN:-false}" != "true" ]]; then
    echo "[${ts}] [$level] $msg" >> "$LOG_FILE"
  fi
}

# Do not trigger ERR trap when dry-run
trap '[[ "${DRY_RUN:-false}" == "true" ]] || log ERRO "Error on line $LINENO: Command [${BASH_COMMAND}]"' ERR

################################################################################
# Argument Parsing
################################################################################
usage() {
  cat <<EOF
Usage: $0 [OPTIONS]

Required:
  --domain <domain>                Target domain for installation

Optional:
  --mode <csghub|runner>           Install mode (default: csghub; runner deploys only the runner chart)
  --external-url <url>             Runner mode: CSGHub hub URL (default: https://<domain>)
  --hub-api-token <token>          Runner mode: CSGHub hub API token (default: runner.hubAPIToken from values)
  --data <data_dir>                Custom data directory for K3S and components
  --enable-gpu                     Enable NVIDIA GPU support
  --enable-nfs-pv                  Enable NFS server and RWX persistent volumes
  --install-cn                     Use CN registry mirrors for faster downloads
  --hosts-alias                    Add local /etc/hosts aliases for services
  --extra-args "<args>"            Additional Helm parameters (e.g. --set key=value)
  --chart-package <path.tgz>       Install a packaged chart from disk (csghub or runner, matching --mode)
  --version <version>              Helm chart version (must match a local package)
  --dry-run                        Print the commands without executing them
  --verbose                        Enable verbose logging output
  --ghproxy <url>                  GitHub proxy for helm/script downloads (e.g. https://ghfast.top)
  --interface <name>               Network interface to use (default: auto-detected)
  --timeout <seconds>              Timeout for waiting pods to become Ready
  --k3s-server <server_url>        Join an existing K3S cluster as an agent node
  --k3s-token <server_token>       K3S cluster join token (required with --k3s-server)
  --k3s-version <version>          K3S cluster version (e.g. v1.34.3+k3s1)
  --devel                          Include pre-release (alpha/beta/rc) versions of the csghub chart
  --help                           Show this help message and exit
EOF
  exit "${1:-0}"
}

# Accept shell-style quoting and escapes without expanding variables or running
# substitutions. These are Helm arguments, including paths and --set-string values.
append_helm_args() {
  local input=$1 quote='' word='' char next
  local i started=false
  for ((i=0; i<${#input}; i++)); do
    char=${input:i:1}
    if [[ -n "$quote" && "$char" == "$quote" ]]; then
      quote=''
    elif [[ -z "$quote" && ( "$char" == '"' || "$char" == "'" ) ]]; then
      quote=$char
      started=true
    elif [[ "$quote" != "'" && "$char" == '\' ]]; then
      next=${input:i+1:1}
      if [[ -z "$next" ]]; then
        log ERRO "Trailing backslash in --extra-args."; return 1
      fi
      if [[ -z "$quote" || "$next" == '"' || "$next" == '\' ||
            "$next" == '$' || "$next" == '`' || "$next" == $'\n' ]]; then
        i=$((i+1))
        if [[ "$next" != $'\n' ]]; then
          word+=$next
          started=true
        fi
      else
        word+=$char
      fi
    elif [[ -z "$quote" && "$char" == [[:space:]] ]]; then
      if [[ "$started" == true ]]; then
        EXTRA_ARGS+=("$word")
        word=''
        started=false
      fi
    else
      word+=$char
      started=true
    fi
  done
  if [[ -n "$quote" ]]; then
    log ERRO "Unclosed quote in --extra-args."; return 1
  fi
  if [[ "$started" == true ]]; then
    EXTRA_ARGS+=("$word")
  fi
}

while (($#)); do
  arg=$1
  case "$arg" in
    --domain=*) DOMAIN="${arg#*=}"; shift ;;
    --mode=*) MODE="${arg#*=}"; shift ;;
    --external-url=*) EXTERNAL_URL="${arg#*=}"; shift ;;
    --hub-api-token=*) HUB_API_TOKEN="${arg#*=}"; shift ;;
    --data=*) DATA_DIR="${arg#*=}"; shift ;;
    --extra-args=*) append_helm_args "${arg#*=}" || exit 1; shift ;;
    --chart-package=*) CHART_PACKAGE="${arg#*=}"; shift ;;
    --version=*) EXTRA_ARGS+=(--version "${arg#*=}"); shift ;;
    --ghproxy=*) GHPROXY="${arg#*=}"; shift ;;
    --interface=*) INTERFACE="${arg#*=}"; shift ;;
    --timeout=*) TIMEOUT="${arg#*=}"; shift ;;
    --k3s-server=*) K3S_SERVER="${arg#*=}"; shift ;;
    --k3s-token=*) K3S_TOKEN="${arg#*=}"; shift ;;
    --k3s-version=*) K3S_VERSION="${arg#*=}"; shift ;;
    -h|--help) usage ;;
    --enable-gpu) ENABLE_NVIDIA_GPU=true; shift ;;
    --install-cn) INSTALL_CN=true; shift ;;
    --hosts-alias) HOSTS_ALIAS=true; shift ;;
    --enable-nfs-pv) ENABLE_NFS_PV=true; shift ;;
    --dry-run) DRY_RUN=true; shift ;;
    --verbose) VERBOSE=true; shift ;;
    --devel) DEVEL=true; shift ;;
    --domain|--mode|--external-url|--hub-api-token|--data|--extra-args|--chart-package|--version|--ghproxy|--interface|--timeout|--k3s-server|--k3s-token|--k3s-version)
      [[ $# -ge 2 ]] || { log ERRO "$arg requires a value."; usage 1; }
      value=$2
      case "$arg" in
        --domain) DOMAIN="$value" ;;
        --mode) MODE="$value" ;;
        --external-url) EXTERNAL_URL="$value" ;;
        --hub-api-token) HUB_API_TOKEN="$value" ;;
        --data) DATA_DIR="$value" ;;
        --extra-args) append_helm_args "$value" || exit 1 ;;
        --chart-package) CHART_PACKAGE="$value" ;;
        --version) EXTRA_ARGS+=(--version "$value") ;;
        --ghproxy) GHPROXY="$value" ;;
        --interface) INTERFACE="$value" ;;
        --timeout) TIMEOUT="$value" ;;
        --k3s-server) K3S_SERVER="$value" ;;
        --k3s-token) K3S_TOKEN="$value" ;;
        --k3s-version) K3S_VERSION="$value" ;;
      esac
      shift 2 ;;
    --) shift; break ;;
    *) log ERRO "Unknown argument: $arg"; usage 2 ;;
  esac
done

if [[ "${DRY_RUN:-false}" == "true" ]]; then
  set +e
fi

[[ -z "$DOMAIN" ]] && { log ERRO "--domain is required."; exit 1; }
[[ "$MODE" == "csghub" || "$MODE" == "runner" ]] || { log ERRO "--mode must be csghub or runner."; exit 1; }

# Installer/release/namespace naming differs between the full umbrella and a
# standalone compute-cluster runner. Keep these as variables so the shared
# install flow below stays mode-agnostic.
RELEASE="$MODE"
# Both modes install into the csghub namespace; only the Helm release changes
# for the standalone runner.
NAMESPACE="csghub"
CHART_NAME="$MODE"
CHART_REF="csghub/${CHART_NAME}"
# Mirror the chart's domain.base helper (useTop=false): a domain with three or
# more labels loses its first label, e.g. csghub.example.com -> example.com.
# Service routes live under the base domain, the csghub route uses --domain.
BASE_DOMAIN="$DOMAIN"
if [[ "$DOMAIN" == *.*.* ]]; then
  BASE_DOMAIN="${DOMAIN#*.}"
fi

# All installer thresholds are stable releases. A prerelease of that core
# precedes the threshold; build metadata does not affect precedence.
version_ge() {
  local version=${1%%+*} threshold=${2#v}
  version=${version#v}
  local core=${version%%-*}
  if [[ "$core" == "$threshold" && "$version" != "$core" ]]; then
    return 1
  fi
  printf '%s\n%s\n' "$threshold" "$core" | sort -V -C
}

# Read the top-level metadata written by Helm package before Helm is installed.
local_chart_version() {
  local chart_name="$1"
  tar -xzOf "$2" "${chart_name}/Chart.yaml" | awk -v name="$chart_name" '
    /^(name|version|apiVersion):/ {
      key = $0; sub(/:.*/, "", key)
      value = $0; sub(/^[^:]+:[[:space:]]*/, "", value)
      sub(/[[:space:]]+#.*/, "", value); sub(/[[:space:]]+$/, "", value)
      if (value ~ /^".*"$/ || value ~ /^\047.*\047$/) value = substr(value, 2, length(value)-2)
      if (++seen[key] > 1) exit 1
      field[key] = value
    }
    END {
      if (field["name"] != name || field["apiVersion"] != "v2") exit 1
      print field["version"]
    }'
}

if [[ -n "$CHART_PACKAGE" ]]; then
  if [[ "$CHART_PACKAGE" != *.tgz || ! -f "$CHART_PACKAGE" || ! -r "$CHART_PACKAGE" ]]; then
    log ERRO "--chart-package must name a readable .tgz file."; exit 1
  fi
  CHART_PACKAGE=$(realpath -- "$CHART_PACKAGE") || exit 1
  PACKAGE_VERSION=$(local_chart_version "$CHART_NAME" "$CHART_PACKAGE") || {
    log ERRO "Invalid ${CHART_NAME}/Chart.yaml in local chart package."; exit 1
  }
  number='(0|[1-9][0-9]*)'
  preid="($number|[0-9]*[A-Za-z-][0-9A-Za-z-]*)"
  semver="^$number\.$number\.$number(-$preid(\.$preid)*)?(\+[0-9A-Za-z-]+(\.[0-9A-Za-z-]+)*)?$"
  if ! [[ "$PACKAGE_VERSION" =~ $semver ]]; then
    log ERRO "Invalid chart version in local ${CHART_NAME} package."; exit 1
  fi
  CHART_REF="$CHART_PACKAGE"
  SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P) || exit 1
fi

CSGHUB_CHART_VERSION=""
if (( ${#EXTRA_ARGS[@]} > 0 )); then
  for i in "${!EXTRA_ARGS[@]}"; do
    case "${EXTRA_ARGS[$i]}" in
      --version) CSGHUB_CHART_VERSION="${EXTRA_ARGS[$i+1]:-}" ;;
      --version=*) CSGHUB_CHART_VERSION="${EXTRA_ARGS[$i]#--version=}" ;;
      *) continue ;;
    esac
    if [[ -n "$CHART_PACKAGE" && "$CSGHUB_CHART_VERSION" != "$PACKAGE_VERSION" ]]; then
      log ERRO "--version must match local chart package version $PACKAGE_VERSION."; exit 1
    fi
  done
fi
if [[ -n "$CHART_PACKAGE" ]]; then
  CSGHUB_CHART_VERSION="$PACKAGE_VERSION"
fi

# Charts < 2.5.0 still publish to the legacy Aliyun registry; flip the
# helm/k3s image registry overrides back to that domain.
USE_OLD_REGISTRY=false
if [[ -n "$CSGHUB_CHART_VERSION" ]] && ! version_ge "$CSGHUB_CHART_VERSION" "2.5.0"; then
  USE_OLD_REGISTRY=true
fi

if [[ "$USE_OLD_REGISTRY" == "true" ]]; then
  REGISTRY_HOST="opencsg-registry.cn-beijing.cr.aliyuncs.com"
  REGISTRY_PATH="opencsg-registry.cn-beijing.cr.aliyuncs.com/opencsghq"
  REGISTRY_MIRROR_URL="https://opencsg-registry.cn-beijing.cr.aliyuncs.com"
else
  REGISTRY_HOST="registry.opencsg.com"
  REGISTRY_PATH="registry.opencsg.com/opencsghq"
  REGISTRY_MIRROR_URL="https://registry.opencsg.com"
fi

################################################################################
# Utility Functions (dry-run aware)
################################################################################
check_command() {
  if [[ "${DRY_RUN:-false}" == "true" ]]; then
    log CMD "Would check command: $1"
    return 0
  fi
  command -v "$1" &>/dev/null || { log ERRO "Command '$1' not found."; exit 1; }
}

retry() {
  local max=${1:-3}; shift
  local cmd="$*"
  if [[ "${DRY_RUN:-false}" == "true" ]]; then
    log CMD "[dry-run] $cmd"
    return 0
  fi
  local count=0
  local ret=1
  set +e
  while (( count < max )); do
    if (( count < max - 1 )); then
      # Non-final attempt: || conditional context suppresses ERR trap
      bash -c "$cmd" && ret=0 || ret=$?
    else
      # Final attempt: bare command allows ERR trap to fire
      bash -c "$cmd"
      ret=$?
    fi
    if (( ret == 0 )); then
      set -e
      return 0
    fi
    ((++count))
    log WARN "Retry $count/$max: $cmd (exit code: $ret)"
    sleep $((5 * count))
  done
  set -e
  log ERRO "Command failed after $max retries: $cmd"
  return $ret
}

run_cmd() {
  local cmd="$*"
  if [[ "${DRY_RUN:-false}" == "true" ]]; then
    log CMD "$cmd"
    return 0
  else
    retry 5 "$cmd"
  fi
}

# Safe write helper — prints contents in dry-run, writes otherwise
safe_write() {
  local target="$1"
  if [[ "${DRY_RUN:-false}" == "true" ]]; then
    log CMD "Would write to file: $target"
    # pass through content to stdout so caller can still see content in logs
    cat
  else
    cat > "$target"
  fi
}

update_pkg_cache() {
  if [[ "${DRY_RUN:-false}" == "true" ]]; then
    log CMD "Would update package cache (apt/yum/apk/dnf)"
    return 0
  fi
  if command -v apt-get &>/dev/null; then
    retry 3 "apt-get update"
  elif command -v apk &>/dev/null; then
    retry 3 "apk update"
  elif command -v dnf &>/dev/null; then
    retry 3 "dnf makecache"
  elif command -v yum &>/dev/null; then
    retry 3 "yum makecache"
  else
    log ERRO "No supported package manager found (apt/yum/dnf/apk) to update cache."
    exit 1
  fi
}

install_pkg() {
  local pkg="$*"
  if [[ "${DRY_RUN:-false}" == "true" ]]; then
    log CMD "Would install package(s): $pkg"
    return 0
  fi
  if command -v apt-get &>/dev/null; then
    retry 3 "apt-get install -y $pkg"
  elif command -v apk &>/dev/null; then
    retry 3 "apk add --no-cache $pkg"
  elif command -v dnf &>/dev/null; then
    retry 3 "dnf install -y $pkg"
  elif command -v yum &>/dev/null; then
    retry 3 "yum install -y $pkg"
  else
    log ERRO "No supported package manager found (apt/yum/dnf/apk)."
    exit 1
  fi
}

restart_service() {
  if [[ "${DRY_RUN:-false}" == "true" ]]; then
    log CMD "Would restart k3s service"
    return 0
  fi

  local service=k3s
  if [[ ! -z "$K3S_SERVER" ]]; then
    service="k3s-agent"
  fi

  if command -v systemctl &>/dev/null; then
    run_cmd "systemctl restart ${service}"
  elif command -v rc-service &>/dev/null; then
    run_cmd "rc-service ${service} restart"
  fi
}

manage_service() {
  local service="$1"
  local action="${2:-restart}"
  local os
  os=$(detect_os)

  if [[ "$service" == "nfs-server" ]]; then
    case "$os" in
      ubuntu|debian) service="nfs-kernel-server" ;;
      alpine) service="nfs" ;;
    esac
  fi

  if [[ "${DRY_RUN:-false}" == "true" ]]; then
    log CMD "Would manage service '$service' with action '$action'"
    return 0
  fi

  case "$os" in
    alpine)
      if [[ "$action" == "enable" ]]; then
        run_cmd "rc-update add $service"
      else
        run_cmd "rc-service $service $action"
      fi
      ;;
    ubuntu|debian)
      run_cmd "systemctl $action $service"
      ;;
    centos|rhel|rocky|alma|fedora)
      run_cmd "systemctl $action $service"
      ;;
    *)
      if command -v systemctl &>/dev/null; then
        run_cmd "systemctl $action $service"
      elif command -v service &>/dev/null; then
        run_cmd "service $service $action"
      else
        log WARN "Unknown OS and no recognized service manager, fallback manual execution"
        case "$action" in
          restart|stop) run_cmd "pkill -9 $service || true" ;;
          start) run_cmd "nohup $service >/var/log/${service}.log 2>&1 &" ;;
        esac
      fi
      ;;
  esac
}

wait_for_pods_ready() {
  local ns=$1
  local timeout=${2:-$TIMEOUT}
  log INFO "Waiting for all pods in namespace $ns to be Ready..."
  run_cmd "kubectl wait --for=condition=Ready pods --all -n $ns --timeout=${timeout}s"
}

wait_for_pod_ready() {
  local ns=$1
  local label_selector=$2
  local timeout=${3:-$TIMEOUT}

  if [[ -z "$label_selector" ]]; then
    log ERRO "wait_for_pod_ready requires a label selector (namespace: $ns)"
    return 1
  fi

  log INFO "Waiting for pod in namespace $ns with label [$label_selector] to be Ready..."
  run_cmd "kubectl wait --for=condition=Ready pod -n $ns -l '$label_selector,!job-name' --timeout=${timeout}s"
}

wait_for_job_completed() {
  local ns=$1
  local label_selector=$2
  local timeout=${3:-$TIMEOUT}

  if [[ -z "$label_selector" ]]; then
    log ERRO "wait_for_job_completed requires a label selector (namespace: $ns)"
    return 1
  fi

  log INFO "Waiting for job in namespace $ns with label [$label_selector] to be Completed..."
  run_cmd "kubectl wait --for=condition=complete job -n $ns -l '$label_selector' --timeout=${timeout}s"
}

################################################################################
# Detect OS and install dependencies (dry-run aware)
################################################################################
detect_os() {
  if [ -f /etc/os-release ]; then
    . /etc/os-release
    OS_ID=$(echo "$ID" | tr '[:upper:]' '[:lower:]')
  else
    OS_ID=$(uname -s | tr '[:upper:]' '[:lower:]')
  fi
  echo "$OS_ID"
}

install_packages() {
  local os
  os=$(detect_os)
  log INFO "Detected OS: $os"
  case "$os" in
    alpine)
      run_cmd "apk update"
      run_cmd "apk add --no-cache bash curl jq iproute2 grep sed coreutils util-linux gettext openrc"
      ;;
    ubuntu|debian)
      run_cmd "apt-get update"
      run_cmd "apt-get install -y bash curl jq iproute2 grep sed coreutils util-linux gettext-base gnupg2"
      ;;
    centos|rhel|rocky|alma|fedora)
      if command -v dnf &>/dev/null; then
        PKG_MGR="dnf"
      else
        PKG_MGR="yum"
      fi
      run_cmd "$PKG_MGR install -y epel-release || true"
      run_cmd "$PKG_MGR install -y bash curl jq iproute grep sed coreutils util-linux gettext gnupg2"
      ;;
    *)
      log WARN "Unknown OS: $os. Skipping dependency installation."
      ;;
  esac

  ################################################################################
  # Helm installation with idempotency checks (dry-run aware)
  ################################################################################
  log INFO "Installing Helm via official script..."
  local helm_url="https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-4"
  if [[ -n "$GHPROXY" ]]; then
    helm_url="${GHPROXY%/}/$helm_url"
  fi

  if ! command -v helm &>/dev/null; then
      log INFO "Helm not found, installing..."
      run_cmd "curl -fsSL -o get_helm.sh \"$helm_url\""
      run_cmd "chmod 700 get_helm.sh"
      run_cmd "./get_helm.sh"
  else
      log INFO "Helm is already installed, skipping installation"
  fi
}

################################################################################
# System & Dependency Installation
################################################################################
log INFO "Checking system dependencies..."
install_packages
for cmd in curl jq awk ip; do check_command "$cmd"; done

################################################################################
# Pre-install NVIDIA GPU dependencies
################################################################################
if [[ "$ENABLE_NVIDIA_GPU" == "true" ]]; then
  update_pkg_cache
  # Install dependencies
  install_pkg alsa-utils

  os=$(detect_os)
  log INFO "Installing NVIDIA GPU prerequisites for $os..."
  case "$os" in
    alpine)
      log INFO "NVIDIA Container Toolkit doesn't support Alpine..."
      ;;
    ubuntu|debian)
      # Ensure keyrings directory exists
      run_cmd "mkdir -p /usr/share/keyrings"
      # Download NVIDIA GPG key if not present
      if [[ "${DRY_RUN:-false}" == "true" ]]; then
        log CMD "Would fetch NVIDIA GPG key and add to /usr/share/keyrings/nvidia-container-toolkit-keyring.gpg"
      else
        if [ ! -f /usr/share/keyrings/nvidia-container-toolkit-keyring.gpg ]; then
          retry 5 "curl -fsSL https://nvidia.github.io/libnvidia-container/gpgkey | gpg --dearmor --yes -o /usr/share/keyrings/nvidia-container-toolkit-keyring.gpg"
        else
          log INFO "NVIDIA GPG key already exists, skipping download"
        fi
      fi

      if [[ "${DRY_RUN:-false}" == "true" ]]; then
        log CMD "Would create /etc/apt/sources.list.d/nvidia-container-toolkit.list with NVIDIA repo"
      else
        if [ ! -f /etc/apt/sources.list.d/nvidia-container-toolkit.list ]; then
          retry 5 "curl -s -L https://nvidia.github.io/libnvidia-container/stable/deb/nvidia-container-toolkit.list | sed 's#deb https://#deb [signed-by=/usr/share/keyrings/nvidia-container-toolkit-keyring.gpg] https://#' | tee /etc/apt/sources.list.d/nvidia-container-toolkit.list"
        else
          log INFO "NVIDIA container toolkit list already exists, skipping"
        fi
      fi

      update_pkg_cache
      # Install NVIDIA container toolkit and runtime
      install_pkg nvidia-container-toolkit nvidia-container-toolkit-base nvidia-container-runtime libnvidia-container-tools libnvidia-container1
      ;;
    centos|rhel|rocky|alma|fedora)
      if [[ "${DRY_RUN:-false}" == "true" ]]; then
        log CMD "Would add NVIDIA yum repo file /etc/yum.repos.d/nvidia-container-toolkit.repo"
      else
        if [ ! -f /etc/yum.repos.d/nvidia-container-toolkit.repo ]; then
          retry 5 "curl -s -L https://nvidia.github.io/libnvidia-container/stable/rpm/nvidia-container-toolkit.repo | tee /etc/yum.repos.d/nvidia-container-toolkit.repo"
        else
          log INFO "NVIDIA container toolkit list already exists, skipping"
        fi
      fi
      update_pkg_cache
      install_pkg nvidia-container-toolkit nvidia-container-toolkit-base nvidia-container-runtime libnvidia-container-tools libnvidia-container1
      ;;
    *)
      log WARN "Unknown OS: $os. Skipping dependency installation."
      ;;
  esac
fi

log INFO "Configuring kernel parameters for inotify..."
if [[ "${DRY_RUN:-false}" == "true" ]]; then
  log CMD "Would add fs.inotify.max_user_instances = 256 to /etc/sysctl.conf if missing and run sysctl -p"
else
  grep -qF "fs.inotify.max_user_instances = 256" /etc/sysctl.conf || echo "fs.inotify.max_user_instances = 256" | tee -a /etc/sysctl.conf >/dev/null
  retry 3 "sysctl -p | sort -u"
fi

################################################################################
# Install K3S (always enabled)
################################################################################
log INFO "Installing K3S..."
interface="${INTERFACE:-$(ip route show default | awk '/default/ {print $5}' | head -1)}"
ip_addr=$(ip addr show "$interface" | awk '/inet /{print $2}' | cut -d/ -f1)
log INFO "Using network interface: $interface (IP: $ip_addr)"

run_cmd "mkdir -p /etc/rancher/k3s"
run_cmd "mkdir -p ${DATA_DIR}"
[[ "${DRY_RUN:-false}" == "true" || -w "$DATA_DIR" ]] || log ERRO "DATA_DIR is not writable: $DATA_DIR"

# registries.yaml creation: use safe_write to avoid file writes in dry-run
cat <<EOF | safe_write /etc/rancher/k3s/registries.yaml
mirrors:
  docker.io:
    endpoint:
      - "https://${REGISTRY_MIRROR_URL}"
EOF

K3S_URL="https://get.k3s.io"
K3S_ENV=(
  "INSTALL_K3S_VERSION=${K3S_VERSION}"
)

K3S_ARGS=(
  "--data-dir=${DATA_DIR}"
  "--flannel-iface=${interface}"
  "--kubelet-arg=eviction-hard="
)

if [[ -z "$K3S_SERVER" ]]; then
  log INFO "Installing K3S server node..."
  K3S_ARGS+=(
    "--node-name=k3s-master"
    "--disable=traefik"
  )
else
  log INFO "Installing K3S agent node..."
  if [[ -z "$K3S_TOKEN" ]]; then
    log ERRO "--k3s-token is required when --k3s-server is set"
    log WARN "Get join token from ${DATA_DIR}/server/token"
    exit 1
  fi

  K3S_ENV+=(
    "K3S_URL=$K3S_SERVER"
    "K3S_TOKEN=$K3S_TOKEN"
  )
  K3S_ARGS+=("--node-name=k3s-agent-${ip_addr//./-}")
fi

if [[ "$INSTALL_CN" == "true" ]]; then
  K3S_URL="https://rancher-mirror.rancher.cn/k3s/k3s-install.sh"
  K3S_ENV+=("INSTALL_K3S_MIRROR=cn")
  K3S_ENV+=("K3S_SYSTEM_DEFAULT_REGISTRY=${REGISTRY_PATH}")
fi

if [[ "$ENABLE_NVIDIA_GPU" == "true" && $(detect_os) != "alpine" ]]; then
  K3S_ARGS+=("--default-runtime=nvidia")
fi

run_cmd "curl -sfL ${K3S_URL} | ${K3S_ENV[*]} sh -s - ${K3S_ARGS[*]}"

log INFO "Waiting for k3s started..."
# In dry-run emulate presence of file
K3S_KUBE_CONFIG="/etc/rancher/k3s/k3s.yaml"
if [[ "${DRY_RUN:-false}" == "true" ]]; then
  log CMD "Would wait for ${K3S_KUBE_CONFIG} to be created"
fi

if [[ -n "$K3S_SERVER" && "${DRY_RUN:-false}" != "true" && ! -f "$K3S_KUBE_CONFIG" ]]; then
  log ATTE "Please copy server ~/.kube/config from the master node to agent ${K3S_KUBE_CONFIG}."
  user_input=""
  while [[ "$user_input" != "continue" ]]; do
    read -rp "Type 'continue' to proceed: " user_input
  done

  retry 10 "test -f ${K3S_KUBE_CONFIG}"
fi

if [[ "${DRY_RUN:-false}" == "true" ]]; then
  log CMD "Would chmod 0400 ${K3S_KUBE_CONFIG}"
else
  chmod 0400 "$K3S_KUBE_CONFIG" || true
fi

export KUBECONFIG="$K3S_KUBE_CONFIG"
log INFO "K3S installed (or simulated)."

if [[ -z "$K3S_SERVER" ]]; then
  if [[ "${DRY_RUN:-false}" == "true" ]]; then
    log CMD "Would copy ${K3S_KUBE_CONFIG} to ~/.kube/config and sed replace 127.0.0.1 with ${ip_addr}"
  else
    mkdir -p ~/.kube
    cp -f "$K3S_KUBE_CONFIG" ~/.kube/config
    chmod 0400 ~/.kube/config
    sed -i "s/127.0.0.1/${ip_addr}/g" ~/.kube/config
  fi
fi

log INFO "Waiting for K3S nodes to become Ready..."
if [[ "${DRY_RUN:-false}" == "true" ]]; then
  log CMD "Would run: kubectl wait --for=condition=Ready node --all --timeout=300s"
else
  retry 5 "kubectl wait --for=condition=Ready node --all --timeout=300s"
  wait_for_pod_ready kube-system k8s-app=kube-dns 60
  wait_for_pod_ready kube-system k8s-app=metrics-server 60
  wait_for_pod_ready kube-system app=local-path-provisioner 60
fi

################################################################################
# PVC ReadWriteMany Support (NFS Subdir External Provisioner)
################################################################################
if [[ "${ENABLE_NFS_PV:-true}" == "true" && -z "$K3S_SERVER" ]]; then
  NFS_SERVER="${ip_addr:-}"
  NFS_PATH="${NFS_PATH:-/data/sharedir}"

  log INFO "Installing NFS components (client + optional server)..."
  os=$(detect_os)
  update_pkg_cache

  case "$os" in
    alpine)
      install_pkg nfs-utils
      ;;
    ubuntu|debian)
      install_pkg nfs-common nfs-kernel-server
      ;;
    centos|rhel|rocky|alma|fedora)
      install_pkg nfs-utils
      ;;
    *)
      log WARN "Unknown OS: $os. Skipping NFS installation."
      ;;
  esac

  # ------------------------------------------------------------------------------
  # If server installation is enabled
  # ------------------------------------------------------------------------------
  log INFO "Configuring NFS server..."

  manage_service "nfs-server" "enable"
  manage_service "nfs-server" "start"

  # Create and export directory
  run_cmd "mkdir -p ${NFS_PATH}"
  run_cmd "chmod 777 ${NFS_PATH}"

  if [[ "${DRY_RUN:-false}" == "true" ]]; then
    log CMD "Would update /etc/exports with ${NFS_PATH} *(rw,sync,no_root_squash,no_subtree_check)"
  else
    sed -i "\|${NFS_PATH}|d" /etc/exports 2>/dev/null || true
    echo "${NFS_PATH} *(rw,sync,no_root_squash,no_subtree_check)" >> /etc/exports
    run_cmd "exportfs -rav"
  fi

  manage_service "nfs-server" "restart"

  # ------------------------------------------------------------------------------
  # Install NFS provisioner if NFS_SERVER is defined
  # ------------------------------------------------------------------------------
  if [[ -n "$NFS_SERVER" ]]; then
    log INFO "Configuring NFS dynamic provisioner (server: $NFS_SERVER, path: $NFS_PATH)..."

    NFS_EXTRA_ARGS+=()
    NFS_SUBDIR_CHART_URL="https://kubernetes-sigs.github.io/nfs-subdir-external-provisioner/"
    if [[ "$INSTALL_CN" == "true" ]]; then
      NFS_EXTRA_ARGS+=(--set image.repository=${REGISTRY_PATH}/sig-storage/nfs-subdir-external-provisioner)
      NFS_EXTRA_ARGS+=(--set image.tag=v4.0.2)

      NFS_SUBDIR_CHART_URL="https://charts.opencsg.com/nfs-subdir-external-provisioner/"
    fi

    run_cmd "timeout 30s helm repo add nfs $NFS_SUBDIR_CHART_URL --force-update"
    run_cmd "timeout 30s helm upgrade --install nfs-subdir-external-provisioner nfs/nfs-subdir-external-provisioner \
      --namespace nfs-provisioner --create-namespace \
      --set nfs.server=${NFS_SERVER} \
      --set nfs.path=${NFS_PATH} \
      --set storageClass.name=nfs-client \
      ${NFS_EXTRA_ARGS[*]}"

    wait_for_pods_ready nfs-provisioner
  else
    log WARN "NFS_SERVER not set, skipping NFS provisioner installation."
  fi
fi

################################################################################
# NVIDIA GPU Support
################################################################################
if [[ "$ENABLE_NVIDIA_GPU" == "true" && $(detect_os) != "alpine" ]]; then
  log INFO "Installing NVIDIA device plugin and configuring runtime..."
  run_cmd "nvidia-ctk runtime configure --runtime=containerd --config=/var/lib/rancher/k3s/agent/etc/containerd/config.toml"
  restart_service

  NVDP_EXTRA_ARGS+=()
  NVDP_CHART_URL="https://nvidia.github.io/k8s-device-plugin/"
  if [[ "$INSTALL_CN" == "true" ]]; then
    NVDP_EXTRA_ARGS+=(--set image.repository=${REGISTRY_PATH}/nvidia/k8s-device-plugin)
    NVDP_EXTRA_ARGS+=(--set nfd.image.repository=${REGISTRY_PATH}/nfd/node-feature-discovery)

    NVDP_CHART_URL="https://charts.opencsg.com/k8s-device-plugin/"
  fi

  if [[ -z "$K3S_SERVER" ]]; then
    run_cmd "timeout 10s helm repo add nvdp $NVDP_CHART_URL --force-update"
    run_cmd "timeout 10s helm upgrade -i nvdp nvdp/nvidia-device-plugin --namespace nvdp --create-namespace \
      --version v0.18.0 \
      --set gfd.enabled=true \
      --set runtimeClassName=nvidia \
      ${NVDP_EXTRA_ARGS[*]}"

    log INFO "Waiting for NVIDIA Device Plugin pods..."
    wait_for_pods_ready nvdp
  fi
fi

################################################################################
# Label Kubernetes Nodes
################################################################################
if [[ "$ENABLE_NVIDIA_GPU" == "true" ]]; then
  log INFO "Labeling nodes for NVIDIA GPU..."
  if [[ "${DRY_RUN:-false}" == "true" ]]; then
    log CMD "Would query kubectl get nodes and label each node with nvidia labels"
    export NVIDIA_NAME="NVIDIA-A10"
  else
    NODES=$(kubectl get nodes -o jsonpath='{.items[*].metadata.name}')
    for NODE in $NODES; do
      if [[ -n "$NODE" ]]; then
        retry 3 "kubectl label node $NODE nvidia.com/mps.capable=true nvidia.com/gpu=true --overwrite"
      fi
    done

    log INFO "Adding NVIDIA Name label based on gpu.product..."
    for NODE in $NODES; do
      if [[ -n "$NODE" ]]; then
        for i in {1..12}; do
          GPU_PRODUCT=$(kubectl get node "$NODE" -o jsonpath='{.metadata.labels.nvidia\.com/gpu\.product}' 2>/dev/null || true)
          if [[ -z "$GPU_PRODUCT" ]]; then
            GPU_PRODUCT=$(nvidia-smi --query-gpu=name --format=csv,noheader | head -n1 | tr ' ' '-')
          fi
          [[ -n "$GPU_PRODUCT" ]] && break
          sleep 5
        done

        if [[ -n "$GPU_PRODUCT" ]]; then
          NVIDIA_NAME=$(echo "$GPU_PRODUCT" | sed -E 's/GeForce-//;s/(RTX-|GTX-|GT-|Tesla-|Quadro-|TITAN-)//; s/[- ][0-9]+GB//; s/-(Laptop-)?GPU.*$//')
          [[ "$NVIDIA_NAME" != NVIDIA-* ]] && NVIDIA_NAME="NVIDIA-$NVIDIA_NAME"
          retry 3 "kubectl label node $NODE nvidia.com/nvidia_name=$NVIDIA_NAME --overwrite"
          export NVIDIA_NAME
        fi
      fi
    done
  fi
fi

################################################################################
# Install Helm Chart
################################################################################
if [[ -z "$K3S_SERVER" ]]; then
  # Check if the selected chart is already installed
  CHART_INSTALLED=false
  if helm list -n "$NAMESPACE" -f "$RELEASE" 2>/dev/null | grep -q "^${RELEASE}[[:space:]]"; then
    CHART_INSTALLED=true
  fi

  # version_ge and CSGHUB_CHART_VERSION are resolved at the top of the script

  # Only run CRD scripts if version is not specified (latest > 1.16) or >= 1.16
  SHOULD_RUN_CRD=true
  if [[ -n "$CSGHUB_CHART_VERSION" ]] && ! version_ge "$CSGHUB_CHART_VERSION" "1.16.0"; then
    SHOULD_RUN_CRD=false
  fi

  # Only delete namespaces if version is not specified (latest > 1.17) or >= 1.17
  SHOULD_DELETE_NS=true
  if [[ -n "$CSGHUB_CHART_VERSION" ]] && ! version_ge "$CSGHUB_CHART_VERSION" "1.17.0"; then
    SHOULD_DELETE_NS=false
  fi

  if [[ "$CHART_INSTALLED" == "true" ]]; then

    if [[ "$SHOULD_RUN_CRD" == "true" ]]; then
      log INFO "Create CRDs for gateway API controller."
      if [[ -n "$CHART_PACKAGE" ]]; then
        if [[ ! -r "$SCRIPT_DIR/crds_install.sh" || ! -r "$SCRIPT_DIR/crds_takeover.sh" ]]; then
          log ERRO "Local chart upgrade requires crds_install.sh and crds_takeover.sh beside quick_install.sh."; exit 1
        fi
        if [[ "$DRY_RUN" == "true" ]]; then
          log CMD "Would install CRDs from local ${CHART_NAME} chart $CSGHUB_CHART_VERSION."
        else
          CHART_PACKAGE="$CHART_PACKAGE" CRD_SERVICES=all bash "$SCRIPT_DIR/crds_install.sh"
        fi
      elif [[ "${DRY_RUN:-false}" == "true" ]]; then
        log "CMD" "Would run CRDs created by crds_install.sh."
      else
        if [[ -n "$CSGHUB_CHART_VERSION" ]]; then
          retry 5 curl -sSL https://charts.opencsg.com/repository/scripts/crds_install.sh | CHART_VERSION="$CSGHUB_CHART_VERSION" bash
        else
          retry 5 curl -sSL https://charts.opencsg.com/repository/scripts/crds_install.sh | bash
        fi
      fi

      log INFO "Patch CRDs for KnativeServing/Argo Workflow/LeaderWorkSet."
      if [[ "${DRY_RUN:-false}" == "true" ]]; then
        log "CMD" "Would run CRDs patched by crds_takeover.sh."
      elif [[ -n "$CHART_PACKAGE" ]]; then
        RELEASE_NAME="$RELEASE" RELEASE_NAMESPACE="$NAMESPACE" bash "$SCRIPT_DIR/crds_takeover.sh"
      else
        retry 5 curl -sSL https://charts.opencsg.com/repository/scripts/crds_takeover.sh | RELEASE_NAME="$RELEASE" RELEASE_NAMESPACE="$NAMESPACE" bash
      fi
    else
      log INFO "Chart version $CSGHUB_CHART_VERSION < 1.16, skipping CRD creation and patching."
    fi
  else
    log INFO "${CHART_NAME} not installed, skipping CRD creation and patching."
    SHOULD_DELETE_NS=false
  fi

  log INFO "Installing ${CHART_NAME} Helm Chart..."
  if [[ -z "$CHART_PACKAGE" ]]; then
    run_cmd "timeout 10s helm repo add csghub https://charts.opencsg.com/csghub/ --force-update"
  fi

  # Compose extra args array for helm
  if [[ "$MODE" == "runner" ]]; then
    # Standalone runner for a compute cluster. Keep the defaults: no domain is
    # injected into the runner values (the chart derives its own endpoints),
    # and only the storage class / registry overrides are applied.
    if [[ "$ENABLE_NFS_PV" == "true" ]]; then
      HELM_EXTRA_ARGS+=(--set runner.runner.storageClassName='nfs-client')
    else
      HELM_EXTRA_ARGS+=(--set runner.runner.storageClassName='local-path')
    fi
    HELM_EXTRA_ARGS+=(--set runner.runner.allowCpuOnGpuNodes='true')
    RUNNER_EXTERNAL_URL="${EXTERNAL_URL:-https://${DOMAIN}}"
    HELM_EXTRA_ARGS+=(--set externalUrl="$RUNNER_EXTERNAL_URL")
    if [[ -n "$HUB_API_TOKEN" ]]; then
      HELM_EXTRA_ARGS+=(--set-string hubAPIToken="$HUB_API_TOKEN")
    fi
  else
    if [[ "$ENABLE_NFS_PV" == "true" ]]; then
      HELM_EXTRA_ARGS+=(--set dataflow.dataflow.persistence.storageClass='nfs-client')
      HELM_EXTRA_ARGS+=(--set csgship.web.persistence.storageClass='nfs-client')
      HELM_EXTRA_ARGS+=(--set runner.runner.storageClassName='nfs-client')
    else
      HELM_EXTRA_ARGS+=(--set dataflow.dataflow.persistence.accessModes[0]="ReadWriteOnce")
      HELM_EXTRA_ARGS+=(--set runner.runner.storageClassName='local-path')
    fi

    HELM_EXTRA_ARGS+=(--set global.edition='ee')
    HELM_EXTRA_ARGS+=(--set runner.runner.allowCpuOnGpuNodes='true')

    # Set domain parameter based on version: gateway for >= 1.16, ingress for < 1.16
    if [[ "$SHOULD_RUN_CRD" == "true" ]]; then
      HELM_EXTRA_ARGS+=(--set global.gateway.external.domain="${DOMAIN}")
    else
      # For ingress, strip the prefix (e.g., csghub.example.com -> example.com)
      HELM_EXTRA_ARGS+=(--set global.ingress.domain="${DOMAIN}")
    fi
    HELM_EXTRA_ARGS+=(--set-string server.gitlabShell.sshPort="2222")

    # Configure ingress-nginx tcp port for gitlab-shell when version < 1.16
    # Note: Helm deep merge cannot override default tcp config, so we use kubectl patch after install
    if [[ "$SHOULD_RUN_CRD" == "false" ]]; then
      HELM_EXTRA_ARGS+=(--set "ingress-nginx.tcp.2222=csghub/csghub-gitlab-shell:22")
      HELM_EXTRA_ARGS+=(--set "ingress-nginx.controller.service.nodePorts.tcp.2222=32222")
    fi
  fi

  if [[ "$INSTALL_CN" == "true" ]]; then
    HELM_EXTRA_ARGS+=(--set global.image.registry=${REGISTRY_HOST})
    HELM_EXTRA_ARGS+=(--set global.imageRegistry=${REGISTRY_PATH})
  fi

  HELM_EXTRA_ARGS+=("${EXTRA_ARGS[@]+"${EXTRA_ARGS[@]}"}")

  if [[ "${DEVEL:-false}" == "true" ]]; then
    HELM_EXTRA_ARGS+=(--devel)
  fi

  # retry evaluates a shell command. Preserve each Helm argument across that boundary.
  printf -v helm_command '%q ' helm upgrade --install "$RELEASE" "$CHART_REF" \
    --namespace "$NAMESPACE" --create-namespace "${HELM_EXTRA_ARGS[@]+"${HELM_EXTRA_ARGS[@]}"}"
  if [[ "${DRY_RUN:-false}" == "true" ]]; then
    log CMD "Would run ${helm_command}| tee ./login.txt"
  else
    if [[ "$MODE" == "csghub" ]]; then
      retry 2 kubectl delete jobs -n "$NAMESPACE" -l 'llmwiki.io/migration-gate!=true'
    fi
    retry 5 "$helm_command" | tee ./login.txt
  fi

  if [[ "$MODE" == "csghub" && "$SHOULD_RUN_CRD" == "false" ]]; then
    if [[ "${DRY_RUN:-false}" == "true" ]]; then
      log CMD "Would remove port 22 from ingress-nginx controller service"
    else
      # Find and remove the port 22 entry from the service
      PORT_INDEX=$(kubectl get svc csghub-ingress-nginx-controller -n "$NAMESPACE" -o json | jq -r '.spec.ports | to_entries[] | select(.value.port==22) | .key' 2>/dev/null || echo "")
      if [[ -n "$PORT_INDEX" ]]; then
        log INFO "Removing port 22 from ingress-nginx controller service..."
        run_cmd "kubectl patch svc csghub-ingress-nginx-controller -n csghub --type='json' -p='[{\"op\": \"remove\", \"path\": \"/spec/ports/$PORT_INDEX\"}]'"
      fi
    fi
  fi

  # Patch kourier svc to NodePort, wait for it to be created first (csghub umbrella only)
  if [[ "$MODE" == "csghub" ]]; then
  if [[ "${DRY_RUN:-false}" == "true" ]]; then
    log CMD "Would wait for kourier svc and temporary patch to NodePort"
  else
    KOURIER_NS=$(kubectl get svc -A -o json | jq -r '.items[] | select(.metadata.name=="kourier") | .metadata.namespace' 2>/dev/null || echo "")
    if [[ -z "$KOURIER_NS" ]]; then
      log WARN "kourier service not found, skipping NodePort patch"
    else
      log INFO "Waiting for kourier service in $KOURIER_NS..."
      retry 10 "kubectl get svc kourier -n ${KOURIER_NS}"
      log INFO "Patching kourier to NodePort..."
      run_cmd "kubectl patch svc kourier -p '{\"spec\":{\"type\":\"NodePort\"}}' -n ${KOURIER_NS}"
    fi
  fi
  fi

  if [[ "$MODE" == "csghub" && "$ENABLE_NVIDIA_GPU" == "true" ]]; then
    GPU_NAME="${NVIDIA_NAME#*-}"

    if [[ "${DRY_RUN:-false}" == "true" ]]; then
      log INFO "GPU resource for CSGHub would be initialized (dry-run)."
      log CMD "kubectl exec -i csghub-postgresql-0 -n csghub -c postgresql -- psql -U csghub -d csghub_server <<EOF
INSERT INTO space_resources(name, resources, cluster_id)
SELECT REPLACE(name, '4090', '$GPU_NAME'),
       REPLACE(resources, '4090', '$GPU_NAME'),
       cluster_id
FROM space_resources
WHERE name ~ '4090'
ON CONFLICT(name)
DO NOTHING;
EOF"
    else
      wait_for_job_completed csghub app.kubernetes.io/service=server 60
      run_cmd "kubectl exec -i csghub-postgresql-0 -n csghub -c postgresql -- psql -U csghub -d csghub_server <<EOF
INSERT INTO space_resources(name, resources, cluster_id)
SELECT REPLACE(name, '4090', '$GPU_NAME'),
       REPLACE(resources, '4090', '$GPU_NAME'),
       cluster_id
FROM space_resources
WHERE name ~ '4090'
ON CONFLICT(name)
DO UPDATE SET
  cluster_id = EXCLUDED.cluster_id,
  updated_at = NOW()
WHERE space_resources.cluster_id != EXCLUDED.cluster_id;
EOF"
      log INFO "GPU resource for CSGHub initialized."
      if [[ "$GPU_NAME" != "4090" ]]; then
        run_cmd "kubectl exec -i csghub-postgresql-0 -n csghub -c postgresql -- psql -U csghub -d csghub_server <<EOF
DELETE FROM space_resources
WHERE name ~ '\y4090\y';
EOF"
      fi
    fi
  fi

  # Cleanup namespace argo/kourier-system/lws-system (only for chart version >= 1.17)
  if [[ "$MODE" == "csghub" && "$SHOULD_DELETE_NS" == "true" ]]; then
    log INFO "Waiting for namespace deleting..."
    if [[ "${DRY_RUN:-false}" == "true" ]]; then
      log CMD "Would wait for namespace deleting"
    else
      log INFO "Deleting namespace argo/kourier-system/lws-system..."
      run_cmd "kubectl delete ns argo kourier-system lws-system --force --ignore-not-found"
    fi
  fi

################################################################################
# Configure local hosts alias
################################################################################
  if [[ "$MODE" == "csghub" && "$HOSTS_ALIAS" == "true" ]]; then
    log INFO "Configuring local domain aliases..."

    add_hosts_entry() {
      local ip="$1"
      shift
      local hostnames=("$@")
      for h in "${hostnames[@]}"; do
        # Skip wildcard hostnames for /etc/hosts
        [[ "$h" == \*.* ]] && continue
        if [[ "${DRY_RUN:-false}" == "true" ]]; then
          log CMD "Would append to /etc/hosts: $ip $h"
        elif ! grep -qF "$ip $h" /etc/hosts; then
          echo "$ip $h" >> /etc/hosts
        fi
      done
    }

    # Fetch hostnames from HTTPRoutes (>= 1.16) or Ingress (< 1.16)
    HOST_ENTRIES=()
    WILDCARD_ENTRIES=()
    if [[ "${DRY_RUN:-false}" == "true" ]]; then
      if [[ "$SHOULD_RUN_CRD" == "true" ]]; then
        log CMD "Would fetch hostnames from HTTPRoutes in csghub namespace"
      else
        log CMD "Would fetch hostnames from Ingress in csghub namespace"
      fi
      HOST_ENTRIES=(
        "${DOMAIN}"
        "casdoor.${BASE_DOMAIN}"
        "minio.${BASE_DOMAIN}"
        "aigateway.${BASE_DOMAIN}"
        "csgbot.${BASE_DOMAIN}"
        "agenticflow.${BASE_DOMAIN}"
      )
      WILDCARD_ENTRIES=("*.csghub.${BASE_DOMAIN}")
    else
      if [[ "$SHOULD_RUN_CRD" == "true" ]]; then
        while IFS= read -r h; do
          [[ -z "$h" ]] && continue
          if [[ "$h" == \*.* ]]; then
            WILDCARD_ENTRIES+=("$h")
          else
            HOST_ENTRIES+=("$h")
          fi
        done < <(kubectl get httproutes -n csghub -o json 2>/dev/null | jq -r '.items[].spec.hostnames[]' 2>/dev/null)
      else
        while IFS= read -r h; do
          [[ -z "$h" ]] && continue
          if [[ "$h" == \*.* ]]; then
            WILDCARD_ENTRIES+=("$h")
          else
            HOST_ENTRIES+=("$h")
          fi
        done < <(kubectl get ingress -n csghub -o json 2>/dev/null | jq -r '.items[].spec.rules[].host' 2>/dev/null)
      fi
    fi

    # Add normal hostnames to /etc/hosts
    add_hosts_entry "$ip_addr" "${HOST_ENTRIES[@]}"

    # Generate CoreDNS ConfigMap
    generate_coredns_cm() {
      local ip="$1"
      cat <<EOF
apiVersion: v1
kind: ConfigMap
metadata:
  name: coredns-custom
  namespace: kube-system
data:
EOF

      # Consolidated zone rooted at the base domain: pin explicit hostnames
      # and provide a template catch-all for any remaining names
      if [[ ${#HOST_ENTRIES[@]} -gt 0 ]]; then
        echo "  ${BASE_DOMAIN}.server: |"
        echo "    ${BASE_DOMAIN} {"
        echo "      hosts {"
        for h in "${HOST_ENTRIES[@]}"; do
          echo "        $ip $h"
        done
        echo "        fallthrough"
        echo "      }"
        echo "      template IN A ${BASE_DOMAIN} {"
        echo "        answer \"{{ .Name }} 3600 IN A $ip\""
        echo "      }"
        # musl (Alpine images) treats an AAAA SERVFAIL as a failed lookup and
        # returns EAI_AGAIN even when the A record resolves. Answer NODATA so
        # clients fall back to A instead of hitting the upstream resolver.
        echo "      template IN AAAA ${BASE_DOMAIN} {"
        echo "        rcode NOERROR"
        echo "      }"
        echo "      log"
        echo "      errors"
        echo "    }"
      fi
    }

    if [[ "${DRY_RUN:-false}" == "true" ]]; then
      log CMD "Would apply CoreDNS ConfigMap for domain ${DOMAIN} and wildcard domains: ${WILDCARD_ENTRIES[*]}"
      generate_coredns_cm "$ip_addr"
    else
      generate_coredns_cm "$ip_addr" | kubectl apply -f -
      kubectl rollout restart deploy coredns -n kube-system
    fi
  fi
fi

################################################################################
# Configure Private Registry for K3S
################################################################################
DOCKER_CREDENTIAL_SECRET="${RELEASE}-docker-credential"
log INFO "Waiting for ${DOCKER_CREDENTIAL_SECRET} secret to be created..."
if [[ "${DRY_RUN:-false}" == "true" ]]; then
  log CMD "Would wait for secret ${DOCKER_CREDENTIAL_SECRET} in namespace spaces"
else
  retry 20 "kubectl -n spaces get secret ${DOCKER_CREDENTIAL_SECRET} &>/dev/null"
fi

log INFO "Configuring private registry access for K3S..."
if [[ "${DRY_RUN:-false}" == "true" ]]; then
  log CMD "DRY_RUN: Would fetch ${DOCKER_CREDENTIAL_SECRET} and update /etc/rancher/k3s/registries.yaml"
else
  SECRET_JSON=$(kubectl -n spaces get secret "$DOCKER_CREDENTIAL_SECRET" -ojsonpath='{.data.\.dockerconfigjson}' | base64 -d)
  REGISTRY=$(echo "$SECRET_JSON" | jq -r '.auths | keys[]' 2>/dev/null || true)
  REGISTRY_USERNAME=$(echo "$SECRET_JSON" | jq -r '.auths | to_entries[] | .value | .username' 2>/dev/null || true)
  REGISTRY_PASSWORD=$(echo "$SECRET_JSON" | jq -r '.auths | to_entries[] | .value | .password' 2>/dev/null || true)

  cat <<EOF | safe_write /etc/rancher/k3s/registries.yaml
mirrors:
  docker.io:
    endpoint:
      - "https://${REGISTRY_MIRROR_URL}"
  ${REGISTRY}:
    endpoint:
      - "http://${REGISTRY}"
configs:
  "${REGISTRY}":
    auth:
      username: ${REGISTRY_USERNAME}
      password: ${REGISTRY_PASSWORD}
    tls:
      insecure_skip_verify: true
      plain-http: true
EOF

  restart_service
fi

run_cmd "kubectl config set-context --current --namespace=$NAMESPACE"

log INFO "${CHART_NAME} installation finished."
log ATTE "Local domain resolution:"
log ATTE "  • Configure /etc/hosts on worker nodes based on the master /etc/hosts"
log ATTE "Access ${CHART_NAME}:"
log ATTE "  • ${CHART_NAME} may take longer to become ready"
log ATTE "  • Check status with: kubectl get pods -n $NAMESPACE"
log ATTE "  • Login info saved to: ./login.txt"
log INFO "✅ Installation completed successfully."
if [[ "${DRY_RUN:-false}" == "true" ]]; then
  log INFO "Dry-run mode completed: no changes applied."
fi
