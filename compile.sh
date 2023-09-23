#!/bin/bash

# Config ######################################################################
SOURCE=bdm.in
TARGET=bdm
declare -A MACROS=(
    [BDM_VERSION]=0.3
    [BDM_CONFDIR]="/etc"
    [BDM_LIBDIR]="/usr/lib/bdm"
)

# Compiler ####################################################################

TEMP_DIR="$(mktemp -d)"
trap 'rm -rf ${TEMP_DIR:?}' EXIT

# Replace macros
cp "$SOURCE" "$TEMP_DIR/bdm.tmp" || exit 1
for macro in "${!MACROS[@]}"; do
    sed -i -e "s,@$macro\\@,${MACROS["$macro"]},g" "$TEMP_DIR/bdm.tmp"
done

# Get all imported files
S='# >>> BDM_IMPORTS_S >>>'
E='# <<< BDM_IMPORTS_E <<<'
declare lines=0
declare start_lines=''
declare termi_lines=''
declare -a import_list=()
while IFS=$'\n' read -r line; do
    [[ -z $start_lines && $line == "$S" ]] && start_lines="$lines" && S="$line"
    [[ -z $termi_lines && $line == "$E" ]] && termi_lines="$lines" && E="$line" && break
    [[ -n $start_lines && -z $termi_lines && $line =~ 'shellcheck source='(.+)$ ]] && {
        import="${BASH_REMATCH[1]}"
        [[ -f "$import" ]] || {
            echo "File '$import' not found" >&2
            exit 1
        }
        import_list+=("${BASH_REMATCH[1]}")
    }
    ((++lines))
done <"$TEMP_DIR/bdm.tmp"

# Import files
echo "START: $start_lines, END: $termi_lines"
{
    head -n "$start_lines" "$TEMP_DIR/bdm.tmp"
    echo "$S"
    # Import files and remove shebang from imported file
    for file in "${import_list[@]}"; do tail -n +1 "$file"; done
    echo "$E"
    tail -n +"$((termi_lines + 2))" "$TEMP_DIR/bdm.tmp"
} >|"$TARGET"

# Make executable
chmod +x "$TARGET"

# Compile manual
if command -v a2x >/dev/null 2>&1; then
    a2x --doctype manpage --format manpage docs/bdm.adoc
fi
