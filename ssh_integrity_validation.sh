#!/bin/bash
#
#===============================================================================
# Integration Testing Script for Shared Memory IDs Across N Servers
# 
# Purpose: Compare active Shared Memory IDs across servers with entries in 
#          corresponding log files and generate detailed reports.
#
# Usage: ./ssh_integrity_validation.sh [OPTIONS]
#   -c, --config FILE      Server config file (default: servers.conf)
#   -l, --logconf FILE    Log pattern config file (default: logpattern.conf)
#   -o, --output DIR      Output directory for reports (default: ./reports)
#   -v, --verbose         Enable verbose output
#   -h, --help            Show this help message
#
# Author: Integration Test Suite
# Version: 1.1.0
#===============================================================================

set -euo pipefail

#-------------------------------------------------------------------------------
# Configuration Defaults
#-------------------------------------------------------------------------------
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_FILE="${SCRIPT_DIR}/servers.conf"
LOG_CONF_FILE="${SCRIPT_DIR}/logpattern.conf"
OUTPUT_DIR="${SCRIPT_DIR}/reports"
VERBOSE=0
SSH_OPTIONS="-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=10 -o BatchMode=yes"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

#-------------------------------------------------------------------------------
# Globals (initialized in load_config)
#-------------------------------------------------------------------------------
declare -a SERVERS=()
declare -a LOG_PATTERNS=()
declare LOG_DIR=""
declare SHM_TIME_FRAME_HOURS=24
LOCAL_HOSTNAME="$(hostname)"   # cached once — avoids a fork per server iteration

#-------------------------------------------------------------------------------
# Helper Functions
#-------------------------------------------------------------------------------
log_info() { echo -e "${BLUE}[INFO]${NC} $1"; }
log_success() { echo -e "${GREEN}[SUCCESS]${NC} $1"; }
log_warning() { echo -e "${YELLOW}[WARNING]${NC} $1"; }
log_error() { echo -e "${RED}[ERROR]${NC} $1"; }

verbose() { [[ "${VERBOSE:-0}" -eq 1 ]] && log_info "$1" || true; }

show_help() {
    head -30 "$0" | tail -20
    exit 0
}

# Check if host is local
is_local_host() {
    local host="$1"
    [[ "$host" == "localhost" || "$host" == "127.0.0.1" || "$host" == "$LOCAL_HOSTNAME" ]]
}

