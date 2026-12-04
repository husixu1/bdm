#!/bin/bash
# shellcheck disable=SC2178

if [[ -n $__DEFINED_DB_SH ]]; then return; fi
declare __DEFINED_DB_SH=1

# Database I/O functions

# $1: db file (use /dev/null for empty db)
# $2: db name
db.load() {
    local -n __db_ref="$2"
    [[ "${__db_ref@a}" == A ]] || {
        log.err "Internal Error: db name '$2' is not a dict"
        utils.get_stack
        return 1
    }
    __db_ref=()
    # shellcheck source=/dev/null
    source "$1"
}

# Save a db atomically (a temporary file renamed over it), so that an
# interrupted write never leaves a truncated db
# $1: db file
# $2: db name
db.save() {
    local -n __db_ref="$2"
    [[ "${__db_ref@a}" == A ]] || {
        log.err "Internal Error: db name '$2' is not a dict"
        utils.get_stack
        return 1
    }
    local def='' tmp="$1.tmp.$$"
    mkdir -p -- "${1%/*}" || return 1
    utils.dict_def "$2" def
    { echo "__db_ref=$def" >|"$tmp" && mv -f -- "$tmp" "$1"; } || {
        rm -f -- "$tmp"
        log.err "Failed to save '$1'."
        return 1
    }
}

# add one record to currently loaded db
# $1: db name
# $2: key
# $3: value
db.add_record() {
    local -n __db_ref="$1"
    __db_ref["$2"]="$3"
}

# $1: db
# $2: key
db.remove_record() {
    local -n __db_ref="$1"
    unset "__db_ref[$2]"
}

#1: db
db.purge() {
    local -n __db_ref="$1"
    __db_ref=()
}
