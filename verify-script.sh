#!/usr/bin/env bash
# verify_boq.sh — Auto-verify Ubuntu server against a Hardware BOQ
# By : Mehul Minat
# Date : 30 Aug - 2025
# Version : 1.0
#
# Usage examples:
#   sudo ./verify_boq.sh --cpu-cores 8 --ram-gb 32 --disk-gb 500 --require-single-disk yes
#   sudo ./verify_boq.sh --from-env ./boq.env
#
# Exit codes: 0 = all checks passed, 1 = one or more checks failed, 2 = usage error

set -euo pipefail

red()   { printf "\033[31m%s\033[0m\n" "$*"; }
green() { printf "\033[32m%s\033[0m\n" "$*"; }
yellow(){ printf "\033[33m%s\033[0m\n" "$*"; }

usage() {
  cat <<'EOF'
verify_boq.sh — Auto-verify Ubuntu server against a Hardware BOQ

Required/optional inputs (via flags or an env file):
  --cpu-cores N             Minimum CPU cores (vCPUs) required
  --ram-gb N                Minimum RAM in GiB required (integer or decimal)
  --disk-gb N               Minimum disk size in GB (decimal GB, allows tolerance)
  --os-version V            Expected Ubuntu version ID (e.g., 24.04)
  --os-name NAME            Expected OS name (default: Ubuntu)
  --require-single-disk yes|no  If 'yes', require exactly 1 non-removable disk (default: yes)
  --min-dns N               Minimum count of configured DNS servers (default: 2)
  --from-env FILE           Read KEY=VALUE pairs from FILE (see boq.env example)

Tolerances:
  RAM tolerance: 0.5 GiB (to account for reserved memory)
  Disk tolerance: 5 GB (vendor rounding and decimal/GiB differences)

Examples:
  sudo ./verify_boq.sh --cpu-cores 8 --ram-gb 32 --disk-gb 500 --os-version 24.04
  sudo ./verify_boq.sh --from-env ./boq.env

Exit codes:
  0 = all checks passed
  1 = one or more checks failed
  2 = invalid usage
EOF
}

# Defaults
EXPECTED_CPU=""
EXPECTED_RAM_GIB=""
EXPECTED_DISK_GB=""
EXPECTED_OS_VERSION="24.04"
EXPECTED_OS_NAME="Ubuntu"
REQUIRE_SINGLE_DISK="yes"
MIN_DNS=2
RAM_TOL_GIB=0.5
DISK_TOL_GB=5

# Read KEY=VALUE env file
load_env_file() {
  local file="$1"
  if [[ ! -f "$file" ]]; then
    red "Env file not found: $file"
    exit 2
  fi
  # shellcheck disable=SC1090
  set -a; source "$file"; set +a
  # Map to internal vars if present
  [[ -n "${CPU_CORES:-}" ]]         && EXPECTED_CPU="$CPU_CORES"
  [[ -n "${RAM_GB:-}" ]]            && EXPECTED_RAM_GIB="$RAM_GB"
  [[ -n "${DISK_GB:-}" ]]           && EXPECTED_DISK_GB="$DISK_GB"
  [[ -n "${OS_VERSION:-}" ]]        && EXPECTED_OS_VERSION="$OS_VERSION"
  [[ -n "${OS_NAME:-}" ]]           && EXPECTED_OS_NAME="$OS_NAME"
  [[ -n "${REQUIRE_SINGLE_DISK:-}" ]] && REQUIRE_SINGLE_DISK="$REQUIRE_SINGLE_DISK"
  [[ -n "${MIN_DNS:-}" ]]           && MIN_DNS="$MIN_DNS"
}

