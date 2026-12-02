# Processes that keep-awake holds awake (sourced by idle-inhibit.sh and
# idle-suspend.sh). keep-awake writes $AWAKE_DIR/<pid> containing
# "<starttime> <label>" and removes it when the command exits.
#
# A holder counts only while that pid runs with the recorded start time, so a
# killed wrapper or a recycled pid can't keep the machine awake forever.

AWAKE_DIR="${XDG_RUNTIME_DIR:-/tmp}/keep-awake"

awake_starttime() {
    local rest
    local -a fields
    [[ -r "/proc/$1/stat" ]] || return 1
    rest=$(</proc/"$1"/stat)
    rest=${rest#*') '}
    # shellcheck disable=SC2206
    fields=($rest)
    printf '%s' "${fields[19]}"
}

# Prints the label of each live holder and removes stale files.
awake_labels() {
    local file pid recorded label now
    for file in "$AWAKE_DIR"/*; do
        [[ -f "$file" ]] || continue
        pid=${file##*/}
        [[ "$pid" =~ ^[0-9]+$ ]] || continue
        recorded='' label=''
        read -r recorded label < "$file" 2>/dev/null || true
        if now=$(awake_starttime "$pid") && [[ -n "$recorded" && "$recorded" == "$now" ]]; then
            printf '%s\n' "${label:-?}"
        else
            rm -f "$file"
        fi
    done
}
