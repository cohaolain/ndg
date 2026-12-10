#!/bin/bash
# Build BOTH archives (every build in builds.conf): tooling/builds/out/<zip>-<ver>.zip, each ready to unzip onto an EMPTY
# FAT32 USB stick. No mounting, no sudo, no car. Fails (exit 1) if any check fails (syntax, md5, module traces, personal
# data). The two newest zips of each build are kept.   Usage: bash tooling/builds/build.sh [OUTDIR]
exec python3 "$(cd "$(dirname "$0")" && pwd)/ndgbuild.py" zips "$@"