# Parse CLI args
if [[ $# -eq 0 ]]; then
  usage; exit 2
fi

while [[ $# -gt 0 ]]; do
  case "$1" in
    --cpu-cores)         EXPECTED_CPU="$2"; shift 2 ;;
    --ram-gb)            EXPECTED_RAM_GIB="$2"; shift 2 ;;
    --disk-gb)           EXPECTED_DISK_GB="$2"; shift 2 ;;
    --os-version)        EXPECTED_OS_VERSION="$2"; shift 2 ;;
    --os-name)           EXPECTED_OS_NAME="$2"; shift 2 ;;
    --require-single-disk) REQUIRE_SINGLE_DISK="$2"; shift 2 ;;
    --min-dns)           MIN_DNS="$2"; shift 2 ;;
    --from-env)          load_env_file "$2"; shift 2 ;;
    -h|--help)           usage; exit 0 ;;
    *) red "Unknown option: $1"; usage; exit 2 ;;
  esac
done

failures=0

# Helper: float compare (returns 0 if a >= b)
ge_float() {
  awk -v a="$1" -v b="$2" 'BEGIN {exit (a+0 >= b+0)?0:1}'
}

# Detect OS
OS_NAME="$(. /etc/os-release; echo "$NAME")"
OS_VERSION_ID="$(. /etc/os-release; echo "$VERSION_ID")"
PRETTY_NAME="$(. /etc/os-release; echo "$PRETTY_NAME")"

echo "== OS =="
echo "Detected: $PRETTY_NAME"
if [[ -n "$EXPECTED_OS_NAME" ]] && [[ "$OS_NAME" != "$EXPECTED_OS_NAME" ]]; then
  red "OS name mismatch: expected '$EXPECTED_OS_NAME', got '$OS_NAME'"
  ((failures++))
else
  green "OS name OK: $OS_NAME"
fi
if [[ -n "$EXPECTED_OS_VERSION" ]] && [[ "$OS_VERSION_ID" != "$EXPECTED_OS_VERSION" ]]; then
  red "OS version mismatch: expected '$EXPECTED_OS_VERSION', got '$OS_VERSION_ID'"
  ((failures++))
else
  green "OS version OK: $OS_VERSION_ID"
fi

# CPU cores
echo "== CPU =="
CPU_CORES="$(nproc --all)"
echo "Detected cores: $CPU_CORES"
if [[ -n "$EXPECTED_CPU" ]]; then
  if [[ "$CPU_CORES" -lt "$EXPECTED_CPU" ]]; then
    red "CPU cores insufficient: expected >= $EXPECTED_CPU, got $CPU_CORES"
    ((failures++))
  else
    green "CPU cores OK (>= $EXPECTED_CPU)"
  fi
fi

# RAM (GiB)
echo "== RAM =="
MEM_KIB="$(awk '/MemTotal:/ {print $2}' /proc/meminfo)"
MEM_GIB="$(awk -v kib="$MEM_KIB" 'BEGIN { printf "%.2f", kib/1024/1024 }')"
echo "Detected RAM: ${MEM_GIB} GiB (from /proc/meminfo)"
if [[ -n "$EXPECTED_RAM_GIB" ]]; then
  # allow tolerance under-reporting by 0.5 GiB
  REQUIRED_MIN="$(awk -v req="$EXPECTED_RAM_GIB" -v tol="$RAM_TOL_GIB" 'BEGIN{printf "%.2f", req - tol}')"
  if ge_float "$MEM_GIB" "$REQUIRED_MIN"; then
    green "RAM OK (>= ${EXPECTED_RAM_GIB} GiB, tolerance ${RAM_TOL_GIB} GiB)"
  else
    red "RAM insufficient: expected >= ${EXPECTED_RAM_GIB} GiB (allowing -${RAM_TOL_GIB}), got ${MEM_GIB} GiB"
    ((failures++))
  fi
fi

# Disks
echo "== Storage =="
# Non-removable disks (TYPE=disk). Filter loop/rom
mapfile -t DISKS < <(lsblk -ndo NAME,TYPE | awk '$2=="disk"{print "/dev/"$1}')
DISK_COUNT="${#DISKS[@]}"
echo "Detected disks: $DISK_COUNT -> ${DISKS[*]:-none}"

