#!/bin/sh
set -eu
HERE=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
cd "$HERE"
exec python3 -I ventoy/usb-update/test-usb-update.py
