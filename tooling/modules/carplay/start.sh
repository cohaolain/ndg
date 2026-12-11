#!/bin/sh
# MENU-TITLE: Wireless CarPlay
# MENU-DESC: Starts the iAP2 worker and shares the RAM-only projection hotspot with Android Auto. Experimental: phone pairing and CarPlay start need an on-car run.
exec sh "$(dirname "$0")/worker.sh" "$@"
