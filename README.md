# SSH Shared Memory Integrity Validation

Compare active Shared Memory (SHM) IDs across multiple servers against log file references to detect orphaned or leaked memory segments.

## Overview

This tool performs integration testing across N servers to identify:

- **Active SHM segments** currently in memory
- **SHM IDs referenced in log files**
- **Discrepancies** between active and logged SHM

### Use Cases

- Detect orphaned shared memory segments
- Identify memory leaks from failed cleanups
- Verify proper SHM lifecycle management
- Audit shared memory usage across infrastructure

## Quick Start

```bash
# Run with mock test data (default)
./run_tests.sh

# Run with verbose output
./run_tests.sh -m -v

# Run against real servers
./run_tests.sh -r -v
```

## Project Structure

```
~/dev/shm/
├── ssh_integrity_validation.sh   # Main validation script
├── mock_test.sh                  # Mock test data generator
├── run_tests.sh                  # Wrapper script (recommended)
├── servers.conf                  # Server list configuration
├── logpattern.conf               # Log pattern configuration
├── .gitignore                    # Git ignore rules
├── README.md                     # This file
├── mock_test_data/               # Generated mock logs (gitignored)
│   ├── logs_localhost/
│   ├── logs_server1.local/
│   └── …
└── reports/                      # Generated reports (gitignored)
    ├── {server}_active_shm.txt
    ├── {server}_log_shm.txt
    ├── {server}_report.txt
    └── SUMMARY_*.txt
```

## Scripts

### run_tests.sh (Recommended)

Wrapper script that handles both mock and real server modes.

```bash
./run_tests.sh --help
```

| Option              | Description                       |
| ------------------- | --------------------------------- |
| `-m, --mock`        | Run with mock test data (default) |
| `-r, --real`        | Run against real servers          |
| `-v, --verbose`     | Enable verbose output             |
| `-c, --config FILE` | Server config file                |
| `-o, --output DIR`  | Output directory                  |

### ssh_integrity_validation.sh

Main script that compares active SHM vs log references.

```bash
./ssh_integrity_validation.sh [OPTIONS]
```

| Option               | Description                           |
| -------------------- | ------------------------------------- |
| `-c, --config FILE`  | Server config (default: servers.conf) |
| `-l, --logconf FILE` | Log config (default: logpattern.conf) |
| `-o, --output DIR`   | Output directory (default: ./reports) |
| `-v, --verbose`      | Enable verbose output                 |
| `-h, --help`         | Show help                             |

### mock_test.sh

Generates mock test data for development/testing without real servers.
Server list is read from `servers.conf` automatically.

```bash
./mock_test.sh            # Run mock tests
./mock_test.sh --clean    # Wipe previous results, then run
```

## Configuration

### servers.conf

List of servers to test (one per line):

```
localhost
server1.local
server2.local
server3.local
```

### logpattern.conf

Configure log directory and patterns:

```bash
# LOG_DIR includes the server name as a subdirectory.
# SERVER_NAME is set automatically by the validation script for each handled server.
LOG_DIR=/var/log/${SERVER_NAME}
LOG_PATTERNS="access\.log error\.log application\.log system\.log"
SHM_TIME_FRAME_HOURS=24
VALIDATION_INTERVAL=300
```

> **Note:** `${SERVER_NAME}` is resolved at runtime for each server being validated, so logs for `server1.local` will be read from `/var/log/server1.local`, and so on.

## Output

Reports are generated in the `reports/` directory:

| File                      | Description                     |
| ------------------------- | ------------------------------- |
| `{server}_active_shm.txt` | Active SHM segments from server |
| `{server}_log_shm.txt`    | SHM IDs extracted from logs     |
| `{server}_report.txt`     | Analysis report                 |

### Report Format

```text
--- Summary ---
Active SHM Segments: 5
SHM IDs in Logs: 4

--- NON-ACTIVE SHM (in logs but not active) ---
ShmID|LogFile|LastSeen|Owner|Permissions|Bytes
99999|logs_server1.local|2025-01-15 10:20:00|N/A|N/A|N/A

--- ACTIVE SHM NOT IN LOGS ---
ShmID|Owner|Permissions|Bytes|Processes
65540|redis|666|16384|pid:4444

--- MATCHING SHM (active and in logs) ---
ShmID|Status
65536|OK
65537|OK
65538|OK
```

## Test Scenarios

The mock tests cover:

1. **Active SHM with attached processes** - Normal operation
2. **Active SHM with NO attached processes** - Potential memory leak
3. **SHM in logs but NOT active** - Orphaned/cleaned up
4. **Active SHM not in logs** - Newly created, not yet logged
5. **Multiple servers** - Different configurations

## Requirements

- `bash` 4.0+
- `ssh` (for remote server access)
- `ipcs` (for shared memory queries)

## SSH Setup

For real server testing, ensure SSH key-based auth is configured:

```bash
# Test connectivity
ssh -o StrictHostKeyChecking=no -o ConnectTimeout=10 server1.local "echo ok"
```

## Exit Codes

| Code | Description           |
| ---- | --------------------- |
| 0    | Success               |
| 1    | Configuration error   |
| 2    | SSH connection failed |
| 3    | No matching SHM found |

## License

Internal use only.
