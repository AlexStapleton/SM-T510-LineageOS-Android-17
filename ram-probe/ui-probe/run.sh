#!/system/bin/sh

log_message() {
    /system/bin/log -t SMT510_UI_TEST "$*"
}

if [ "$1" = composer ]; then
    log_message "composer log started"
    timeout 150 logcat -b main -b system -v brief '*:W' 2>&1 |
        while IFS= read -r line; do
            case "$line" in
                *SMT510_UI_TEST*|*'trackPendingFrame: Invalid present fence'*) continue ;;
                *T510DRM*|*hwcomposer*|*HwcLoader*|*HwcHal*|*HWC2OnFb*|*graphics.composer@*|*'present fence'*|*'cannot locate symbol'*|*'logcat:'*)
                    log_message "$line"
                    ;;
            esac
        done
    exit 0
fi

report_state() {
    log_message "$1 window focus"
    dumpsys -t 4 window |
        grep -E 'mCurrentFocus=|mFocusedApp=' | head -8 |
        while IFS= read -r line; do log_message "$line"; done
    dumpsys -t 4 activity activities |
        grep -Ei 'topResumedActivity|mResumedActivity' | head -5 |
        while IFS= read -r line; do log_message "$line"; done
    log_message "$1 Android display layers"
    dumpsys -t 5 SurfaceFlinger --list |
        grep -Ei 'smt510|setupwizard|launcher|statusbar|bootanim|wallpaper|activityrecord' |
        head -24 | while IFS= read -r line; do log_message "$line"; done
}

watch_anr() {
    previous_state=
    seen_traces=' '
    captured=0
    attempt=0
    while [ "$attempt" -lt 10 ]; do
        state="CE=$(getprop sys.user.0.ce_available) user0=$(timeout 3 am get-started-user-state 0 2>&1)"
        if [ "$state" != "$previous_state" ]; then
            /system/bin/log -t SMT510_UI_ANR "$state"
            previous_state=$state
        fi
        for trace in $(ls -1t /data/anr/anr_* 2>/dev/null | head -6); do
            case "$seen_traces" in *" $trace "*) continue ;; esac
            [ "$captured" -lt 2 ] || break
            excerpts=$(awk '
                FNR == 1 { ++pass }
                /^Subject:/ { subject=$0 }
                /^----- (pid|end) / { process=""; target=""; left=0 }
                /^Cmd line: (system_server|com[.]android[.]settings)[[:space:]]*$/ { process=$3; next }
                pass == 1 && process == "system_server" && /ActivityManagerService.*held by thread [0-9]+/ {
                    owner[$NF]=1
                }
                pass == 2 && process && /^"/ {
                    target=""
                    if (match($0, / tid=[0-9]+/)) {
                        tid=substr($0, RSTART+5, RLENGTH-5)
                        if (process == "system_server" && (tid in owner)) target="owner"
                    }
                    if (!target && /^"main"/) target=process
                    if (!target && process == "system_server" && /^"(android[.]display|ActivityManager)"/) target="waiter"
                    if (target) { left=12; frames[target]=frames[target] "Cmd line: " process "\n" $0 "\n" }
                    next
                }
                pass == 2 && target && left > 0 && /^  (native:|at |-|[|] (sysTid|state)=)/ {
                    frames[target]=frames[target] $0 "\n"
                    --left
                }
                END {
                    if (frames["owner"] || frames["com.android.settings"] || frames["system_server"] || frames["waiter"])
                        printf "%s\n%s%s%s%s", subject, frames["owner"], frames["com.android.settings"], frames["system_server"], frames["waiter"]
                }
            ' "$trace" "$trace" 2>/dev/null | head -42)
            [ -n "$excerpts" ] || continue
            /system/bin/log -t SMT510_UI_ANR "System Server or Settings excerpt from ${trace##*/}"
            printf '%s\n' "$excerpts" | while IFS= read -r line; do
                /system/bin/log -t SMT510_UI_ANR "$line"
            done
            seen_traces="$seen_traces$trace "
            captured=$((captured + 1))
            break
        done
        attempt=$((attempt + 1))
        sleep 4
    done
    if [ "$captured" -eq 0 ]; then
        /system/bin/log -t SMT510_UI_ANR "No readable System Server or Settings stack in /data/anr"
        dumpsys -t 4 activity lastanr 2>&1 | head -16 | while IFS= read -r line; do
            /system/bin/log -t SMT510_UI_ANR "$line"
        done
    fi
}

uptime_seconds() {
    read -r uptime_value idle_value < /proc/uptime || return 1
    printf '%s\n' "${uptime_value%%.*}"
}

health_message() {
    /system/bin/log -t SMT510_HEALTH "$*"
}

