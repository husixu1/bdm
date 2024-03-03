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
        log.error "Internal Error: db name '$2' is not a dict"
        utils.get_stack
        return 1
    }
    __db_ref=()
    # shellcheck source=/dev/null
    source "$1"
}

# $1: db file
# $2: db name
db.save() {
    local -n __db_ref="$2"
    [[ "${__db_ref@a}" == A ]] || {
        log.error "Internal Error: db name '$2' is not a dict"
        utils.get_stack
        return 1
    }
    mkdir -p "$(dirname "$1")"
    local cmd
    cmd="$(declare -p "$2")"
    echo "__db_ref=${cmd#*"$2"=}" >|"$1"
}

# $1: db name
db.all_keys() {
    local -n __db_ref="$1"
    [[ ${#__db_ref[@]} -ge 0 ]] || return
    for key in "${!__db_ref[@]}"; do
        echo "$key"
    done
}

# $1: db name
db.all_values() {
    local -n __db_ref="$1"
    [[ ${#__db_ref[@]} -ge 0 ]] || return
    for value in "${__db_ref[@]}"; do
        echo "$value"
    done
}

# get record by key
# $1: db name
# $2: key
db.get_record() {
    local -n __db_ref="$1"
    echo "${__db_ref["$2"]}"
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
