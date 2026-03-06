#!/bin/bash
# Wrapper script for running ssh_integrity_validation.sh

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Parse arguments
MODE="${1:-}"

case "$MODE" in
    -m|--mock)
        # Run mock tests only
        shift
        "$SCRIPT_DIR/mock_test.sh" "$@"
        ;;
    -h|--help)
        echo "Usage: $0 [MODE] [OPTIONS]"
        echo ""
        echo "Modes:"
        echo "  -m, --mock         Run with mock test data (default)"
        echo "  -r, --real         Run against real servers"
        echo "  -h, --help         Show this help"
        echo ""
        echo "Options:"
        echo "  -v, --verbose      Enable verbose output"
        echo "  -c, --config FILE  Server config file"
        echo "  -o, --output DIR   Output directory"
        echo ""
        echo "Examples:"
        echo "  $0                 # Run mock tests (default)"
        echo "  $0 -m -v           # Run mock tests with verbose"
        echo "  $0 -r -v           # Run against real servers"
        exit 0
        ;;
    -r|--real)
        # Run against real servers
        shift
        "$SCRIPT_DIR/ssh_integrity_validation.sh" "$@"
        ;;
    "")
        # Default: run mock tests
        "$SCRIPT_DIR/mock_test.sh"
        ;;
    *)
        # Pass through to main script
        "$SCRIPT_DIR/ssh_integrity_validation.sh" "$@"
        ;;
esac
