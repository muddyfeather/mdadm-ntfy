#!/usr/bin/env bash
# State-aware mdadm --monitor PROGRAM handler for ntfy push notifications.
# Inspects Linux sysfs (/sys/block/<md>/md/*), /proc/mdstat, and mdcheck state
# to suppress false positives and routine scrub noise while enriching real alerts.
#
# Adapted from: https://github.com/farooqu/mdadm-ntfy (GPLv3)
# Original Authors: Daniele Sluijters, Umer Farooq
# License: GPLv3

set -euo pipefail

EVENT="${1:-TestMessage}"
ARRAY="${2:-/dev/md0}"
DEVICE="${3:-}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Load environment configuration (optional external file, system file, local .env)
if [[ -n "${MDADM_NTFY_ENV_FILE:-}" && -f "${MDADM_NTFY_ENV_FILE}" ]]; then
    # shellcheck disable=SC1090
    source "${MDADM_NTFY_ENV_FILE}"
fi
if [[ -f "/etc/mdadm-ntfy.env" ]]; then
    # shellcheck disable=SC1091
    source "/etc/mdadm-ntfy.env"
fi
if [[ -f "${SCRIPT_DIR}/.env" ]]; then
    # shellcheck disable=SC1091
    source "${SCRIPT_DIR}/.env"
    # Re-source MDADM_NTFY_ENV_FILE if it was defined inside .env
    if [[ -n "${MDADM_NTFY_ENV_FILE:-}" && -f "${MDADM_NTFY_ENV_FILE}" ]]; then
        # shellcheck disable=SC1090
        source "${MDADM_NTFY_ENV_FILE}"
    fi
fi

# ntfy connection settings (sane defaults, no PII)
NTFY_URL="${NTFY_URL:-${NTFY_SERVER:-https://ntfy.sh}}"
NTFY_URL="${NTFY_URL%/}"
NTFY_TOPIC="${NTFY_TOPIC:-${TOPIC:-mdadm-alerts}}"
TITLE="${TITLE:-RAID Alert ($(hostname -s))}"
TOKEN="${NTFY_TOKEN:-}"

# Configurable notification policy flags (1=notify, 0=suppress to syslog only).
# P1 failure events (Fail, DegradedArray, genuine DeviceDisappeared, mismatches)
# are always enabled and cannot be silenced by flags.
NOTIFY_ON_FAILSPARE="${NOTIFY_ON_FAILSPARE:-1}"
NOTIFY_ON_SPARES_MISSING="${NOTIFY_ON_SPARES_MISSING:-1}"
NOTIFY_ON_RESYNC="${NOTIFY_ON_RESYNC:-1}"
NOTIFY_ON_SCRUB_COMPLETE="${NOTIFY_ON_SCRUB_COMPLETE:-1}"
NOTIFY_ON_SCRUB_WINDOW="${NOTIFY_ON_SCRUB_WINDOW:-0}"
NOTIFY_ON_PROGRESS="${NOTIFY_ON_PROGRESS:-0}"
NOTIFY_ON_NEW_ARRAY="${NOTIFY_ON_NEW_ARRAY:-0}"
NOTIFY_ON_FALSE_DISAPPEAR="${NOTIFY_ON_FALSE_DISAPPEAR:-0}"
NOTIFY_ON_UNKNOWN="${NOTIFY_ON_UNKNOWN:-1}"

MD_NAME="$(basename "$ARRAY")"
SYS_MD="/sys/block/${MD_NAME}/md"
STATE_DIR="${MDADM_NTFY_STATE_DIR:-/run/mdadm-ntfy}"
mkdir -p "$STATE_DIR"

DEGRADED="unknown"
SYNC_ACTION="unknown"
ARRAY_STATE="unknown"
MISMATCH_CNT="0"
MDSTAT_BLOCK=""

if [[ -d "$SYS_MD" ]]; then
    DEGRADED="$(cat "${SYS_MD}/degraded" 2>/dev/null || echo "unknown")"
    SYNC_ACTION="$(cat "${SYS_MD}/sync_action" 2>/dev/null || echo "unknown")"
    ARRAY_STATE="$(cat "${SYS_MD}/array_state" 2>/dev/null || echo "unknown")"
    MISMATCH_CNT="$(cat "${SYS_MD}/mismatch_cnt" 2>/dev/null || echo "0")"
    MDSTAT_BLOCK="$(awk -v dev="$MD_NAME" '$1 == dev {print; p=1; next} p && /^$/ {p=0} p {print}' /proc/mdstat 2>/dev/null || true)"