report_storage_and_gauge() {
    health_message "data KiB $(df -k /data 2>&1 | tail -1)"
    health_message "power supplies $(ls /sys/class/power_supply 2>&1 | head -8)"
    for field in type capacity voltage_now current_now present status; do
        health_message "battery $field $(cat /sys/class/power_supply/battery/$field 2>&1)"
    done
    health_message "battery path $(readlink -f /sys/class/power_supply/battery) $(ls -Z /sys/class/power_supply/battery/capacity 2>&1)"
    health_message "fuse $(ls -l /dev/fuse 2>&1) volumes $(timeout 3 sm list-volumes emulated 2>&1)"
    health_message "emulated $(df -k /storage/emulated/0 2>&1 | tail -1)"
    if [ "$count" = 12 ] && grep -q ' /storage/emulated fuse ' /proc/mounts; then
        file=/storage/emulated/0/Download/T510-guarded-test.txt
        if (set -C; echo 'Temporary RAM storage test' > "$file") && grep -qx 'Temporary RAM storage test' "$file"; then
            health_message "RAM Downloads write/read PASS"
        else
            health_message "RAM Downloads write/read unavailable"
        fi
    fi
    timeout 3 dumpsys battery 2>&1 | grep -Ei 'level:|present:|status:|voltage:|USB powered:|denied|not found' |
        head -7 | while IFS= read -r line; do health_message "android $line"; done
}

watch_health() {
    first_check=$(uptime_seconds) || return 1
    previous=
    while :; do
        state=$(timeout 4 am get-started-user-state 0 2>&1)
        now=$(uptime_seconds) || return 1
        if [ "$state" != "$previous" ]; then
            health_message "awaiting unlock uptime=$now user0=$state lmkd=$(getprop init.svc.lmkd)"
            previous=$state
        fi
        [ "$state" = RUNNING_UNLOCKED ] && break
        if [ "$((now - first_check))" -ge 120 ]; then
            health_message "result=FAIL reason=user0_unlock_timeout uptime=$now"
            return 23
        fi
        sleep 2
    done

    start=$now
    initial_pid=
    failures=0
    count=0
    while :; do
        server_pid=$(timeout 5 dumpsys --pid activity 2>/dev/null)
        state=$(timeout 4 am get-started-user-state 0 2>&1)
        lmkd_state=$(getprop init.svc.lmkd)
        now=$(uptime_seconds) || return 1
        elapsed=$((now - start))
        count=$((count + 1))
        case "$server_pid" in
            ''|*[!0-9]*) server_pid=unavailable ;;
        esac
        if [ "$server_pid" != unavailable ] && [ -z "$initial_pid" ]; then
            initial_pid=$server_pid
        fi
        if [ "$server_pid" = unavailable ] || [ "$server_pid" != "$initial_pid" ] ||
           [ "$state" != RUNNING_UNLOCKED ] || [ "$lmkd_state" != running ]; then
            failures=$((failures + 1))
        fi
        health_message "sample=$count uptime=$now after_unlock=${elapsed}s activity_pid=$server_pid initial_pid=${initial_pid:-unavailable} lmkd=${lmkd_state:-unavailable} user0=$state"
        if [ "$count" -eq 1 ] || [ "$count" -eq 12 ]; then
            report_storage_and_gauge
        fi
        [ "$elapsed" -ge 600 ] && break
        sleep 15
    done
    if [ "$failures" -ne 0 ]; then
        health_message "result=FAIL elapsed=${elapsed}s activity_pid=${initial_pid:-unavailable} bad_samples=$failures samples=$count"
        return 24
    fi
    health_message "result=PASS elapsed=${elapsed}s activity_pid=$initial_pid samples=$count"
}

export PATH=/system/bin
if [ "$1" = health ]; then
    watch_health
    exit
fi
if [ "$1" = watch ]; then
    watch_anr
    exit
fi
if [ "$1" = wait-unlocked ]; then
    attempt=0
    while [ "$attempt" -lt 36 ]; do
        state=$(timeout 2 am get-started-user-state 0 2>&1)
        [ "$state" = RUNNING_UNLOCKED ] && break
        attempt=$((attempt + 1))
        sleep 1
    done
    log_message "user 0 before launch: $state"
    [ "$state" = RUNNING_UNLOCKED ] || exit 22
fi
log_message "started user 0: $(timeout 4 am get-started-user-state 0 2>&1)"
log_message "resolved HOME: $(timeout 4 cmd package resolve-activity --brief --user 0 -a android.intent.action.MAIN -c android.intent.category.HOME 2>&1)"
report_state baseline
apk=/vendor/lost+found/ui-probe.apk
size=$(wc -c < "$apk") || exit 20
result=$(timeout 20 cmd package install -t -S "$size" < "$apk" 2>&1)
status=$?
log_message "pattern package install status=$status $result"
[ "$status" -eq 0 ] || exit 21
result=$(timeout 8 am start --user 0 -n com.smt510.uitest/.PatternActivity 2>&1)
status=$?
printf '%s\n' "$result" | while IFS= read -r line; do log_message "$line"; done
log_message "pattern activity start status=$status"
sleep 5
report_state pattern
exit "$status"
