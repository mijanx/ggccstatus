#!/bin/bash
# Fixture capture for ggccstatus (feeds tools/make-fixtures.py).
# Saves the exact stdin bytes Claude Code sends to the statusline command,
# plus a little spawn metadata, then renders with the existing statusline.
# Set GGCC_CAPTURE_ORIG to the statusline command that should keep rendering while capturing;
# the default is ggccstatus itself.
dir="$(cd "$(dirname "$0")/.." && pwd)/fixtures/raw"
orig="${GGCC_CAPTURE_ORIG:-$HOME/.local/bin/ggccstatus}"
mkdir -p "$dir"

printf -v ts '%(%Y%m%dT%H%M%S)T' -1
base="$dir/$ts-$$-$RANDOM"

# Stop saving after 3000 captures so an unattended run cannot fill the disk.
set -- "$dir"/*.json
if [ $# -lt 3000 ] && cat > "$base.json" 2>/dev/null; then
  {
    echo "COLUMNS=${COLUMNS-<unset>}"
    echo "LINES=${LINES-<unset>}"
    echo "SHLVL=${SHLVL-<unset>}"
    echo "FLAGS=$-"
    echo "ARG0=$0"
    echo "BASH_EXECUTION_STRING=${BASH_EXECUTION_STRING-<unset>}"
    echo "PWD=$PWD"
    echo "TERM=${TERM-<unset>} COLORTERM=${COLORTERM-<unset>} NO_COLOR=${NO_COLOR-<unset>}"
    echo "CLAUDE_CONFIG_DIR=${CLAUDE_CONFIG_DIR-<unset>}"
    echo "MSYSTEM=${MSYSTEM-<unset>}"
    echo "PPID=$PPID"
    printf 'PARENT_CMDLINE='; tr '\0' ' ' < "/proc/$PPID/cmdline" 2>/dev/null; echo
  } > "$base.meta" 2>/dev/null
  # One-time probe of the native Windows process chain that spawned us.
  if [ ! -e "$dir/spawn-chain.txt" ]; then
    : > "$dir/spawn-chain.txt"
    wp=$(cat /proc/$$/winpid 2>/dev/null)
    powershell.exe -NoProfile -Command "\$p=$wp; for(\$i=0;\$i -lt 5 -and \$p;\$i++){ \$x=Get-CimInstance Win32_Process -Filter \"ProcessId=\$p\"; if(-not \$x){break}; '{0} <- {1} :: {2}' -f \$x.ProcessId,\$x.ParentProcessId,\$x.CommandLine; \$p=\$x.ParentProcessId }" > "$dir/spawn-chain.txt" 2>&1 < /dev/null
  fi
  exec "$orig" < "$base.json"
else
  exec "$orig"
fi