fi

mdcheck_active() {
    compgen -G "/var/lib/mdcheck/MD_UUID_*" >/dev/null 2>&1
}

is_enabled() {
    [[ "${1:-0}" == "1" || "${1:-0}" == "true" ]]
}

log_msg() {
    local msg="$1"
    if [[ -S /dev/log ]]; then
        logger -t mdadm-ntfy "$msg" || true
    else
        printf '%s mdadm-ntfy: %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$msg" >&2
    fi
}

telemetry_block() {
    local host
    host="$(hostname -s)"
    local out="Host: ${host} | State: ${ARRAY_STATE} | Degraded: ${DEGRADED} | Action: ${SYNC_ACTION} | Mismatches: ${MISMATCH_CNT}"
    if [[ -n "$MDSTAT_BLOCK" ]]; then
        out="${out}\n\n${MDSTAT_BLOCK}"
    fi
    printf '%b' "$out"
}

send_message() {
    local priority="$1"
    local summary="$2"
    local body="${3:-}"
    local tags="floppy_disk"

    case "$priority" in
        urgent) tags="rotating_light,floppy_disk,warning" ;;
        high)   tags="warning,floppy_disk" ;;
        low)    tags="white_check_mark,floppy_disk" ;;
    esac

    local msg="$summary"
    if [[ -n "$body" ]]; then
        msg="${summary}

${body}"
    fi

    log_msg "[$EVENT] $ARRAY (prio=$priority): $summary"

    local curl_args=(
        -fsS --max-time 10
        -H "Title: $TITLE"
        -H "Priority: $priority"
        -H "Tags: $tags"
        -d "$msg"
    )
    if [[ -n "$TOKEN" ]]; then
        curl_args+=(-H "Authorization: Bearer $TOKEN")
    fi

    curl "${curl_args[@]}" "${NTFY_URL}/${NTFY_TOPIC}" >/dev/null || true
}

