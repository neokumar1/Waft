#!/bin/bash
# Measures what Waft costs in eight states, three readings each, and whether it stays within its limits
# on Macs with 8 GB. Takes about two minutes:
#
#     scripts/rsi-check.sh [Waft.app]
#
# Without an app it builds one: as fast as the real one, but with the words for choosing a state (see
# DebugState). Run scripts/test.sh for whether it still works and looks the same.
#
# Processor and graphics are shares of one second. Energy is the processor's alone.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT

app=${1:-}
if [[ -z $app ]]; then
    app=build/measure/Waft.app
    scripts/swift.sh build -c release --product Waft --scratch-path build/measure-build -Xswiftc -DDEBUG
    products=$(scripts/swift.sh build -c release --show-bin-path --scratch-path build/measure-build -Xswiftc -DDEBUG)
    rm -rf "$app"; mkdir -p "$app"/Contents/{MacOS,Resources}
    cp Support/Info.plist "$app/Contents/"; plutil -replace CFBundleIdentifier -string dev.waft.Waft.debug "$app/Contents/Info.plist"
    cp "$products/Waft" "$app/Contents/MacOS/"; cp -R "$products/Waft_WaftStage.bundle" "$app/Contents/Resources/"
    codesign --force --sign - "$app"
fi

cat > "$work/usage.c" <<'C'
#include <libproc.h>
#include <mach/mach_time.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
// Graphics time so far in milliseconds, which only the graphics driver knows.
static double graphics(int pid) {
    char command[200], line[4096], owner[40]; double sum = 0, own = 0;
    snprintf(command, sizeof command, "/usr/sbin/ioreg -r -c AGXDeviceUserClient -d 1 -w 0"); snprintf(owner, sizeof owner, "\"pid %d,", pid);
    FILE *f = popen(command, "r");
    while (fgets(line, sizeof line, f)) {
        if (strstr(line, "\"AppUsage\"")) { own = 0; for (char *at = line; (at = strstr(at, "accumulatedGPUTime\"=")); ) { at += 20; own += atof(at); } }
        if (strstr(line, "IOUserClientCreator") && strstr(line, owner)) sum += own;
    }
    pclose(f); return sum / 1e6;
}
int main(int c, char **v) {
    int pid = atoi(v[1]); double s = atof(v[2]);
    struct rusage_info_v6 a, b; mach_timebase_info_data_t t; mach_timebase_info(&t);
    double before = graphics(pid);
    if (proc_pid_rusage(pid, RUSAGE_INFO_V6, (rusage_info_t *)&a)) return 1;
    usleep(s * 1e6);
    proc_pid_rusage(pid, RUSAGE_INFO_V6, (rusage_info_t *)&b);
    double cpu = ((b.ri_user_time - a.ri_user_time) + (b.ri_system_time - a.ri_system_time)) * (double)t.numer / t.denom / 1e9 / s * 100;
    printf("%5.1f%% / %4.0f mW / %4.1f%%   ", cpu, (b.ri_energy_nj - a.ri_energy_nj) / 1e6 / s, (graphics(pid) - before) / (s * 1000) * 100);
}
C
cc -O2 -o "$work/usage" "$work/usage.c"

printf '%-34s %8s   %s\n' State Memory 'Processor / energy / graphics, three times'
state() { # name, words, seconds per reading
    # Real fans waver. Digits that rolled with almost every reading more than doubled the energy of an open window, and steady fans hid it.
    WAFT_MAC=MacBookPro18,2 WAFT_SHOW=behind,front,private,dark,system,wavers$2 "$app/Contents/MacOS/Waft" > /dev/null 2>&1 & local pid=$!
    sleep 6
    local readings=""
    for _ in 1 2 3; do readings+=$("$work/usage" $pid "${3:-2.5}"); done
    printf '%-34s %5s MB   %s\n' "$1" "$(footprint $pid | grep -m1 Footprint: | awk '{print $5}')" "$readings"
    kill $pid; wait $pid 2> /dev/null || true
}
# Waft reads every five seconds here, or only works when a number changes, so these take longer to measure.
# They run next to the others.
state "Only the menu bar item" ,menubar 15 &
state "Window covered by others" ,covered 15 &
state "Menu open" ,menubar,menu 15 &
state "Window, fans at everyday speed" ""
state "Window, fans at full speed" ,air
state "Window as large as the screen" ,large
state "Inside, fans at full speed" ,inside,air
state "The same with a card open" ,inside,air,hovers,rests
wait

# Limits with room for chance: the same state needs up to 60 MB more in one run than in another.
printf '\n%-34s %8s   %s\n' "As on a Mac with 8 GB" Memory Limit
small() { # name, model, size of the window, words, most memory in MB
    WAFT_MAC=$2 WAFT_SIZE=$3 WAFT_SHOW=behind,front,private,dark,system,wavers,saving$4 "$app/Contents/MacOS/Waft" > "$work/$2" 2>&1 & local pid=$! used verdict=""
    # If Waft is gone by then, there's nothing to measure, and that counts as a failure, too.
    sleep 14; used=$(footprint $pid 2> /dev/null | grep -m1 Footprint: | awk '{print $5}') || true
    kill $pid 2> /dev/null || true; wait $pid 2> /dev/null || true
    [[ ${used:-9999} -le $5 ]] || { verdict="   Failed"; touch "$work/failed"; }
    printf '%-34s %5s MB   %s MB%s\n' "$1" "${used:-?}" "$5" "$verdict"
}
small "13-inch MacBook Pro, first window" MacBookPro17,1 1080x740 "" 450 &
small "The same, covered by others" Mac14,7 1080x740 ,covered 430 &
small "MacBook Air, full-size window" MacBookAir10,1 1440x870 "" 450 &
# As many pixels as 2240 x 1260, because macOS lets no window get higher than the screen.
small "24-inch iMac, full-size window" Mac15,4 2840x994 "" 520 &
wait
printf '\nOpening, after starting Waft: %s\n' "$(paste -sd, "$work/MacBookAir10,1" | sed 's/,/, /g')"
[[ ! -e $work/failed ]]
