#!/bin/bash

# Config ######################################################################
SOURCE=bdm.in
TARGET=bdm
declare -A MACROS=(
    [BDM_VERSION]=0.3
)

# Compiler ####################################################################

TEMP_DIR="$(mktemp -d)"
trap 'rm -rf ${TEMP_DIR:?}' EXIT

# Replace macros
cp "$SOURCE" "$TEMP_DIR/bdm.tmp" || exit 1
for macro in "${!MACROS[@]}"; do
    sed -i -e "s,@$macro\\@,${MACROS["$macro"]},g" "$TEMP_DIR/bdm.tmp"
done

# Import files
{
    cat "$TEMP_DIR/bdm.tmp"
    # Import files and remove shebang from imported file
    for lib in lib/*.sh; do
        uppsercase_name="$(basename "$lib")"
        uppsercase_name="${uppsercase_name%.sh}"
        uppsercase_name="${uppsercase_name^^}"
        echo
        echo "##___ARCHIVE__${uppsercase_name}_S___##"
        base64 -w80 "$lib"
        echo "##___ARCHIVE__${uppsercase_name}_E___##"
    done
} >|"$TARGET"

# Make executable
chmod +x "$TARGET"

# Compile manual
if command -v a2x >/dev/null 2>&1; then
    a2x --doctype manpage --format manpage docs/bdm.adoc
fi