#-------------------------------------------------------------------------------
# Configuration Loading
#-------------------------------------------------------------------------------
load_config() {
    log_info "Loading configuration files..."
    
    # Load server list
    if [[ ! -f "$CONFIG_FILE" ]]; then
        log_error "Server config file not found: $CONFIG_FILE"
        exit 1
    fi
    
    # Read servers (skip empty lines and comments)
    SERVERS=()
    while IFS= read -r line; do
        [[ -z "$line" || "$line" =~ ^[[:space:]]*# ]] && continue
        SERVERS+=("$line")
    done < "$CONFIG_FILE"
    
    if [[ ${#SERVERS[@]} -eq 0 ]]; then
        log_error "No servers defined in $CONFIG_FILE"
        exit 1
    fi
    
    verbose "Loaded ${#SERVERS[@]} servers: ${SERVERS[*]}"
    
    # Load log pattern config
    if [[ -f "$LOG_CONF_FILE" ]]; then
        # shellcheck source=/dev/null
        source "$LOG_CONF_FILE"
    else
        log_warning "Log config not found, using defaults"
        LOG_PATTERNS=("access\.log" "error\.log" "application\.log")
        SHM_TIME_FRAME_HOURS=24
    fi
    # Fallback log dir in case logpattern.conf omits it
    LOG_DIR="${LOG_DIR:-/var/log}"

    # Convert LOG_PATTERNS from space-separated string to array (safe — no eval)
    if [[ -n "${LOG_PATTERNS:-}" ]] && [[ ! "$(declare -p LOG_PATTERNS 2>/dev/null)" =~ 'declare -a' ]]; then
        read -ra LOG_PATTERNS <<< "${LOG_PATTERNS}"
    fi
    if [[ ${#LOG_PATTERNS[@]} -eq 0 ]]; then
        LOG_PATTERNS=("access\.log" "error\.log" "application\.log")
    fi
    
    verbose "Log directory: $LOG_DIR"
    verbose "Log patterns: ${LOG_PATTERNS[*]}"
    verbose "SHM time frame: $SHM_TIME_FRAME_HOURS hours"
}

#-------------------------------------------------------------------------------
# SSH Connection Check
#-------------------------------------------------------------------------------
check_ssh_access() {
    local host="$1"
    
    if is_local_host "$host"; then
        verbose "Skipping SSH for localhost: $host"
        return 1
    fi
    
    ssh $SSH_OPTIONS "$host" "echo ok" >/dev/null 2>&1
}

#-------------------------------------------------------------------------------
# Build SSH command based on host type
#-------------------------------------------------------------------------------
get_ssh_cmd() {
    local host="$1"
    
    if is_local_host "$host"; then
        echo "bash -c"
    else
        echo "ssh $SSH_OPTIONS $host"
    fi
}

#-------------------------------------------------------------------------------
# Get Active Shared Memory IDs from a Server
#-------------------------------------------------------------------------------
get_active_shm() {
    local host="$1"
    local output_file="$2"
    
    local ssh_cmd
    ssh_cmd="$(get_ssh_cmd "$host")"
    
    # Build find pattern once
    local find_patterns=""
    for p in "${LOG_PATTERNS[@]:-error\.log}"; do
        find_patterns+=" -name '*${p}*'"
    done
    
    $ssh_cmd '
        LOG_DIR="'"${LOG_DIR}"'"
        TIME_FRAME_HOURS='"${SHM_TIME_FRAME_HOURS:-24}"'
        
        echo "# Active Shared Memory Report - Generated: $(date)"
        echo "# Host: $(hostname)"
        echo "# Time frame: Last ${TIME_FRAME_HOURS} hours"
        echo ""
        
        # Single ipcs call, parse once with awk (performance improvement)
        ipcs -m | tail -n +4 | awk '"'"'
        {
            shmid=$2; owner=$3; perms=$4; bytes=$5; nattch=$6; status=$7
            # Only output if has attached processes
            if (nattch > 0) {
                # Get PIDs in single pass
                cmd = "ipcs -m -i " shmid " 2>/dev/null | grep \"^[ ]*pid\" | awk {print \$4}"
                cmd | getline pids
                close(cmd)
                gsub(/,$/, "", pids)
                if (pids != "") {
                    print "SHM|" shmid "|" owner "|" perms "|" bytes "|" nattch "|ACTIVE|" pids
                }
            }
        }
        '"'"' 2>/dev/null
        
        # Method 2: Check /dev/shm for tmpfs mounts
        if [[ -d /dev/shm ]]; then
            echo ""
            echo "# Filesystem-based SHM usage in /dev/shm:"
            du -sh /dev/shm 2>/dev/null || true
            find /dev/shm -maxdepth 1 -type f -printf "%f|%u|%g|%s\n" 2>/dev/null | \
                awk -F"|" "{print \"FS_SHM|\" \$1 \"|\" \$2 \"|\" \$3 \"|\" \$4}" || true
        fi
        
        # Method 3: Check journal for recently created SHM (optional)
        if command -v journalctl >/dev/null 2>&1; then
            echo ""
            echo "# Recently created SHM segments (from journal):"
            journalctl -k --since "${TIME_FRAME_HOURS} hours ago" 2>/dev/null | \
                grep -i "shm\|shared.*mem" | tail -20 || true
        fi
    ' > "$output_file" 2>&1
    
    verbose "Collected active SHM from $host -> $output_file"
}

#-------------------------------------------------------------------------------
# Extract Shared Memory IDs from Logs
#-------------------------------------------------------------------------------
extract_shm_from_logs() {
    local host="$1"
    local output_file="$2"
    
    local ssh_cmd
    ssh_cmd="$(get_ssh_cmd "$host")"
    
    # Build find pattern once (performance)
    local find_patterns=""
    for p in "${LOG_PATTERNS[@]:-error\.log}"; do
        [[ -n "$find_patterns" ]] && find_patterns+=" -o "
        find_patterns+="-name '*${p}*'"
    done
    
    $ssh_cmd '
        LOG_DIR="'"${LOG_DIR}"'"
        
        echo "# Log SHM IDs Report - Generated: $(date)"
        echo "# Host: $(hostname)"
        echo "# Log directory: $LOG_DIR"
        echo ""
        
        # Find and process logs efficiently
        find "$LOG_DIR" -type f \( '"$find_patterns"' \) 2>/dev/null | head -50 | while read -r logfile; do
            # Single grep call per file with multiple patterns
            grep -h -i -E "shm(id)?[=_:]([0-9]+)|\[shm:([0-9]+)\]|shared.*mem.*(id)?[=_:]?([0-9]+)" \
                "$logfile" 2>/dev/null | head -100 | while read -r line; do
                # Extract all numeric IDs from line
                echo "$line" | grep -oE "[0-9]{4,}" | while read -r shmid; do
                    timestamp=$(echo "$line" | grep -oE "[0-9]{4}-[0-9]{2}-[0-9]{2}[T ][0-9]{2}:[0-9]{2}:[0-9]{2}" | head -1)
                    [[ -z "$timestamp" ]] && timestamp=$(date +"%Y-%m-%d %H:%M:%S")
                    filename=$(basename "$logfile")
                    echo "LOG|$shmid|$filename|$timestamp|$line"
                done
            done
        done | sort -t"|" -k2 -n -u
    ' > "$output_file" 2>&1
    
    verbose "Extracted SHM IDs from logs on $host -> $output_file"
}

#-------------------------------------------------------------------------------
# Analyze and Compare SHM Data
#-------------------------------------------------------------------------------
analyze_shm() {
    local host="$1"
    local active_shm_file="$2"
    local log_shm_file="$3"
    local report_file="$4"
    
    # Load data into arrays once (performance)
    local -A active_map
    local active_ids=()
    local log_ids=()
    
    # Read active SHM into array and map
    while IFS='|' read -r _ shmid owner perms bytes nattch status processes; do
        [[ -z "$shmid" ]] && continue
        active_ids+=("$shmid")
        active_map["$shmid"]="$owner|$perms|$bytes|$processes"
    done < <(grep "^SHM|" "$active_shm_file" 2>/dev/null || true)
    
    # Read log SHM into array
    while IFS='|' read -r _ shmid filename timestamp line; do
        [[ -z "$shmid" ]] && continue
        log_ids+=("$shmid")
    done < <(grep "^LOG|" "$log_shm_file" 2>/dev/null || true)
    
    # Build lookup sets for O(1) lookups instead of O(n) grep
    local active_set="${active_ids[*]}"
    local log_set="${log_ids[*]}"
    
    {
        echo "==============================================================================="
        echo "SHARED MEMORY INTEGRATION TEST REPORT"
        echo "==============================================================================="
        echo "Server: $host"
        echo "Generated: $(date)"
        echo ""
        
        echo "--- Summary ---"
        echo "Active SHM Segments: ${#active_ids[@]}"
        echo "SHM IDs in Logs: ${#log_ids[@]}"
        echo ""
        
        # Find non-active SHM (in logs but not active)
        echo "--- NON-ACTIVE SHM (in logs but not active) ---"
        echo "ShmID|LogFile|LastSeen|Owner|Permissions|Bytes"
        echo "-----|--------|--------|------|------------|------"
        
        for lid in "${log_ids[@]}"; do
            if [[ ! " $active_set " =~ " $lid " ]]; then
                # Try to get details from active map
                local details="${active_map[$lid]:-N/A|N/A|N/A|N/A}"
                echo "$lid|unknown|unknown|$details"
            fi
        done | sort -t'|' -k1 -n -u
        
        echo ""
        echo "--- ACTIVE SHM NOT IN LOGS ---"
        echo "ShmID|Owner|Permissions|Bytes|Processes"
        echo "-----|------|------------|------|---------"
        
        for aid in "${active_ids[@]}"; do
            if [[ ! " $log_set " =~ " $aid " ]]; then
                local details="${active_map[$aid]:-N/A|N/A|N/A|N/A}"
                echo "$aid|${details//|/ | }"
            fi
        done
        
        echo ""
        echo "--- MATCHING SHM (active and in logs) ---"
        echo "ShmID|Status"
        echo "-----|------"
        
        for lid in "${log_ids[@]}"; do
            if [[ " $active_set " =~ " $lid " ]]; then
                echo "$lid|OK"
            fi
        done | sort -n -u
        
        echo ""
        echo "==============================================================================="
        
    } > "$report_file"
    
    verbose "Analysis complete for $host -> $report_file"
}

#-------------------------------------------------------------------------------
# Main Execution
#-------------------------------------------------------------------------------
main() {
    echo "==============================================================================="
    echo "  SHARED MEMORY INTEGRATION TEST"
    echo "  Testing active SHM IDs vs Log Data across ${#SERVERS[@]} servers"
    echo "==============================================================================="
    echo ""
    
    local start_time
    start_time=$(date +%s)
    local hostname
    hostname=$(hostname)
    local reports_collected=0
    local -a failed_servers=()
    
    # Process each server
    for server in "${SERVERS[@]}"; do
        log_info "Processing server: $server"
        
        local active_file="${OUTPUT_DIR}/${server}_active_shm.txt"
        local log_file="${OUTPUT_DIR}/${server}_log_shm.txt"
        local report_file="${OUTPUT_DIR}/${server}_report.txt"
        
        # Check SSH access only for non-local hosts
        if ! is_local_host "$server"; then
            if ! check_ssh_access "$server" 2>/dev/null; then
                log_warning "Cannot SSH to $server, skipping..."
                failed_servers+=("$server")
                continue
            fi
        else
            verbose "Processing locally: $server"
        fi
        
        # Collect and analyze data
        if get_active_shm "$server" "$active_file" && \
           extract_shm_from_logs "$server" "$log_file"; then
            analyze_shm "$server" "$active_file" "$log_file" "$report_file"
            reports_collected=$(( reports_collected + 1 ))
            log_success "Completed: $server"
        else
            log_error "Failed to collect data from: $server"
            failed_servers+=("$server")
        fi
    done
    
    # Generate summary report
    local summary_file="${OUTPUT_DIR}/SUMMARY_$(date +%Y%m%d_%H%M%S).txt"
    {
        echo "==============================================================================="
        echo "INTEGRATION TEST SUMMARY"
        echo "==============================================================================="
        echo "Execution Time: $(date)"
        echo "Servers Configured: ${#SERVERS[@]}"
        echo "Reports Generated: $reports_collected"
        echo "Failed Servers: ${#failed_servers[@]}"
        
        if [[ ${#failed_servers[@]} -gt 0 ]]; then
            echo ""
            echo "Failed/Offline Servers:"
            for s in "${failed_servers[@]}"; do
                echo "  - $s"
            done
        fi
        
        echo ""
        echo "Individual Reports:"
        for f in "${OUTPUT_DIR}"/*_report.txt; do
            [[ -f "$f" ]] && printf '  %s (%s bytes)\n' "$f" "$(stat -c%s "$f")"
        done

        echo ""
        echo "Raw Data Files:"
        for f in "${OUTPUT_DIR}"/*_active_shm.txt "${OUTPUT_DIR}"/*_log_shm.txt; do
            [[ -f "$f" ]] && printf '  %s (%s bytes)\n' "$f" "$(stat -c%s "$f")"
        done
        
        echo ""
        echo "==============================================================================="
        
    } > "$summary_file"
    
    local end_time
    end_time=$(date +%s)
    local duration=$((end_time - start_time))
    
    echo ""
    log_success "Integration test completed in ${duration}s"
    log_info "Reports saved to: $OUTPUT_DIR"
    log_info "Summary: $summary_file"
    
    cat "$summary_file"
}

#-------------------------------------------------------------------------------
# Run
#-------------------------------------------------------------------------------
load_config
main "$@"
