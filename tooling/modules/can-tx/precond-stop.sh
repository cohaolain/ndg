#!/bin/sh
# MENU-HIDE: 1   (driven from the NDG hub pages; still runnable by hand)
# MENU-TITLE: Inster preconditioning: STOP (vendor cancel)
# MENU-DESC: Stops a running START and TRANSMITS the vendor cancel: 0x227 status 0 / connector 0 + 0x558 invalid. Parked only.
. "$(dirname "$0")/../aa-cluster-tbt/_cantx.sh"; stage
kill_hold
CS precond-stop; note "54: precond-stop rc=$?"
