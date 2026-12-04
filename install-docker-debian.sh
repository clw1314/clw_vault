#!/usr/bin/env bash

set -Eeuo pipefail

# Mirrors Docker's official Debian repository installation instructions:
# https://docs.docker.com/engine/install/debian/

readonly DOCKER_DOCS_URL="https://docs.docker.com/engine/install/debian/"
readonly DOCKER_REPOSITORY_URL="https://download.docker.com/linux/debian"
readonly DOCKER_KEY_URL="${DOCKER_REPOSITORY_URL}/gpg"
readonly DOCKER_KEYRING="/etc/apt/keyrings/docker.asc"
readonly DOCKER_SOURCE_FILE="/etc/apt/sources.list.d/docker.sources"
readonly LEGACY_DOCKER_SOURCE_FILE="/etc/apt/sources.list.d/docker.list"

DRY_RUN=false
SKIP_HELLO_WORLD=false
REMOVE_CONFLICTS=false
REPLACE_LEGACY_REPOSITORY=false
ADD_USER=""

log() {
  printf '[docker-install] %s\n' "$*"
}

warn() {
  printf '[docker-install] WARNING: %s\n' "$*" >&2
}

die() {
  printf '[docker-install] ERROR: %s\n' "$*" >&2
  exit 1
}

usage() {
  cat <<'EOF'
Install Docker Engine from Docker's official APT repository on Debian.

Usage:
  install-docker-debian.sh [options]

Options:
  --dry-run              Detect the environment and print the planned actions.
  --skip-hello-world     Skip pulling and running Docker's hello-world image.
  --remove-conflicts     Remove installed packages that conflict with Docker CE.
  --replace-legacy-repo  Replace an existing /etc/apt/sources.list.d/docker.list.
  --add-user USER        Add USER to the docker group after installation.
  -h, --help             Show this help.

The docker group grants root-equivalent access. Use --add-user only for a
trusted local administrator, then log out and back in before running Docker
without sudo.
EOF
}

while (($# > 0)); do
  case "$1" in
    --dry-run)
      DRY_RUN=true
      shift
      ;;
    --skip-hello-world)
      SKIP_HELLO_WORLD=true
      shift
      ;;
    --remove-conflicts)
      REMOVE_CONFLICTS=true
      shift
      ;;
    --replace-legacy-repo)
      REPLACE_LEGACY_REPOSITORY=true
      shift
      ;;
    --add-user)
      (($# >= 2)) || die "--add-user requires a username"
      ADD_USER="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      die "unknown option: $1 (use --help)"
      ;;
  esac
done

[[ -r /etc/os-release ]] || die "/etc/os-release is unavailable"
# shellcheck source=/etc/os-release
source /etc/os-release

[[ "${ID:-}" == "debian" ]] || die "this script supports Debian only (detected: ${ID:-unknown})"

case "${VERSION_ID:-}" in
  11|12|13) ;;
  *) die "Docker officially supports Debian 11, 12, and 13; detected ${VERSION_ID:-unknown}" ;;
esac

case "${VERSION_CODENAME:-}" in
  bullseye|bookworm|trixie) ;;
  *) die "unsupported or missing Debian codename: ${VERSION_CODENAME:-unknown}" ;;
esac

command -v dpkg >/dev/null 2>&1 || die "dpkg is required"
command -v apt-get >/dev/null 2>&1 || die "apt-get is required"

ARCHITECTURE="$(dpkg --print-architecture)"
case "$ARCHITECTURE" in
  amd64|armhf|arm64|ppc64el) ;;
  *) die "Docker does not list Debian architecture '$ARCHITECTURE' as supported" ;;
esac

if [[ -n "$ADD_USER" ]]; then
  getent passwd "$ADD_USER" >/dev/null || die "user does not exist: $ADD_USER"
  [[ "$ADD_USER" != "root" ]] || die "root already has Docker access; do not use --add-user root"
fi

CONFLICTING_PACKAGES=(docker.io docker-compose docker-doc podman-docker containerd runc)
INSTALLED_CONFLICTS=()
for package in "${CONFLICTING_PACKAGES[@]}"; do
  if dpkg-query -W -f='${db:Status-Abbrev}' "$package" 2>/dev/null | grep -q '^ii'; then
    INSTALLED_CONFLICTS+=("$package")
  fi
done

