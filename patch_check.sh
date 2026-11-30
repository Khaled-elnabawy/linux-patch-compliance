#!/usr/bin/env bash
# patch_check.sh - Patch compliance check with safe, staged upgrade.
# Run ONLY inside a disposable Ubuntu/Debian environment.
#
# Usage:
#   ./patch_check.sh            # report only: update index, list, simulate (changes nothing)
#   ./patch_check.sh --apply    # also apply the upgrade and verify
#
# Optional: HEALTH_UNIT=<service> to choose the service checked before/after.

set -Eeuo pipefail

HEALTH_UNIT="${HEALTH_UNIT:-rescue-web.service}"
OUT_DIR="${OUT_DIR:-./output}"
APPLY=0
[[ "${1:-}" == "--apply" ]] && APPLY=1

mkdir -p "$OUT_DIR"
log() { printf '\n=== %s ===\n' "$*"; }

{
  log "1. Environment"
  . /etc/os-release && echo "$PRETTY_NAME"
  uname -r
  date -u

  log "2. Baseline (before)"
  systemctl is-system-running || true
  systemctl --failed --no-pager || true
  echo "health unit: $HEALTH_UNIT -> $(systemctl is-active "$HEALTH_UNIT" || true)"

  log "3. Refresh package index"
  sudo apt-get update

  log "4. Available updates"
  apt list --upgradable 2>/dev/null | tee "$OUT_DIR/upgradable.list"
  # Packages to patch: names from the list (skip the "Listing..." header)
  mapfile -t PKGS < <(awk -F/ 'NR>1 && NF>1 {print $1}' "$OUT_DIR/upgradable.list")

  log "5. Current vs candidate versions"
  for p in "${PKGS[@]:-}"; do
    [[ -n "$p" ]] || continue
    printf '%-28s current=%-22s candidate=%s\n' "$p" \
      "$(dpkg-query -W -f='${Version}' "$p")" \
      "$(apt-cache policy "$p" | awk '/Candidate:/ {print $2}')"
  done

  log "6. Simulation (nothing is changed)"
  sudo apt-get -s upgrade | tee "$OUT_DIR/simulation.txt"
  echo "Held back / removals check:"
  grep -E '^(Remv|Not Upgrading|Removing)|Removing: |Not Upgrading: ' "$OUT_DIR/simulation.txt" || true

  if (( APPLY )); then
    log "7. Apply upgrade"
    sudo DEBIAN_FRONTEND=noninteractive apt-get upgrade -y

    log "8. Verify versions"
    for p in "${PKGS[@]:-}"; do
      [[ -n "$p" ]] || continue
      printf '%-28s now=%s\n' "$p" "$(dpkg-query -W -f='${Version}' "$p")"
    done
    echo "Remaining upgradable:"; apt list --upgradable 2>/dev/null | tail -n +2

    log "9. Health check (after)"
    echo "health unit: $HEALTH_UNIT -> $(systemctl is-active "$HEALTH_UNIT" || true)"
    systemctl --failed --no-pager || true

    log "10. Evidence"
    tail -n 8 /var/log/apt/history.log
    ls /var/run/reboot-required 2>&1 || true
  else
    echo
    echo "Report-only mode. Re-run with --apply to install the updates."
  fi
} 2>&1 | tee "$OUT_DIR/patch_check_run.txt"
