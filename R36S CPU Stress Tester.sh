#!/bin/bash

# --- Initial Setup ---
if [ "$(id -u)" -ne 0 ]; then
    exec sudo -- "$0" "$@"
fi

SCRIPT_PATH=$(readlink -f "$0")
SCRIPT_NAME=$(basename "$SCRIPT_PATH")
CURR_TTY="/dev/tty1"
REAL_USER=${SUDO_USER:-$USER}

# Redirect output to the local handheld screen
exec > $CURR_TTY 2>&1
printf "\033c" > "$CURR_TTY"
export TERM=linux
export XDG_RUNTIME_DIR="/run/user/$(id -u)"

# Controller Setup
pkill -9 -f gptokeyb || true
if [ -f "/opt/inttools/gptokeyb" ]; then
    [[ -e /dev/uinput ]] && chmod 666 /dev/uinput 2>/dev/null || true
    export SDL_GAMECONTROLLERCONFIG_FILE="/opt/inttools/gamecontrollerdb.txt"
    /opt/inttools/gptokeyb -1 "$SCRIPT_NAME" -c "/opt/inttools/keys.gptk" >/dev/null 2>&1 &
fi

# --- Cleanup & Exit Handling ---
ExitScript() {
    # Stop all background stress tasks
    pkill -P $$ 2>/dev/null
    
    # Restore controller and reset terminal
    pkill -f "gptokeyb -1 $SCRIPT_NAME" || true
    printf "\033c\e[?25h" > "$CURR_TTY"
    exit 0
}
trap ExitScript EXIT SIGINT SIGTERM
printf "\e[?25l" > "$CURR_TTY"

# --- Globals for Summary Tracking & Settings ---
MAX_TEMP=0
MAX_CLOCK=0
WRITE_LOGS=0  # Disabled by Default