LEGACY_REPOSITORY_IS_OFFICIAL=false
if [[ -f "$LEGACY_DOCKER_SOURCE_FILE" ]]; then
  LEGACY_REPOSITORY_LINES=()
  while IFS= read -r line; do
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    [[ -z "$line" || "$line" == \#* ]] || LEGACY_REPOSITORY_LINES+=("$line")
  done <"$LEGACY_DOCKER_SOURCE_FILE"
  LEGACY_REPOSITORY_PATTERN="^deb[[:space:]]+(\\[[^]]+\\][[:space:]]+)?https://download\\.docker\\.com/linux/debian[[:space:]]+${VERSION_CODENAME}[[:space:]]+stable[[:space:]]*$"
  if ((${#LEGACY_REPOSITORY_LINES[@]} == 1)) && [[ "${LEGACY_REPOSITORY_LINES[0]}" =~ $LEGACY_REPOSITORY_PATTERN ]]; then
    LEGACY_REPOSITORY_IS_OFFICIAL=true
  fi
fi

log "Detected Debian ${VERSION_ID} (${VERSION_CODENAME}), architecture ${ARCHITECTURE}."
log "Official instructions: ${DOCKER_DOCS_URL}"
warn "Published container ports can bypass ufw/firewalld rules; manage filtering through iptables and the DOCKER-USER chain."

if [[ "$DRY_RUN" == "true" ]]; then
  if ((${#INSTALLED_CONFLICTS[@]} > 0)); then
    log "Conflicting packages detected: ${INSTALLED_CONFLICTS[*]}"
  else
    log "No conflicting Docker/containerd packages detected."
  fi
  if [[ "$LEGACY_REPOSITORY_IS_OFFICIAL" == "true" ]]; then
    log "Docker's legacy official .list repository will be migrated to docker.sources."
  elif [[ -e "$LEGACY_DOCKER_SOURCE_FILE" ]]; then
    log "Non-standard legacy Docker repository file detected: ${LEGACY_DOCKER_SOURCE_FILE}"
  fi
  log "Would install ca-certificates and curl, configure Docker's official APT repository, then install:"
  log "  docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin"
  [[ "$SKIP_HELLO_WORLD" == "true" ]] || log "Would verify the daemon with the hello-world image."
  [[ -z "$ADD_USER" ]] || log "Would add '$ADD_USER' to the root-equivalent docker group."
  exit 0
fi

if ((EUID != 0)); then
  command -v sudo >/dev/null 2>&1 || die "run as root or install sudo"
  SCRIPT_PATH="$(readlink -f "${BASH_SOURCE[0]}")"
  ELEVATED_ARGS=()
  [[ "$SKIP_HELLO_WORLD" == "true" ]] && ELEVATED_ARGS+=(--skip-hello-world)
  [[ "$REMOVE_CONFLICTS" == "true" ]] && ELEVATED_ARGS+=(--remove-conflicts)
  [[ "$REPLACE_LEGACY_REPOSITORY" == "true" ]] && ELEVATED_ARGS+=(--replace-legacy-repo)
  [[ -z "$ADD_USER" ]] || ELEVATED_ARGS+=(--add-user "$ADD_USER")
  log "Elevating with sudo..."
  exec sudo -- "$SCRIPT_PATH" "${ELEVATED_ARGS[@]}"
fi

if ((${#INSTALLED_CONFLICTS[@]} > 0)); then
  if [[ "$REMOVE_CONFLICTS" != "true" ]]; then
    die "conflicting packages are installed: ${INSTALLED_CONFLICTS[*]}. Review their workloads, then rerun with --remove-conflicts. Existing /var/lib/docker data will not be deleted."
  fi
  log "Removing packages that conflict with Docker CE: ${INSTALLED_CONFLICTS[*]}"
  DEBIAN_FRONTEND=noninteractive apt-get remove -y "${INSTALLED_CONFLICTS[@]}"
fi

if [[ -e "$LEGACY_DOCKER_SOURCE_FILE" ]]; then
  if [[ "$LEGACY_REPOSITORY_IS_OFFICIAL" != "true" && "$REPLACE_LEGACY_REPOSITORY" != "true" ]]; then
    die "${LEGACY_DOCKER_SOURCE_FILE} already exists. Review it, then rerun with --replace-legacy-repo to replace it with Docker's current .sources configuration."
  fi
  log "Replacing legacy repository file ${LEGACY_DOCKER_SOURCE_FILE} with Docker's current .sources configuration."
  rm -f "$LEGACY_DOCKER_SOURCE_FILE"
fi

log "Installing repository prerequisites..."
apt-get update
DEBIAN_FRONTEND=noninteractive apt-get install -y ca-certificates curl

install -m 0755 -d /etc/apt/keyrings
KEY_TEMP="$(mktemp)"
SOURCE_TEMP="$(mktemp)"
cleanup() {
  rm -f "$KEY_TEMP" "$SOURCE_TEMP"
}
trap cleanup EXIT

log "Downloading Docker's official APT signing key..."
curl --proto '=https' --tlsv1.2 -fsSL "$DOCKER_KEY_URL" -o "$KEY_TEMP"
[[ -s "$KEY_TEMP" ]] || die "downloaded Docker signing key is empty"
install -m 0644 "$KEY_TEMP" "$DOCKER_KEYRING"

cat >"$SOURCE_TEMP" <<EOF
Types: deb
URIs: ${DOCKER_REPOSITORY_URL}
Suites: ${VERSION_CODENAME}
Components: stable
Architectures: ${ARCHITECTURE}
Signed-By: ${DOCKER_KEYRING}
EOF
install -m 0644 "$SOURCE_TEMP" "$DOCKER_SOURCE_FILE"

log "Installing Docker Engine, CLI, containerd, Buildx, and Compose..."
apt-get update
DEBIAN_FRONTEND=noninteractive apt-get install -y \
  docker-ce \
  docker-ce-cli \
  containerd.io \
  docker-buildx-plugin \
  docker-compose-plugin

if command -v systemctl >/dev/null 2>&1; then
  systemctl enable --now docker
elif command -v service >/dev/null 2>&1; then
  service docker start
else
  warn "No supported service manager was found; start the Docker daemon manually."
fi

command -v docker >/dev/null 2>&1 || die "Docker CLI was not installed"

for _ in {1..15}; do
  if docker info >/dev/null 2>&1; then
    break
  fi
  sleep 1
done
docker info >/dev/null 2>&1 || die "Docker daemon did not become ready; inspect: journalctl -u docker.service"

docker compose version
docker buildx version

if [[ "$SKIP_HELLO_WORLD" != "true" ]]; then
  log "Running Docker's official hello-world verification..."
  docker run --rm hello-world
fi

if [[ -n "$ADD_USER" ]]; then
  warn "The docker group grants root-equivalent host access."
  getent group docker >/dev/null || groupadd docker
  usermod -aG docker "$ADD_USER"
  log "Added '$ADD_USER' to the docker group. Log out and back in before using Docker without sudo."
fi

log "Docker installation completed successfully."
docker version --format 'Docker client {{.Client.Version}}; server {{.Server.Version}}'
