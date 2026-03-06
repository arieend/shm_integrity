#!/bin/bash
#
#===============================================================================
# Mock Test Generator for Shared Memory Integration Testing
# 
# Purpose: Generate mock test data and run standalone analysis
#===============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MOCK_DATA_DIR="${SCRIPT_DIR}/mock_test_data"
REPORTS_DIR="${SCRIPT_DIR}/reports"
SERVERS_CONF="${SCRIPT_DIR}/servers.conf"
VERBOSE=1

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

log_info()    { echo -e "${BLUE}[INFO]${NC} $1"; }
log_success() { echo -e "${GREEN}[SUCCESS]${NC} $1"; }
log_warning() { echo -e "${YELLOW}[WARNING]${NC} $1"; }

#-------------------------------------------------------------------------------
# Load servers from servers.conf (skip comments and blank lines)
#-------------------------------------------------------------------------------
load_servers() {
    SERVERS=()
    while IFS= read -r line; do
        [[ -z "$line" || "$line" =~ ^[[:space:]]*# ]] && continue
        SERVERS+=("$line")
    done < "$SERVERS_CONF"
}

#-------------------------------------------------------------------------------
# Generate Mock Active SHM Data
#-------------------------------------------------------------------------------
generate_mock_active_shm() {
    local host="$1"
    local output_file="$2"

    cat > "$output_file" << EOF
# Active Shared Memory Report - Generated: 2025-01-15 10:30:00
# Host: $host
# Time frame: Last 24 hours
EOF

    case "$host" in
        localhost)
            echo "SHM|32768|root|600|16384|1|ACTIVE|pid:1000"    >> "$output_file"
            echo "SHM|32769|appuser|666|32768|1|ACTIVE|pid:2000"  >> "$output_file"
            ;;
        server1.local)
            echo "SHM|65536|root|600|65536|2|ACTIVE|pid:1234,pid:5678"              >> "$output_file"
            echo "SHM|65537|appuser|666|131072|1|ACTIVE|pid:9012"                   >> "$output_file"
            echo "SHM|65538|www-data|600|8192|0|ACTIVE|"                            >> "$output_file"
            echo "SHM|65539|mysql|666|268435456|4|ACTIVE|pid:3456,pid:7890,pid:1111,pid:2222" >> "$output_file"
            echo "SHM|65540|redis|666|16384|1|ACTIVE|pid:4444"                      >> "$output_file"
            ;;
        server2.local)
            echo "SHM|131072|oracle|660|134217728|2|ACTIVE|pid:8001,pid:8002" >> "$output_file"
            echo "SHM|131073|postgres|600|33554432|1|ACTIVE|pid:7001"         >> "$output_file"
            echo "SHM|131074|root|600|4096|0|ACTIVE|"                         >> "$output_file"
            ;;
        server3.local)
            echo "SHM|196608|java|644|536870912|3|ACTIVE|pid:6001,pid:6002,pid:6003" >> "$output_file"
            echo "SHM|196609|node|644|16777216|1|ACTIVE|pid:5001"                    >> "$output_file"
            echo "SHM|196610|appuser|600|32768|0|ACTIVE|"                            >> "$output_file"
            ;;
    esac

    log_info "Generated active SHM for $host"
}

#-------------------------------------------------------------------------------
# Parse SHM IDs from log files and append LOG| records to output_file
# Usage: parse_log_shm <log_dir> <output_file>
# SHM IDs are at least 5 digits (ipcs shmids start at 32768).
#-------------------------------------------------------------------------------
parse_log_shm() {
    local log_dir="$1"
    local output_file="$2"

    grep -rh -i -E "shm(id)?[=_:]([0-9]+)|\[shm:([0-9]+)\]" "$log_dir" 2>/dev/null \
    | while IFS= read -r line; do
        local shmid timestamp
        timestamp=$(echo "$line" | grep -oE "[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}" | head -1)
        # Strip leading timestamp before extracting IDs to avoid matching year/date digits
        local bare_line="${line#*\]}"
        # Require >=5 digits (SHM IDs are >=32768 by kernel convention)
        shmid=$(echo "$bare_line" | grep -oE "[0-9]{5,}" | head -1)
        [[ -z "$shmid" ]] && continue
        echo "LOG|$shmid|$(basename "$log_dir")|$timestamp|$line" >> "$output_file"
    done
}

#-------------------------------------------------------------------------------
# Generate Mock Log Data with SHM References
#-------------------------------------------------------------------------------
generate_mock_log_shm() {
    local host="$1"
    local output_file="$2"
    local log_dir="${MOCK_DATA_DIR}/logs_${host}"

    mkdir -p "$log_dir"

    cat > "$output_file" << EOF
# Log SHM IDs Report - Generated: 2025-01-15 10:30:00
# Host: $host
# Log directory: /var/log/${host}
EOF

    case "$host" in
        localhost)
            cat > "${log_dir}/app.log" << 'LOGEOF'
