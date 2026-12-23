#!/usr/bin/env bash
# Test docker/modem-health.sh bez modemu a bez ústředny.
set -u
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=docker/modem-health.sh
. "$ROOT/docker/modem-health.sh"
fail=0
check() { # $1 popis, $2 očekávané, $3 skutečné
  if [[ "$2" == "$3" ]]; then echo "ok   $1"; else echo "FAIL $1: čekáno '$2', je '$3'"; fail=1; fi
}

# skutečný výstup z Pi 2026-11-16 (zkrácený): v síti, plný signál, bez hlasu i SMS
NOCAPS='-------------- Status -------------
  Device                  : quectel0
  State                   : Free
  Audio                   : /dev/ttyUSB4
  Data                    : /dev/ttyUSB2
  Voice                   : No
  SMS                     : No
  GSM Registration Status : Registered, home network
  RSSI                    : 30, -53 dBm
  Current device state    : Start
  Desired device state    : Start
  Calls/Channels          : 0
    Active                : 0'
modem_state_parse <<< "$NOCAPS"
check "rozbor: State" "Free" "$MS_STATE"
check "rozbor: Voice" "No" "$MS_VOICE"
check "rozbor: SMS" "No" "$MS_SMS"
check "rozbor: registrace" "Registered, home network" "$MS_REG"
check "rozbor: Current device state nepřepíše State" "Free" "$MS_STATE"
check "verdikt: v síti bez hlasu/SMS = nocaps" "nocaps" "$(modem_verdict)"
modem_busy && b=busy || b=idle
check "bez hovoru není busy" "idle" "$b"

modem_state_parse <<< "${NOCAPS//Voice                   : No/Voice                   : Yes}"
check "jen bez SMS = nocaps" "nocaps" "$(modem_verdict)"
OK="${NOCAPS//: No/: Yes}"
modem_state_parse <<< "$OK"
check "hlas i SMS = ok" "ok" "$(modem_verdict)"
modem_state_parse <<< "${OK//Calls\/Channels          : 0/Calls/Channels          : 1}"
modem_busy && b=busy || b=idle
check "probíhající hovor = busy" "busy" "$b"
modem_state_parse <<< "${NOCAPS//Registered, home network/Not registered, searching}"
check "nepřihlášený do sítě = wait (o schopnostech nesoudit)" "wait" "$(modem_verdict)"
modem_state_parse <<< "${NOCAPS//State                   : Free/State                   : Not connected}"
check "Not connected = dead" "dead" "$(modem_verdict)"
modem_state_parse <<< ""
check "prázdný výstup (ústředna neodpovídá) = dead" "dead" "$(modem_verdict)"

# modem_wait_ready: port zmizí, vrátí se, a připraven je až po několika dotazech
T="$(mktemp -d)"; DEV="$T/ttyUSB2"; ln -s /dev/null "$DEV"
CALLS="$T/calls"; : > "$CALLS"
at_cmd() { # podstrčená: připraveno až od 3. dotazu na CPIN
  echo x >> "$CALLS"
  case "$2" in
    'AT+CPIN?') [[ $(grep -c x "$CALLS") -ge 3 ]] && printf '+CPIN: READY\nOK\n' || printf 'ERROR\n' ;;
    *) printf 'OK\n' ;;
  esac
}
( sleep 1; rm -f "$DEV"; sleep 2; ln -s /dev/null "$DEV" ) &
MODEM_READY_STEP=1
start=$SECONDS
modem_wait_ready "$DEV" 20 && r=ready || r=timeout
wait
check "po resetu: zmizí, vrátí se, počká na READY" "ready" "$r"
[[ $((SECONDS - start)) -ge 3 ]] && w=ano || w=ne
check "nečekal jen na starý port (čekal na zmizení)" "ano" "$w"

at_cmd() { printf 'ERROR\n'; }
rm -f "$DEV"; ln -s /dev/null "$DEV"; ( sleep 1; rm -f "$DEV"; sleep 1; ln -s /dev/null "$DEV" ) &
modem_wait_ready "$DEV" 6 && r=ready || r=timeout
wait
check "modem se nepřipraví = vyprší strop" "timeout" "$r"
rm -rf "$T"

