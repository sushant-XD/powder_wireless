#!/bin/bash
# Open5GS + srsRAN gNB on the X310 compute node (boot.sh gnb).

set -euo pipefail

PROFILE=/local/repository
RTUE=/local/rtue
SRSRAN=/local/srsran
SRSRAN_GIT="${SRSRAN_GIT:-https://github.com/srsran/srsRAN_Project.git}"
SRSRAN_BRANCH="${SRSRAN_BRANCH:-main}"
PREBUILT_GNB="${PREBUILT_GNB:-ghcr.io/cueltschey/srsgnb}"
X310_ADDR="${X310_ADDR:-192.168.40.2}"

if [[ ! -d "$RTUE/.uhd_images" ]]; then
  echo "Run boot.sh install first" >&2
  exit 1
fi

modprobe sctp 2>/dev/null || true
sysctl -w net.ipv4.ip_forward=1 >/dev/null
sysctl -w net.core.rmem_max=25000000 >/dev/null
sysctl -w net.core.wmem_max=25000000 >/dev/null

iface_with_ipv4_prefix() {
  local prefix="$1"
  local iface
  iface=$(ip -o -4 addr show | awk -v p="$prefix" '$4 ~ p {print $2; exit}')
  iface="${iface%%@*}"
  printf '%s' "$iface"
}

prep_x310_host() {
  local iface
  iface=$(iface_with_ipv4_prefix '^192\.168\.40\.')
  if [[ -z "$iface" ]]; then
    echo "No 192.168.40.0/24 interface. Run this on the X310 compute node, not a NUC." >&2
    exit 1
  fi
  ip link set dev "$iface" mtu 9000
  echo "X310 host iface $iface MTU $(cat /sys/class/net/$iface/mtu)"
  if ping -c 1 -W 2 "$X310_ADDR" >/dev/null 2>&1; then
    echo "X310 $X310_ADDR is reachable"
  else
    echo "X310 $X310_ADDR did not ping. Power-cycle gnb-sdr in Powder List View if UHD fails." >&2
  fi
}

add_host_gnb_addr() {
  local br
  br=$(iface_with_ipv4_prefix '^10\.53\.1\.254/')
  if [[ -z "$br" ]]; then
    echo "ran bridge 10.53.1.254 not found after starting Open5GS" >&2
    exit 1
  fi
  ip addr add 10.53.1.3/24 dev "$br" 2>/dev/null || true
  echo "gNB bind 10.53.1.3 on $br"
}

cpu_march() {
  local flags
  flags=$(grep -m1 '^flags' /proc/cpuinfo || true)
  if [[ "$flags" == *avx512f* ]]; then
    echo x86-64-v4
  elif [[ "$flags" == *avx2* ]]; then
    echo x86-64-v3
  else
    echo x86-64-v2
  fi
}

prebuilt_gnb_runs() {
  docker image inspect "$PREBUILT_GNB" >/dev/null 2>&1 || docker pull "$PREBUILT_GNB"
  docker run --rm --entrypoint gnb "$PREBUILT_GNB" --help >/dev/null 2>&1
}

ensure_srsran_tree() {
  if [[ -f "$SRSRAN/docker/Dockerfile" && -f "$SRSRAN/docker/open5gs/Dockerfile" ]]; then
    return
  fi
  rm -rf "$SRSRAN"
  git clone --depth 1 -b "$SRSRAN_BRANCH" "$SRSRAN_GIT" "$SRSRAN"
}

start_stack() {
  local gnb_up=()
  if [[ "${1:-}" == "no-build" ]]; then
    gnb_up+=(--no-build)
  fi
  docker compose -f docker-compose.gnb.yml up -d --wait 5gc
  add_host_gnb_addr
  docker compose -f docker-compose.gnb.yml up -d --wait "${gnb_up[@]}" gnb
}

prep_x310_host

if [[ ! -f "$SRSRAN/docker/open5gs/Dockerfile" ]]; then
  ensure_srsran_tree
fi

if [[ ! -f "$SRSRAN/docker/open5gs/Dockerfile" ]]; then
  echo "Missing $SRSRAN/docker/open5gs/Dockerfile after clone" >&2
  exit 1
fi

MARCH="$(cpu_march)"
export PROFILE RTUE
export SRSRAN_CTX="$SRSRAN"
export SRSRAN_OPEN5GS_CTX="$SRSRAN/docker/open5gs"
export OPEN_5GS_ENV_FILE="$PROFILE/configs/open5gs.env"
export SRS_GNB_MARCH="$MARCH"
export COMPOSE_BAKE=false

cd "$PROFILE"

if prebuilt_gnb_runs; then
  echo "Using prebuilt $PREBUILT_GNB (gnb --help ran on this CPU)"
  export SRS_GNB_IMAGE="$PREBUILT_GNB"
  start_stack no-build
else
  echo "Prebuilt $PREBUILT_GNB is unusable on this CPU (need $MARCH). Building powder-srsgnb:$MARCH"
  ensure_srsran_tree
  export SRS_GNB_IMAGE="powder-srsgnb:${MARCH}"
  docker compose -f docker-compose.gnb.yml build 5gc gnb
  start_stack
fi

echo "Open5GS (open5gs_5gc) and gNB (srsran_gnb) are up"
echo "gNB image: $SRS_GNB_IMAGE"
echo "Logs: sudo docker logs -f open5gs_5gc   or   sudo docker logs -f srsran_gnb"
