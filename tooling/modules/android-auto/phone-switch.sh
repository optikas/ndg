#!/bin/sh
# MENU-HIDE: 1
# MENU-TITLE: Android Auto: switch phone
# MENU-DESC: Switches the wireless Android Auto session to the phone the card picked (newest /tmp/.ndg_tap/aa/AA_PHONE_* choice).
exec sh "$(dirname "$0")/phone.sh" switch-tap