if [[ "$REQUIRE_SINGLE_DISK" == "yes" ]]; then
  if [[ "$DISK_COUNT" -ne 1 ]]; then
    red "Expected exactly 1 disk, but found $DISK_COUNT"
    ((failures++))
  else
    green "Single disk OK"
  fi
fi

if [[ "$DISK_COUNT" -ge 1 ]]; then
  PRIMARY_DISK="${DISKS[0]}"
  SIZE_BYTES="$(blockdev --getsize64 "$PRIMARY_DISK")"
  SIZE_GB="$(awk -v b="$SIZE_BYTES" 'BEGIN{printf "%.0f", b/1000/1000/1000}')"
  echo "Primary disk: $PRIMARY_DISK  Size: ${SIZE_GB} GB (decimal)"
  if [[ -n "$EXPECTED_DISK_GB" ]]; then
    REQUIRED_MIN_DISK="$(awk -v req="$EXPECTED_DISK_GB" -v tol="$DISK_TOL_GB" 'BEGIN{printf "%.0f", req - tol}')"
    if [[ "$SIZE_GB" -ge "$REQUIRED_MIN_DISK" ]]; then
      green "Disk size OK (>= ${EXPECTED_DISK_GB} GB, tolerance ${DISK_TOL_GB} GB)"
    else
      red "Disk size insufficient: expected >= ${EXPECTED_DISK_GB} GB (allowing -${DISK_TOL_GB}), got ${SIZE_GB} GB"
      ((failures++))
    fi
  fi
fi

# Networking: Static IPv4 + DNS count
echo "== Networking =="
static_ok="unknown"
dns_count=0

if command -v nmcli >/dev/null 2>&1; then
  # Check active connection ipv4.method
  while IFS= read -r CONN; do
    method="$(nmcli -g ipv4.method connection show "$CONN" 2>/dev/null || true)"
    if [[ "$method" == "manual" ]]; then static_ok="yes"; fi
  done < <(nmcli -t -f NAME connection show --active 2>/dev/null || true)
fi

if [[ "$static_ok" != "yes" ]]; then
  # Try netplan YAML heuristic: dhcp4: false & addresses present
  if compgen -G "/etc/netplan/*.yaml" > /dev/null; then
    if grep -Eq 'dhcp4:\s*false' /etc/netplan/*.yaml && grep -Eq 'addresses:\s*\[?[0-9]' /etc/netplan/*.yaml; then
      static_ok="yes"
    else
      static_ok="no"
    fi
  else
    static_ok="no"
  fi
fi

# DNS count from resolvectl or resolv.conf
if command -v resolvectl >/dev/null 2>&1; then
  dns_count="$(resolvectl status 2>/dev/null | awk '/DNS Servers:/ { for (i=3; i<=NF; i++) print $i }' \
     | grep -Eo '([0-9]{1,3}\.){3}[0-9]{1,3}|([0-9a-fA-F:]+:[0-9a-fA-F:]+)' | sort -u | wc -l | tr -d ' ')"
fi
if [[ -z "${dns_count:-}" || "$dns_count" -eq 0 ]]; then
  dns_count="$(awk '/^nameserver/ {print $2}' /etc/resolv.conf \
     | grep -v '^127\.' | sort -u | wc -l | tr -d ' ')"
fi

echo "Static IPv4 config detected: $static_ok"
echo "DNS servers detected: $dns_count"

if [[ "$static_ok" != "yes" ]]; then
  red "Static IPv4 NOT detected"
  ((failures++))
else
  green "Static IPv4 OK"
fi

if [[ "$dns_count" -lt "$MIN_DNS" ]]; then
  red "DNS servers insufficient: expected >= $MIN_DNS, got $dns_count"
  ((failures++))
else
  green "DNS server count OK (>= $MIN_DNS)"
fi

echo "== Summary =="
if [[ "$failures" -eq 0 ]]; then
  green "ALL CHECKS PASSED ✅"
  exit 0
else
  red "$failures CHECK(S) FAILED ❌"
  exit 1
fi
