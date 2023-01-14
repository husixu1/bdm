#!/bin/bash

if [[ -n $__DEFINED_DB_SH ]]; then return; fi
declare __DEFINED_DB_SH=1

# Database I/O functions

# $1: db file (use /dev/null for empty db)
# $2: db name
db:load() {
    local file="$1"
    declare -gA "$2=()"
    cmd=$(cat "$file")
    cmd="${cmd/ db=/ $2=}"
    cmd="${cmd/#declare /declare -g }"
    eval "$cmd"
}

# $1: db file
# $2: db name
db:save() {
    mkdir -p "$(dirname "$1")"
    local cmd
    cmd="$(declare -p "$2")"
    echo "${cmd/ $2=/ db=}" >|"$1"
}

# $1: db name
db:all_keys() {
    local -n __db="$1"
    if [[ ${#__db[@]} -eq 0 ]]; then return; fi
    for key in "${!__db[@]}"; do
        echo "$key"
    done
}

# $1: db name
db:all_values() {
    local -n __db="$1"
    if [[ ${#__db[@]} -eq 0 ]]; then return; fi
    for value in "${__db[@]}"; do
        echo "$value"
    done
}

# get record by key
# $1: db name
# $2: key
db:get_record() {
    local -n __db="$1"
    echo "${__db["$2"]}"
}

# add one record to currently loaded db
# $1: db name
# $2: key
# $3: value
db:add_record() {
    eval "$1[\"$2\"]=\"$3\""
}

# $1: db
# $2: key
db:remove_record() {
    eval "unset $1[\"$2\"]"
}

#1: db
db:purge() {
    declare -gA "$1=()"
}
