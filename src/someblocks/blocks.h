static const Block blocks[] = {
    /* Recording: while record runs, or paused (signal 11 from record) */
    {"", "r=\"$XDG_RUNTIME_DIR/eight-record\"; if [ -f \"$r/pid\" ] && kill -0 \"$(head -n 1 \"$r/pid\")\" 2>/dev/null; then echo \"● REC\"; elif [ -f \"$r/paused\" ]; then echo \"REC paused\"; fi", 5, 11},
    /* Microphone: only when muted (signal 12 from volume mic); nothing without one */
    {"", "wpctl get-volume @DEFAULT_AUDIO_SOURCE@ 2>/dev/null | grep -q MUTED && echo \"Mic off\"", 5, 12},
    /* Disk: only when / has less than 10% free */
    {"", "df --output=avail,size / 2>/dev/null | awk 'NR==2 && $1*100/$2 < 10 {printf \"Disk %.0f%% free\\n\", $1*100/$2}'", 60, 0},
    /* Battery: only on machines with one; + while charging */
    {"", "for b in /sys/class/power_supply/BAT*; do [ -r \"$b/capacity\" ] || continue; c=$(cat \"$b/capacity\"); [ \"$(cat \"$b/status\")\" = Charging ] && echo \"Bat $c% +\" || echo \"Bat $c%\"; break; done", 30, 0},
    /* Always shown: volume (signal 10 from volume), network, date and time */
    {"", "wpctl get-volume @DEFAULT_AUDIO_SINK@ 2>/dev/null | awk 'BEGIN {s=\"Vol —\"} /MUTED/ {s=\"Muted\"} NF && !/MUTED/ {s=sprintf(\"Vol %.0f%%\", $2*100)} END {print s}'", 5, 10},
    {"", "ip -o route show default | awk 'NR==1 {found=1} END {print found ? \"Online\" : \"Offline\"}'", 5, 0},
    {"", "date '+%a %Y-%m-%d %H:%M'", 5, 0},
};
static char delim[] = " | ";
static unsigned int delimLen = sizeof(delim);