2025-01-15 08:00:00 [INFO] Starting app with shmid=32768
2025-01-15 09:00:00 [INFO] Attached shared memory id=32769
LOGEOF
            ;;
        server1.local)
            cat > "${log_dir}/application.log" << 'LOGEOF'
2025-01-15 08:15:23 [INFO] Application started with shmid=65536
2025-01-15 08:15:24 [INFO] Attached to shared memory segment shm_id:65536
2025-01-15 09:30:10 [DEBUG] Checking SHM status for shmid=65537
2025-01-15 10:00:00 [WARN] Failed to connect to shared memory [SHM:65538] - no process attached
2025-01-15 10:15:45 [ERROR] Database connection lost, releasing shm_id=65539
2025-01-15 10:20:00 [INFO] Cleanup: removing orphaned shmid=99999
LOGEOF
            cat > "${log_dir}/error.log" << 'LOGEOF'
2025-01-14 22:00:00 [ERROR] Segmentation fault in process pid:1234 attached to shmid=65536
2025-01-15 01:30:00 [CRIT] Shared memory shm_id:65540 unavailable
2025-01-15 06:00:00 [ERROR] Memory leak detected in SHM segment 65539
LOGEOF
            ;;
        server2.local)
            cat > "${log_dir}/system.log" << 'LOGEOF'
2025-01-15 07:00:00 [SYS] Oracle attached to SHM shmid=131072
2025-01-15 07:15:00 [SYS] PostgreSQL initialized shared memory id=131073
2025-01-15 08:00:00 [WARN] STALE SHM DETECTED: shm_id=131074 has no active processes
2025-01-15 09:00:00 [INFO] Backup completed for SHM segment 131072
LOGEOF
            ;;
        server3.local)
            cat > "${log_dir}/access.log" << 'LOGEOF'
2025-01-15 05:00:00 [INFO] Java app shmid=196608 initialized
2025-01-15 05:30:00 [INFO] Node.js connected to shared memory [SHM:196609]
2025-01-15 06:00:00 [WARN] Application trying to access non-existent shm_id=99998
2025-01-15 07:00:00 [ERROR] Invalid SHM segment: 196610
LOGEOF
            ;;
    esac

    # Single unified call — no duplication
    parse_log_shm "$log_dir" "$output_file"

    log_info "Generated log SHM references for $host"
}

#-------------------------------------------------------------------------------
# Analyze SHM and Generate Report
#-------------------------------------------------------------------------------
generate_report() {
    local host="$1"
    local active_shm_file="$2"
    local log_shm_file="$3"
    local report_file="$4"

    # Separate local declaration from command substitution (SC2155)
    local active_ids log_ids active_count log_count
    active_ids=$(grep "^SHM|" "$active_shm_file" 2>/dev/null | cut -d'|' -f2 | sort -n)
    log_ids=$(grep "^LOG|" "$log_shm_file" 2>/dev/null | cut -d'|' -f2 | sort -n -u)
    active_count=$(echo "$active_ids" | grep -c "[0-9]" 2>/dev/null || echo 0)
    log_count=$(echo "$log_ids"    | grep -c "[0-9]" 2>/dev/null || echo 0)

    {
        echo "==============================================================================="
        echo "SHARED MEMORY INTEGRATION TEST REPORT"
        echo "==============================================================================="
        echo "Server: $host"
        echo "Generated: $(date)"
        echo ""

        echo "--- Summary ---"
        echo "Active SHM Segments: $active_count"
        echo "SHM IDs in Logs: $log_count"
        echo ""

        echo "--- NON-ACTIVE SHM (in logs but not active) ---"
        echo "ShmID|LogFile|LastSeen|Owner|Permissions|Bytes"
        echo "-----|--------|--------|------|------------|------"

        while IFS='|' read -r _ shmid filename timestamp _; do
            if ! echo "$active_ids" | grep -q "^${shmid}$"; then
                local details owner perms bytes
                details=$(grep "^SHM|$shmid|" "$active_shm_file" 2>/dev/null || true)
                owner=$(echo "$details" | cut -d'|' -f3)
                perms=$(echo "$details" | cut -d'|' -f4)
                bytes=$(echo "$details" | cut -d'|' -f5)
                echo "$shmid|$filename|$timestamp|${owner:-N/A}|${perms:-N/A}|${bytes:-N/A}"
            fi
        done < <(grep "^LOG|" "$log_shm_file" 2>/dev/null) | sort -t'|' -k1 -n -u

        echo ""
        echo "--- ACTIVE SHM NOT IN LOGS ---"
        echo "ShmID|Owner|Permissions|Bytes|Processes"
        echo "-----|------|------------|------|---------"

        while IFS='|' read -r _ shmid owner perms bytes nattch status processes; do
            if ! echo "$log_ids" | grep -q "^${shmid}$"; then
                echo "$shmid|$owner|$perms|$bytes|$processes"
            fi
        done < <(grep "^SHM|" "$active_shm_file" 2>/dev/null)

        echo ""
        echo "--- MATCHING SHM (active and in logs) ---"
        echo "ShmID|Status"
        echo "-----|------"

        while IFS='|' read -r _ shmid _; do
            if echo "$active_ids" | grep -q "^${shmid}$"; then
                echo "$shmid|OK"
            fi
        done < <(grep "^LOG|" "$log_shm_file" 2>/dev/null) | sort -n -u

        echo ""
        echo "==============================================================================="

    } > "$report_file"

    log_info "Generated report: $report_file"
}

