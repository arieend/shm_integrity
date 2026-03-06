#!/bin/bash
#
#===============================================================================
# Integration Testing Script for Shared Memory IDs Across N Servers
# 
# Purpose: Compare active Shared Memory IDs across servers with entries in 
#          corresponding log files and generate detailed reports.
#
# Usage: ./shm_integration_test.sh [OPTIONS]
#   -c, --config FILE      Server config file (default: servers.conf)
#   -l, --logconf FILE    Log pattern config file (default: logpattern.conf)
#   -o, --output DIR      Output directory for reports (default: ./reports)
#   -v, --verbose         Enable verbose output
#   -h, --help            Show this help message
#
# Author: Integration Test Suite
# Version: 1.0.0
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
NC='\033[0m' # No Color

#-------------------------------------------------------------------------------
# Helper Functions
#-------------------------------------------------------------------------------
log_info() { echo -e "${BLUE}[INFO]${NC} $1"; }
log_success() { echo -e "${GREEN}[SUCCESS]${NC} $1"; }
log_warning() { echo -e "${YELLOW}[WARNING]${NC} $1"; }
log_error() { echo -e "${RED}[ERROR]${NC} $1"; }

verbose() { [[ $VERBOSE -eq 1 ]] && log_info "$1" || true; }

show_help() {
    head -30 "$0" | tail -20
    exit 0
}

# Parse command line arguments
while [[ $# -gt 0 ]]; do
    case $1 in
        -c|--config) CONFIG_FILE="$2"; shift 2;;
        -l|--logconf) LOG_CONF_FILE="$2"; shift 2;;
        -o|--output) OUTPUT_DIR="$2"; shift 2;;
        -v|--verbose) VERBOSE=1; shift;;
        -h|--help) show_help;;
        *) log_error "Unknown option: $1"; exit 1;;
    esac
done

# Create output directory
mkdir -p "$OUTPUT_DIR"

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
        source "$LOG_CONF_FILE"
    else
        log_warning "Log config not found, using defaults"
        LOG_DIR="/var/log"
        LOG_PATTERNS="access\.log error\.log application\.log"
        SHM_TIME_FRAME_HOURS=24
    fi
    
    verbose "Log directory: $LOG_DIR"
    verbose "Log patterns: $LOG_PATTERNS"
    verbose "SHM time frame: $SHM_TIME_FRAME_HOURS hours"
}

#-------------------------------------------------------------------------------
# SSH Connection Check
#-------------------------------------------------------------------------------
check_ssh_access() {
    local host="$1"
    
    # Skip if localhost
    if [[ "$host" == "localhost" || "$host" == "127.0.0.1" || "$host" == "$(hostname)" ]]; then
        verbose "Skipping SSH for localhost: $host"
        return 1  # Don't SSH to self
    fi
    
    ssh $SSH_OPTIONS "$host" "echo ok" >/dev/null 2>&1
    return $?
}

