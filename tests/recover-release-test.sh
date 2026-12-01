#!/bin/sh
# platform: host-agnostic
set -eu
python3 "$(dirname "$0")/recover-release-test.py"
