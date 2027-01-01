#!/bin/sh
exec python3 "$(dirname "$0")/smoke-test.py" "$@"