case "$EVENT" in
    NewArray)
        if is_enabled "$NOTIFY_ON_NEW_ARRAY"; then
            send_message "low" "Array $ARRAY assembled" "$(telemetry_block)"
        else
            log_msg "[NewArray] $ARRAY ($MD_NAME): state=$ARRAY_STATE degraded=$DEGRADED (suppressed)"
        fi
        ;;
    DeviceDisappeared)
        if [[ -d "$SYS_MD" && "$DEGRADED" == "0" ]]; then
            # Suppress false positive from mdmonitor-oneshot scanning /dev/md/mdX vs /dev/mdX
            if is_enabled "$NOTIFY_ON_FALSE_DISAPPEAR"; then
                send_message "low" "False-positive DeviceDisappeared on $ARRAY" "$(telemetry_block)"
            else
                log_msg "[DeviceDisappeared] $ARRAY: suppressed false positive ($MD_NAME active, degraded=0)"
            fi
            exit 0
        fi
        send_message "urgent" "Array $ARRAY has disappeared!" "Storage array $ARRAY went offline or was disconnected.\n$(telemetry_block)"
        ;;
    Rebuild[0-9]*)
        if is_enabled "$NOTIFY_ON_PROGRESS"; then
            send_message "low" "Array sync progress ($EVENT) on $ARRAY" "$(telemetry_block)"
        else
            log_msg "[$EVENT] $ARRAY: action=$SYNC_ACTION degraded=$DEGRADED (suppressed)"
        fi
        ;;
    RebuildStarted)
        echo "$SYNC_ACTION" > "${STATE_DIR}/${MD_NAME}.last_action"
        if [[ "$SYNC_ACTION" == "check" ]]; then
            if is_enabled "$NOTIFY_ON_SCRUB_WINDOW"; then
                send_message "low" "Parity scrub started/resumed on $ARRAY" "$(telemetry_block)"
            else
                log_msg "[RebuildStarted] $ARRAY: routine parity check started/resumed (suppressed)"
            fi
            exit 0
        fi
        if [[ "$DEGRADED" != "0" || "$SYNC_ACTION" == "recover" ]]; then
            send_message "high" "Array ${SYNC_ACTION} started on $ARRAY" "$(telemetry_block)"
        elif is_enabled "$NOTIFY_ON_RESYNC"; then
            send_message "default" "Array ${SYNC_ACTION} started on $ARRAY" "$(telemetry_block)"
        else
            log_msg "[RebuildStarted] $ARRAY: action=$SYNC_ACTION (suppressed)"
        fi
        ;;
    RebuildFinished)
        last_action=""
        if [[ -f "${STATE_DIR}/${MD_NAME}.last_action" ]]; then
            last_action="$(cat "${STATE_DIR}/${MD_NAME}.last_action" 2>/dev/null || true)"
            rm -f "${STATE_DIR}/${MD_NAME}.last_action"
        fi

        if [[ "$DEGRADED" != "0" ]]; then
            send_message "urgent" "Sync finished on $ARRAY but array is DEGRADED!" "$(telemetry_block)"
        elif [[ "$MISMATCH_CNT" != "0" ]]; then
            send_message "high" "Parity sync on $ARRAY found $MISMATCH_CNT mismatched sectors" "$(telemetry_block)"
        elif [[ "$last_action" == "check" ]] || mdcheck_active; then
            if mdcheck_active; then
                if is_enabled "$NOTIFY_ON_SCRUB_WINDOW"; then
                    send_message "low" "Nightly parity scrub window paused on $ARRAY" "$(telemetry_block)"
                else
                    log_msg "[RebuildFinished] $ARRAY: nightly parity check window paused (mismatch_cnt=0, suppressed)"
                fi
                exit 0
            fi
            if is_enabled "$NOTIFY_ON_SCRUB_COMPLETE"; then
                send_message "low" "Parity scrub completed cleanly on $ARRAY" "0 mismatched sectors detected.\n$(telemetry_block)"
            else
                log_msg "[RebuildFinished] $ARRAY: parity scrub completed cleanly (suppressed)"
            fi
        else
            if is_enabled "$NOTIFY_ON_RESYNC"; then
                send_message "default" "Array recovery/resync completed cleanly on $ARRAY" "$(telemetry_block)"
            else
                log_msg "[RebuildFinished] $ARRAY: recovery/resync completed cleanly (suppressed)"
            fi
        fi
        ;;
    Fail)
        send_message "urgent" "Device failure on $ARRAY" "mdadm marked disk ${DEVICE:-unknown} as faulty on $ARRAY.\n$(telemetry_block)"
        ;;
    FailSpare)
        if is_enabled "$NOTIFY_ON_FAILSPARE"; then
            send_message "urgent" "Spare device failure on $ARRAY" "mdadm marked spare ${DEVICE:-unknown} as faulty on $ARRAY.\n$(telemetry_block)"
        else
            log_msg "[FailSpare] $ARRAY: spare ${DEVICE:-unknown} failed (suppressed)"
        fi
        ;;
    DegradedArray)
        send_message "urgent" "Array $ARRAY is DEGRADED" "RAID redundancy is compromised on $ARRAY.\n$(telemetry_block)"
        ;;
    SparesMissing|SpareMissing)
        if is_enabled "$NOTIFY_ON_SPARES_MISSING"; then
            send_message "high" "Spare drive missing on $ARRAY" "Configured spare drive is not available for $ARRAY.\n$(telemetry_block)"
        else
            log_msg "[$EVENT] $ARRAY (suppressed)"
        fi
        ;;
    SpareActive)
        if is_enabled "$NOTIFY_ON_RESYNC"; then
            send_message "default" "Spare activated on $ARRAY" "Spare disk ${DEVICE:-unknown} replaced a faulty member on $ARRAY.\n$(telemetry_block)"
        else
            log_msg "[SpareActive] $ARRAY: device=${DEVICE:-unknown} (suppressed)"
        fi
        ;;
    MoveSpare)
        if is_enabled "$NOTIFY_ON_RESYNC"; then
            send_message "low" "Spare moved to $ARRAY" "Spare disk ${DEVICE:-unknown} was moved to $ARRAY.\n$(telemetry_block)"
        else
            log_msg "[MoveSpare] $ARRAY: device=${DEVICE:-unknown} (suppressed)"
        fi
        ;;
    TestMessage)
        send_message "low" "mdadm monitor probe OK on $ARRAY" "$(telemetry_block)"
        ;;
    *)
        if is_enabled "$NOTIFY_ON_UNKNOWN"; then
            send_message "default" "mdadm event: $EVENT on $ARRAY" "Device: ${DEVICE:-none}\n$(telemetry_block)"
        else
            log_msg "[$EVENT] $ARRAY: device=${DEVICE:-none} (suppressed)"
        fi
        ;;
esac
exit 0
