#!/usr/bin/bashio
CONFIG_PATH=/data/options.json

MQTT_HOST="$(bashio::config 'mqtt_host')"
MQTT_PORT="$(bashio::config 'mqtt_port')"
MQTT_USERNAME="$(bashio::config 'mqtt_user')"
MQTT_PASSWORD="$(bashio::config 'mqtt_password')"
MQTT_TOPIC="$(bashio::config 'mqtt_topic')"
MQTT_RETAIN="$(bashio::config 'mqtt_retain')"
PROTOCOL="$(bashio::config 'protocol')"
UNITS="$(bashio::config 'units')"
DISCOVERY_PREFIX="$(bashio::config 'discovery_prefix')"
DISCOVERY_INTERVAL="$(bashio::config 'discovery_interval')"
WHITELIST_ENABLE="$(bashio::config 'whitelist_enable')"
WHITELIST="$(bashio::config 'whitelist')"
AUTO_DISCOVERY="$(bashio::config 'auto_discovery')"
DEBUG="$(bashio::config 'debug')"
EXPIRE_AFTER="$(bashio::config 'expire_after')"

# Exit immediately if a command exits with a non-zero status:
set -e

export LANG=C
PATH="/usr/local/bin:/usr/local/sbin:/usr/bin:/usr/sbin:/bin:/sbin"
export LD_LIBRARY_PATH=/usr/local/lib64

# Start the listener and enter an endless loop
bashio::log.blue "::::::::Starting RTL_433 with parameters::::::::"
bashio::log.info "MQTT Host =" $MQTT_HOST
bashio::log.info "MQTT port =" $MQTT_PORT
bashio::log.info "MQTT User =" $MQTT_USERNAME
bashio::log.info "MQTT Password =" $(echo $MQTT_PASSWORD | sha256sum | cut -f1 -d' ')
bashio::log.info "MQTT Topic =" $MQTT_TOPIC
bashio::log.info "MQTT Retain =" $MQTT_RETAIN
bashio::log.info "PROTOCOL =" $PROTOCOL
bashio::log.info "Whitelist Enabled =" $WHITELIST_ENABLE
bashio::log.info "Whitelist =" $WHITELIST
bashio::log.info "Expire After =" $EXPIRE_AFTER
bashio::log.info "UNITS =" $UNITS
bashio::log.info "DISCOVERY_PREFIX =" $DISCOVERY_PREFIX
bashio::log.info "DISCOVERY_INTERVAL =" $DISCOVERY_INTERVAL
bashio::log.info "AUTO_DISCOVERY =" $AUTO_DISCOVERY
bashio::log.info "DEBUG =" $DEBUG
bashio::log.blue "::::::::rtl_433 running output::::::::"

# The bridge reads rtl_433's events from MQTT, not from a pipe, so it runs
# beside rtl_433. rtl_433 is meant to run forever: if it exits, or librtlsdr
# reports the dongle gone (a USB reset leaves rtl_433 alive but looping on
# "cb transfer status: 5"), stop everything and exit non-zero so the
# Supervisor watchdog restarts the add-on and the dongle is reopened.
BRIDGE="${BRIDGE:-/scripts/rtl_433_mqtt_hass.py}"

# A stop from the Supervisor (SIGTERM) is a clean shutdown: stop rtl_433 and
# the bridge and exit 0. Bash only runs a trap between commands, so every
# long-running step below runs in the background behind "wait", which a
# trapped signal interrupts.
shutdown() {
    trap - TERM INT
    bashio::log.info "Stop requested; shutting down rtl_433 and the bridge"
    pkill -x rtl_433 2>/dev/null
    for pid in $BRIDGE_PID $PIPE_PID $SLEEP_PID; do kill "$pid" 2>/dev/null; done
    wait
    exit 0
}
# bashio runs scripts with errexit and nounset: set every PID the handler
# reads, and let a failed kill or wait fall through instead of exiting 1.
BRIDGE_PID="" PIPE_PID="" SLEEP_PID=""
set +e
trap shutdown TERM INT

"$BRIDGE" &
BRIDGE_PID=$!

rtl_433  $PROTOCOL -C $UNITS  -F mqtt://$MQTT_HOST:$MQTT_PORT,user=$MQTT_USERNAME,pass=$MQTT_PASSWORD,retain=$MQTT_RETAIN,events=$MQTT_TOPIC/events,states=$MQTT_TOPIC/states,devices=$MQTT_TOPIC[/model][/id][/channel:A]  -M time:tz:local -M protocol -M level -F log 2>&1 |
while IFS= read -r line; do
    printf '%s\n' "$line"
    case "$line" in
        *"cb transfer status: 5"*|*"No supported devices found"*|*"usb_claim_interface error"*)
            bashio::log.error "SDR lost: ${line}"
            pkill -x rtl_433
            break
            ;;
    esac
done &
PIPE_PID=$!
wait "$PIPE_PID"

# Wait before exiting: the Supervisor watchdog gives up after a burst of fast
# failures, and a dongle that is still re-enumerating needs time to settle.
RESTART_DELAY="${RESTART_DELAY:-30}"
bashio::log.error "rtl_433 stopped; exiting in ${RESTART_DELAY}s so the Supervisor watchdog restarts the add-on"
kill "$BRIDGE_PID" 2>/dev/null
sleep "$RESTART_DELAY" &
SLEEP_PID=$!
wait "$SLEEP_PID"
exit 1
