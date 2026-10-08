#!/usr/bin/env bash
# Watchdog for a CapRover app. Run it from cron on the VPS.
#
# Required environment variables:
#   WATCHDOG_URL      public URL to check (e.g. the app domain)
#   WATCHDOG_SERVICE  Swarm service name (srv-captain--<app-name>)
#
# Optional:
#   WATCHDOG_RETRIES  failed checks before acting (default 3)
#   WATCHDOG_LOG      log file path (default /var/log/caprover-watchdog.log)

set -u

: "${WATCHDOG_URL:?WATCHDOG_URL is required}"
: "${WATCHDOG_SERVICE:?WATCHDOG_SERVICE is required}"
RETRIES="${WATCHDOG_RETRIES:-3}"
LOG_FILE="${WATCHDOG_LOG:-/var/log/caprover-watchdog.log}"

log() {
    printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" >> "$LOG_FILE"
}

is_up() {
    local code
    code="$(curl -s -o /dev/null -m 10 -w '%{http_code}' "$WATCHDOG_URL")"
    [ "$code" = "200" ]
}

check_with_retries() {
    local i
    for ((i = 1; i <= RETRIES; i++)); do
        is_up && return 0
        sleep 5
    done
    return 1
}

if check_with_retries; then
    exit 0
fi

log "DOWN: $WATCHDOG_URL failed $RETRIES checks, recreating service $WATCHDOG_SERVICE"
docker service update --force "$WATCHDOG_SERVICE" >> "$LOG_FILE" 2>&1
sleep 45

if check_with_retries; then
    log "RECOVERED after recreating $WATCHDOG_SERVICE"
    exit 0
fi

log "STILL DOWN: recreating captain-nginx"
docker service update --force captain-nginx >> "$LOG_FILE" 2>&1
sleep 30

if check_with_retries; then
    log "RECOVERED after recreating captain-nginx"
else
    log "FAILED: still down, manual action needed (check disk, memory, docker service ps)"
    df -h / >> "$LOG_FILE" 2>&1
    free -m >> "$LOG_FILE" 2>&1
    docker service ps "$WATCHDOG_SERVICE" --no-trunc >> "$LOG_FILE" 2>&1
fi