# --- Live Test Execution Loop ---
RunStressTest() {
    local STRESS_CORES=$1
    local START_TIME=$(date +%s)
    local CORES=$(nproc)
    
    MAX_TEMP=0
    MAX_CLOCK=0

    dialog --infobox "Starting stress test on $STRESS_CORES core(s)...\nPress START + SELECT to Quit!" 5 50
    sleep 1.5

    # --- Setup Log Filename if enabled ---
    local LOG_FILE="/dev/null"
    if [ "$WRITE_LOGS" -eq 1 ]; then
        local TIMESTAMP=$(date +"%Y-%m-%d_%H-%M-%S")
        local LOG_DIR="$(dirname "$SCRIPT_PATH")/stress_logs"
        mkdir -p "$LOG_DIR"
        
        local BASE_NAME="stress test $TIMESTAMP"
        LOG_FILE="$LOG_DIR/$BASE_NAME.txt"
        
        if [ -f "$LOG_FILE" ]; then
            local COUNTER=1
            while [ -f "$LOG_DIR/$BASE_NAME ($COUNTER).txt" ]; do
                ((COUNTER++))
            done
            LOG_FILE="$LOG_DIR/$BASE_NAME ($COUNTER).txt"
        fi
    fi

    # --- Start CPU stress ---
    for i in $(seq 1 "$STRESS_CORES"); do
        yes > /dev/null &
    done

    declare -a PREV_TOTAL
    declare -a PREV_IDLE

    # --- Initialize CPU stats ---
    for ((i=0; i<CORES; i++)); do
        CPU=($(grep "cpu$i " /proc/stat))
        IDLE=${CPU[4]}
        TOTAL=0
        for VALUE in "${CPU[@]:1}"; do
            TOTAL=$((TOTAL + VALUE))
        done
        PREV_TOTAL[$i]=$TOTAL
        PREV_IDLE[$i]=$IDLE
    done

    # --- Live Screen & Logging Display ---
    while true; do
        printf "\033c" > "$CURR_TTY"

        # Constructing the output block into a variable
        OUTPUT=$(
            echo "========================================"
            echo "       CPU Stress Test by SjslTech      "
            echo "========================================"
            if [ "$WRITE_LOGS" -eq 1 ]; then
                echo "Log File: $(basename "$LOG_FILE")"
            else
                echo "Logging Disabled!"
            fi
            echo ""

            # --- Runtime ---
            NOW=$(date +%s)
            ELAPSED=$((NOW - START_TIME))
            HOURS=$((ELAPSED / 3600))
            MINS=$(((ELAPSED % 3600) / 60))
            SECS=$((ELAPSED % 60))
            printf "Runtime     : %02d:%02d:%02d\n" $HOURS $MINS $SECS

            # --- Temp ---
            TEMP_RAW=$(cat /sys/class/thermal/thermal_zone0/temp 2>/dev/null)
            if [ -n "$TEMP_RAW" ]; then
                TEMP_C=$((TEMP_RAW / 1000))
            else
                TEMP_C="N/A"
            fi

            if [[ "$TEMP_C" =~ ^[0-9]+$ ]]; then
                (( TEMP_C > MAX_TEMP )) && MAX_TEMP=$TEMP_C
            fi
            echo "CPU Temp    : ${TEMP_C}°C"

            # --- Governor ---
            GOV=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor 2>/dev/null)
            echo "Governor    : ${GOV:-unknown}"

            # --- Load Average ---
            LOAD=$(cat /proc/loadavg | awk '{print $1 " " $2 " " $3}')
            echo "Load Avg    : $LOAD"

            # --- RAM ---
            RAM_USED=$(free -m | awk '/Mem:/ {print $3}')
            RAM_TOTAL=$(free -m | awk '/Mem:/ {print $2}')
            echo "RAM Usage   : ${RAM_USED}MB / ${RAM_TOTAL}MB"
            echo "Active Load : ${STRESS_CORES} Core(s)"
            echo ""
            echo "--------------- CPU CORES ---------------"

            THROTTLING="NO"

            # --- Per-core stats ---
            for ((i=0; i<CORES; i++)); do
                CPU=($(grep "cpu$i " /proc/stat))
                IDLE=${CPU[4]}
                TOTAL=0
                for VALUE in "${CPU[@]:1}"; do
                    TOTAL=$((TOTAL + VALUE))
                done

                DIFF_IDLE=$((IDLE - PREV_IDLE[$i]))
                DIFF_TOTAL=$((TOTAL - PREV_TOTAL[$i]))
                [ "$DIFF_TOTAL" -eq 0 ] && DIFF_TOTAL=1

                DIFF_USAGE=$((100 * (DIFF_TOTAL - DIFF_IDLE) / DIFF_TOTAL))
                PREV_TOTAL[$i]=$TOTAL
                PREV_IDLE[$i]=$IDLE

                # --- Frequency ---
                FREQ_RAW=$(cat /sys/devices/system/cpu/cpu$i/cpufreq/scaling_cur_freq 2>/dev/null)
                if [ -n "$FREQ_RAW" ]; then
                    FREQ_MHZ=$((FREQ_RAW / 1000))
                else
                    FREQ_MHZ="N/A"
                fi

                if [[ "$FREQ_MHZ" =~ ^[0-9]+$ ]]; then
                    (( FREQ_MHZ > MAX_CLOCK )) && MAX_CLOCK=$FREQ_MHZ
                fi

                # --- Detect throttling ---
                MAX_FREQ_RAW=$(cat /sys/devices/system/cpu/cpu$i/cpufreq/cpuinfo_max_freq 2>/dev/null)
                if [ -n "$MAX_FREQ_RAW" ] && [ -n "$FREQ_RAW" ]; then
                    MAX_FREQ_MHZ=$((MAX_FREQ_RAW / 1000))
                    if (( FREQ_MHZ < (MAX_FREQ_MHZ - 100) )); then
                        THROTTLING="YES"
                    fi
                fi

                printf "CPU%d  Usage: %3d%%   Clock: %4s MHz\n" "$i" "$DIFF_USAGE" "$FREQ_MHZ"
            done

            echo ""
            echo "Thermal Throttling: $THROTTLING"
            echo "----------------------------------------"
            echo "Press START + SELECT to Quit!"
        )

        # Print layout to terminal
        echo "$OUTPUT"
        
        # Append to log file only if logging is enabled
        if [ "$WRITE_LOGS" -eq 1 ]; then
            echo -e "$OUTPUT\n\n" >> "$LOG_FILE"
        fi

        sleep 1
    done
}

# --- Main Menu Loop ---
while true; do
    # Configure colors and labels based on state
    if [ "$WRITE_LOGS" -eq 1 ]; then
        STATUS_HEADER="Logging Status: \Z2ENABLED\Zn"
        TOGGLE_ACTION="Disable Logging"
    else
        STATUS_HEADER="Logging Status: \Z1DISABLED\Zn"
        TOGGLE_ACTION="Enable Logging"
    fi

    MAIN_CHOICE=$(dialog --colors --backtitle "R36S CPU Stress Test by SjslTech" --title " CPU STRESS TEST " \
        --menu "$STATUS_HEADER\n\nSelect an option:" 16 55 6 \
        1 "Stress 1 Core" \
        2 "Stress 2 Cores" \
        3 "Stress 3 Cores" \
        4 "Stress 4 Cores (Max)" \
        5 "$TOGGLE_ACTION" \
        6 "Exit Tool" --output-fd 1)

    case "$MAIN_CHOICE" in
        1) RunStressTest 1 ;;
        2) RunStressTest 2 ;;
        3) RunStressTest 3 ;;
        4) RunStressTest 4 ;;
        5) 
            if [ "$WRITE_LOGS" -eq 1 ]; then
                WRITE_LOGS=0
            else
                WRITE_LOGS=1
            fi
            ;;
        6|*) ExitScript ;;
    esac
done