#-------------------------------------------------------------------------------
# Get Active Shared Memory IDs from a Server
#-------------------------------------------------------------------------------
get_active_shm() {
    local host="$1"
    local output_file="$2"
    
    local ssh_cmd=""
    if [[ "$host" == "localhost" || "$host" == "127.0.0.1" || "$host" == "$(hostname)" ]]; then
        ssh_cmd="bash -c"  # Run locally
    else
        ssh_cmd="ssh $SSH_OPTIONS $host"
    fi
    
    $ssh_cmd '
        # Get current timestamp for reference
        CURRENT_TIME=$(date +%s)
        TIME_FRAME_HOURS='${SHM_TIME_FRAME_HOURS:-24}'
        TIME_FRAME_SECS=$((TIME_FRAME_HOURS * 3600))
        
        echo "# Active Shared Memory Report - Generated: $(date)"
        echo "# Host: $(hostname)"
        echo "# Time frame: Last ${TIME_FRAME_HOURS} hours"
        echo ""
        
        # Method 1: Use ipcs -m to get all shared memory segments
        # Format: key, shmid, owner, perms, bytes, nattch, status
        ipcs -m | tail -n +4 | while read -r line; do
            shmid=$(echo "$line" | awk "{print \$2}")
            owner=$(echo "$line" | awk "{print \$3}")
            perms=$(echo "$line" | awk "{print \$4}")
            bytes=$(echo "$line" | awk "{print \$5}")
            nattch=$(echo "$line" | awk "{print \$6}")
            status=$(echo "$line" | awk "{print \$7}")
            
            # Get attached processes
            processes=$(ipcs -m -i "$shmid" 2>/dev/null | grep "pid" | awk "{print \$4}" | tr "\n" "," | sed "s/,$//")
            
            # Check if active (has attached processes or recently created)
            if [[ -n "$processes" ]]; then
                echo "SHM|$shmid|$owner|$perms|$bytes|$nattch|ACTIVE|$processes"
            fi
        done
        
        # Method 2: Check /dev/shm for tmpfs mounts (actual filesystem usage)
        if [[ -d /dev/shm ]]; then
            echo ""
            echo "# Filesystem-based SHM usage in /dev/shm:"
            du -sh /dev/shm 2>/dev/null || true
            ls -la /dev/shm/ 2>/dev/null | grep -v "^total" | awk "{print \"FS_SHM|\"\$9\"|\"\$3\"|\"\$4\"|\"\$5\"}" || true
        fi
        
        # Method 3: Check for recently created shared memory via kernel messages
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
    
    local ssh_cmd=""
    if [[ "$host" == "localhost" || "$host" == "127.0.0.1" || "$host" == "$(hostname)" ]]; then
        ssh_cmd="bash -c"
    else
        ssh_cmd="ssh $SSH_OPTIONS $host"
    fi
    
    local patterns_array=($LOG_PATTERNS)
    local pattern_regex=""
    for p in "${patterns_array[@]}"; do
        [[ -n "$pattern_regex" ]] && pattern_regex+=" -o "
        pattern_regex+="-name \"*$p*\""
    done
    
    $ssh_cmd '
        LOG_DIR="'${LOG_DIR}'"
        
        echo "# Log SHM IDs Report - Generated: $(date)"
        echo "# Host: $(hostname)"
        echo "# Log directory: $LOG_DIR"
        echo ""
        
        # Find and search log files
        find "$LOG_DIR" -type f \( '"$pattern_regex"' \) 2>/dev/null | head -50 | while read -r logfile; do
            filename=$(basename "$logfile")
            
            # Look for SHM ID patterns in logs
            # Patterns: shmid=XXX, shm_id=XXX, [SHM:XXX], etc.
            grep -h -i -E "shm(id)?[=_:]([0-9]+)|\[shm:([0-9]+)\]|shared.*mem.*(id)?[=_:]?([0-9]+)" \
                "$logfile" 2>/dev/null | head -100 | while read -r line; do
                
                # Extract numeric SHM IDs
                echo "$line" | grep -oE "[0-9]{4,}" | while read -r shmid; do
                    # Get timestamp from log line (try multiple formats)
                    timestamp=$(echo "$line" | grep -oE "[0-9]{4}-[0-9]{2}-[0-9]{2}[T ][0-9]{2}:[0-9]{2}:[0-9]{2}" | head -1)
                    [[ -z "$timestamp" ]] && timestamp=$(date +"%Y-%m-%d %H:%M:%S")
                    
                    echo "LOG|$shmid|$filename|$timestamp|$line"
                done
            done
        done | sort -t'|' -k2 -n -u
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
    
    {
        echo "==============================================================================="
        echo "SHARED MEMORY INTEGRATION TEST REPORT"
        echo "==============================================================================="
        echo "Server: $host"
        echo "Generated: $(date)"
        echo ""
        
        # Get active SHM IDs
        local active_ids=$(grep "^SHM|" "$active_shm_file" 2>/dev/null | cut -d'|' -f2 | sort -n)
        local active_count=$(echo "$active_ids" | grep -c "[0-9]" || echo 0)
        
        # Get log SHM IDs
        local log_ids=$(grep "^LOG|" "$log_shm_file" 2>/dev/null | cut -d'|' -f2 | sort -n)
        local log_count=$(echo "$log_ids" | grep -c "[0-9]" || echo 0)
        
        echo "--- Summary ---"
        echo "Active SHM Segments: $active_count"
        echo "SHM IDs in Logs: $log_count"
        echo ""
        
        # Find SHM IDs in logs but NOT active (potential issues)
        echo "--- NON-ACTIVE SHM (in logs but not active) ---"
        echo "ShmID|LogFile|LastSeen|Owner|Permissions|Bytes"
        echo "-----|--------|--------|------|------------|------"
        
        while IFS='|' read -r _ shmid filename timestamp _; do
            if ! echo "$active_ids" | grep -q "^${shmid}$"; then
                # Get details from active file if exists
                details=$(grep "^SHM|$shmid|" "$active_shm_file" 2>/dev/null || echo "")
                owner=$(echo "$details" | cut -d'|' -f3 || echo "N/A")
                perms=$(echo "$details" | cut -d'|' -f4 || echo "N/A")
                bytes=$(echo "$details" | cut -d'|' -f5 || echo "N/A")
                
                echo "$shmid|$filename|$timestamp|$owner|$perms|$bytes"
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
    
    local start_time=$(date +%s)
    local hostname=$(hostname)
    local reports_collected=0
    local failed_servers=()
    
    # Process each server
    for server in "${SERVERS[@]}"; do
        log_info "Processing server: $server"
        
        # Skip if this is the local host
        if [[ "$server" == "localhost" || "$server" == "127.0.0.1" || "$server" == "$hostname" ]]; then
            log_info "Skipping self: $server (running locally)"
            
            # Still run local analysis
            local active_file="${OUTPUT_DIR}/${server}_active_shm.txt"
            local log_file="${OUTPUT_DIR}/${server}_log_shm.txt"
            local report_file="${OUTPUT_DIR}/${server}_report.txt"
            
            get_active_shm "localhost" "$active_file"
            extract_shm_from_logs "localhost" "$log_file"
            analyze_shm "$server" "$active_file" "$log_file" "$report_file"
            
            ((reports_collected++))
            continue
        fi
        
        # Check SSH access
        if ! check_ssh_access "$server"; then
            log_warning "Cannot SSH to $server, will skip..."
            failed_servers+=("$server")
            continue
        fi
        
        # Collect data from remote server
        local active_file="${OUTPUT_DIR}/${server}_active_shm.txt"
        local log_file="${OUTPUT_DIR}/${server}_log_shm.txt"
        local report_file="${OUTPUT_DIR}/${server}_report.txt"
        
        if get_active_shm "$server" "$active_file"; then
            if extract_shm_from_logs "$server" "$log_file"; then
                analyze_shm "$server" "$active_file" "$log_file" "$report_file"
                ((reports_collected++))
                log_success "Completed: $server"
            else
                log_error "Failed to extract logs from: $server"
                failed_servers+=("$server")
            fi
        else
            log_error "Failed to collect SHM from: $server"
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
        ls -la "${OUTPUT_DIR}"/*_report.txt 2>/dev/null | awk '{print "  " $9 " (" $5 " bytes)"}'
        
        echo ""
        echo "Raw Data Files:"
        ls -la "${OUTPUT_DIR}"/*_{active_shm,log_shm}.txt 2>/dev/null | awk '{print "  " $9 " (" $5 " bytes)"}'
        
        echo ""
        echo "==============================================================================="
        
    } > "$summary_file"
    
    local end_time=$(date +%s)
    local duration=$((end_time - start_time))
    
    echo ""
    log_success "Integration test completed in ${duration}s"
    log_info "Reports saved to: $OUTPUT_DIR"
    log_info "Summary: $summary_file"
    
    # Display summary
    cat "$summary_file"
}

#-------------------------------------------------------------------------------
# Run
#-------------------------------------------------------------------------------
load_config
main "$@"