# sken messages.log v hlídce (entrypoint.sh): reset modemu jen po chybách,
# které rozbijí zvukový kanál; neúspěšná časná aktivace zvuku (CPCMREG=1) ne
audio_re="$(sed -n "s/^ *local audio_re='\(.*\)'$/\1/p" "$ROOT/docker/entrypoint.sh")"
check "hlídka: vzor chyb zvuku nalezen" "1" "$(printf '%s\n' "$audio_re" | grep -c .)"
audio_hit() { printf '[2026-11-17 10:00:00] ERROR[1][C-1] at_response.c: %s\n' "$1" | grep -qE "$audio_re" && echo reset || echo nic; }
check "hlídka: CHLD=2x Answer failed" "reset" "$(audio_hit '[quectel0][AT+CHLD=2x] ⍻ Answer failed for call idx:2')"
check "hlídka: CHLD=1x Error sending hangup" "reset" "$(audio_hit '[quectel0][AT+CHLD=1x] ⍻ Error sending hangup for call idx:1')"
check "hlídka: CPCMREG=0 Could not deactivate" "reset" "$(audio_hit '[quectel0][AT+CPCMREG=0] ⍻ Could not deactivate audio stream')"
check "hlídka: CPCMREG=1 Could not activate = bez resetu" "nic" "$(audio_hit '[quectel0][AT+CPCMREG=1] ⍻ Could not activate audio stream')"

# modem nepřebírá zvuk od uživatele — skutečné řádky z Pi 22.–23. 12. 2026
up() { printf '[Dec 23 10:57:29] NOTICE[446404][C-0000001e] src/channel.c: [quectel0] Uplink audio: %s frame(s) dropped in the last %s s, modem audio port busy\n' "$1" "$2"; }
check "uplink: rozbitý modem 248/5.0 s" "1" "$(up 248 5.0 | uplink_dead_count)"
check "uplink: rozbitý modem, konec hovoru 211/4.3 s" "1" "$(up 211 4.3 | uplink_dead_count)"
check "uplink: celý hovor (3 řádky, 2 rozhodné)" "2" "$( { up 243 5.0; up 252 5.0; up 100 2.0; } | uplink_dead_count)"
check "uplink: rozbitý modem 18. 12., 88 % (220/5.0 s)" "1" "$(up 220 5.0 | uplink_dead_count)"
check "uplink: hranice 80 % (200/5.0 s)" "1" "$(up 200 5.0 | uplink_dead_count)"
check "uplink: pod hranicí 79 % (197/5.0 s)" "0" "$(up 197 5.0 | uplink_dead_count)"
check "uplink: zdravý začátek hovoru 16/5.0 s" "0" "$(up 16 5.0 | uplink_dead_count)"
check "uplink: částečná ztráta 4. 12. (65 %) 163/5.0 s" "0" "$(up 163 5.0 | uplink_dead_count)"
check "uplink: dávka při zavěšení 57/0.2 s" "0" "$(up 57 0.2 | uplink_dead_count)"
check "uplink: krátké okno 100/2.0 s" "0" "$(up 100 2.0 | uplink_dead_count)"
check "uplink: jiné zařízení se nepočítá" "0" "$(up 248 5.0 | sed 's/quectel0/quectel1/' | uplink_dead_count)"
check "uplink: prázdný úsek" "0" "$(printf '' | uplink_dead_count)"
check "uplink: šum v logu (RSSI)" "0" "$(printf '[Dec 23 11:31:00] VERBOSE[624] src/at_response.c: [quectel0] RSSI: -55 dBm\n' | uplink_dead_count)"
check "uplink: česká locale nerozbije desetinnou tečku" "1" "$(up 248 5.0 | LC_ALL=cs_CZ.UTF-8 LC_NUMERIC=cs_CZ.UTF-8 uplink_dead_count 2>/dev/null)"

exit $fail