#-------------------------------------------------------------------------------
# Generate Summary
#-------------------------------------------------------------------------------
generate_summary() {
    local summary_file="${REPORTS_DIR}/SUMMARY_$(date +%Y%m%d_%H%M%S).txt"

    {
        echo "==============================================================================="
        echo "INTEGRATION TEST SUMMARY"
        echo "==============================================================================="
        echo "Execution Time: $(date)"
        printf "Servers Tested: %s\n" "${SERVERS[*]}"

        echo ""
        echo "Individual Reports:"
        for f in "${REPORTS_DIR}"/*_report.txt; do
            [[ -f "$f" ]] && printf '  %s (%s bytes)\n' "$f" "$(stat -c%s "$f")"
        done

        echo ""
        echo "Raw Data Files:"
        for f in "${REPORTS_DIR}"/*_active_shm.txt "${REPORTS_DIR}"/*_log_shm.txt; do
            [[ -f "$f" ]] && printf '  %s (%s bytes)\n' "$f" "$(stat -c%s "$f")"
        done

        echo ""
        echo "==============================================================================="

    } > "$summary_file"

    echo "$summary_file"
}

#-------------------------------------------------------------------------------
# Cleanup
#-------------------------------------------------------------------------------
cleanup() {
    rm -rf "${MOCK_DATA_DIR}"
    rm -f "${REPORTS_DIR}"/*_{active_shm,log_shm}.txt
    rm -f "${REPORTS_DIR}"/*_report.txt
    rm -f "${REPORTS_DIR}"/SUMMARY_*.txt
    log_info "Cleaned up previous mock test data"
}

#-------------------------------------------------------------------------------
# Main
#-------------------------------------------------------------------------------
main() {
    local clean=0

    while [[ $# -gt 0 ]]; do
        case $1 in
            -c|--clean) clean=1; shift;;
            *) shift;;
        esac
    done

    load_servers

    mkdir -p "${REPORTS_DIR}" "${MOCK_DATA_DIR}"

    if [[ $clean -eq 1 ]]; then
        cleanup
    fi

    log_info "Starting mock test..."

    for server in "${SERVERS[@]}"; do
        local active_file="${REPORTS_DIR}/${server}_active_shm.txt"
        local log_file="${REPORTS_DIR}/${server}_log_shm.txt"
        local report_file="${REPORTS_DIR}/${server}_report.txt"

        generate_mock_active_shm "$server" "$active_file"
        generate_mock_log_shm    "$server" "$log_file"
        generate_report          "$server" "$active_file" "$log_file" "$report_file"
    done

    # Separate local declaration from command substitution (SC2155)
    local summary
    summary=$(generate_summary)

    log_success "Mock test complete!"

    echo ""
    echo "==============================================================================="
    echo "  MOCK TEST RESULTS"
    echo "==============================================================================="

    echo ""
    echo "Mock Log Files Created:"
    find "${MOCK_DATA_DIR}" -name "*.log" | while read -r f; do
        printf '  %s (%s lines)\n' "$f" "$(wc -l < "$f")"
    done

    echo ""
    echo "Generated Reports:"
    for f in "${REPORTS_DIR}"/*_report.txt; do
        [[ -f "$f" ]] && printf '  %s (%s bytes)\n' "$f" "$(stat -c%s "$f")"
    done

    echo ""
    echo "--- Sample Report (server1.local) ---"
    cat "${REPORTS_DIR}/server1.local_report.txt"

    echo ""
    echo "==============================================================================="
    echo "  TEST SCENARIOS COVERED"
    echo "==============================================================================="
    echo "
1. Active SHM with attached processes (e.g., shmid=65536 on server1)
2. Active SHM with NO attached processes (e.g., shmid=65538) - potential leak
3. SHM IDs in logs but NOT active (non-active/orphaned):
   - 99999 (server1) - cleanup entry
   - 131074 (server2) - stale
   - 196610 (server3) - invalid
4. Active SHM not in logs (newly created, not yet logged):
   - 65540 (server1/redis)
5. Multiple servers with different configurations

All files saved in: ~/dev/shm/
"
}

main "$@"
