#!/bin/bash
#   install            packages only
#   ue [cots|rtue]     default cots = Quectel
#   sniffer            sni5gect on this NUC's B210
#   gnb                Open5GS + srsRAN on the X310 compute node

set -euo pipefail

ROLE="${1:-install}"
UE_TYPE="${2:-${UE_TYPE:-cots}}"
PROFILE=/local/repository
RTUE=/local/rtue
RTUE_GIT="${RTUE_GIT:-https://github.com/oran-testing/ran-tester-ue.git}"
RTUE_BRANCH="${RTUE_BRANCH:-main}"

install_packages() {
  export DEBIAN_FRONTEND=noninteractive
  apt-get update
  apt-get install -y docker.io docker-compose-v2 git uhd-host
  systemctl enable --now docker
  if ! command -v uhd_images_downloader >/dev/null; then
    echo "uhd_images_downloader is missing after installing uhd-host" >&2
    exit 1
  fi
}

sync_rtue() {
  if [[ ! -d "$RTUE/.git" ]]; then
    git clone --branch "$RTUE_BRANCH" "$RTUE_GIT" "$RTUE"
    return
  fi
  git -C "$RTUE" fetch origin "$RTUE_BRANCH"
  git -C "$RTUE" checkout "$RTUE_BRANCH"
  git -C "$RTUE" reset --hard "origin/$RTUE_BRANCH"
}

set_env_var() {
  local file="$1" key="$2" value="$3"
  if grep -q "^${key}=" "$file"; then
    sed -i "s|^${key}=.*|${key}=${value}|" "$file"
  else
    echo "${key}=${value}" >> "$file"
  fi
}

if [[ "$ROLE" == "ue" ]]; then
  case "$UE_TYPE" in
    cots|rtue) ;;
    *)
      echo "Unknown UE type: $UE_TYPE (use cots or rtue)" >&2
      exit 1
      ;;
  esac
fi

if [[ "$ROLE" == "ue" && "$UE_TYPE" == "cots" ]]; then
  exec "$PROFILE/start-cots-ue.sh"
fi

if ! command -v docker >/dev/null || ! command -v uhd_images_downloader >/dev/null; then
  install_packages
fi

sync_rtue

if [[ ! -d "$RTUE/.uhd_images" ]]; then
  (cd "$RTUE" && ./scripts/system_setup.sh --no-confirm)
fi

mkdir -p "$RTUE/powder/configs"
cp "$PROFILE/spec-ue.yaml" "$PROFILE/spec-sniffer.yaml" "$RTUE/powder/"
cp "$PROFILE/configs/"* "$RTUE/powder/configs/"

if [[ -f /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor ]]; then
  echo performance | tee /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor >/dev/null
fi

if [[ "$ROLE" == "install" ]]; then
  echo "Install finished. Start a role with: sudo $0 ue [cots|rtue]|sniffer|gnb"
  exit 0
fi

case "$ROLE" in
  ue) SPEC=powder/spec-ue.yaml ;;
  sniffer) SPEC=powder/spec-sniffer.yaml ;;
  gnb)
    exec "$PROFILE/start-gnb.sh"
    ;;
  *)
    echo "Unknown role: $ROLE" >&2
    exit 1
    ;;
esac

cd "$RTUE"
set_env_var .env DOCKER_CONTROLLER_INIT_CONFIG "$SPEC"
set_env_var .env DOCKER_SYSTEM_DIRECTORY "$RTUE"

export COMPOSE_BAKE=false
docker compose --env-file .env build controller
docker compose --env-file .env up -d --force-recreate controller
echo "Controller started with ${SPEC}"
