#!/bin/sh
# MENU-HIDE: 1
# MENU-TITLE: Android Auto: list paired phones
# MENU-DESC: Writes the paired-phone list (/tmp/.ndg_aa_phones) and the per-phone choice files the Android Auto page card reads.
exec sh "$(dirname "$0")/phone.sh" list
