#!/bin/bash

# Config ######################################################################
SOURCE=bdm.in
TARGET=bdm
declare -A MACROS=(
    [BDM_VERSION]=0.3
)

# Compiler ####################################################################

# Hash of the embedded files, so that bdm re-extracts them when they change
MACROS[BDM_LIBS_HASH]="$(cat lib/*.sh lib/bpt/bpt.sh templates/* | md5sum)"
MACROS[BDM_LIBS_HASH]="${MACROS[BDM_LIBS_HASH]:0:32}"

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
    for lib in lib/*.sh lib/bpt/bpt.sh; do
        uppsercase_name="$(basename "$lib")"
        uppsercase_name="${uppsercase_name%.sh}"
        uppsercase_name="${uppsercase_name^^}"
        echo
        echo "##___ARCHIVE__LIB_${uppsercase_name}_S___##"
        # Old nl doesn't support -i0. Thus we use a wide numbering column
        base64 -w78 "$lib" | nl -w10 -s '# ' | cut -c11-
        echo "##___ARCHIVE__LIB_${uppsercase_name}_E___##"
    done

    for tpl in templates/*; do
        uppsercase_name="$(basename "$tpl")"
        uppsercase_name="${uppsercase_name%.sh}"
        uppsercase_name="${uppsercase_name^^}"
        echo
        echo "##___ARCHIVE__TPL_${uppsercase_name}_S___##"
        # Old nl doesn't support -i0. Thus we use a wide numbering column
        base64 -w78 "$tpl" | nl -w10 -s '# ' | cut -c11-
        echo "##___ARCHIVE__TPL_${uppsercase_name}_E___##"
    done
} >|"$TARGET"

# Make executable
chmod +x "$TARGET"
