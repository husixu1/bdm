#!/bin/bash
if [[ -n $__DEFINED_DISTRO_SH ]]; then return; fi
declare __DEFINED_DISTRO_SH=1

# Distro family from os-release IDs. The first known ID wins, so a
# derivative maps to its base (e.g. EndeavourOS, CachyOS, Mint, Pop!_OS).
# $1: ID and ID_LIKE of os-release (space separated)
# $2: Result string name: arch, debian, fedora (also RHEL, CentOS, Rocky,
#   Alma), suse, alpine, or linux (other)
distro.__family() {
    local -n __family_ref="$2"
    local -a ids=()
    local id=''
    read -ra ids <<<"${1,,}"
    for id in "${ids[@]}"; do
        case "$id" in
        arch | archarm | manjaro*) __family_ref=arch && return ;;
        debian | ubuntu | raspbian) __family_ref=debian && return ;;
        fedora | rhel | centos) __family_ref=fedora && return ;;
        opensuse* | suse | sles) __family_ref=suse && return ;;
        alpine) __family_ref=alpine && return ;;
        esac
    done
    __family_ref=linux
}

# Detect the distro: a distro family name, termux, or unsupported (not Linux)
# $1: os-release file (normally /etc/os-release)
# $2: Result string name
distro.distro() {
    local -n __distro_ref="$2"
    ! command -v termux-setup-storage >/dev/null 2>&1 || {
        __distro_ref=termux && return
    }
    local key='' value='' id='' like=''
    [[ ! -r "$1" ]] || while IFS='=' read -r key value; do
        value="${value#[\"\']}" && value="${value%[\"\']}"
        case "$key" in
        ID) id="$value" ;;
        ID_LIKE) like="$value" ;;
        esac
    done <"$1"
    # Without os-release (old systems)
    [[ -n "$id" ]] || ! command -v lsb_release >/dev/null 2>&1 ||
        id="$(lsb_release -si 2>/dev/null)"
    [[ -n "$id" || ! -f /etc/debian_version ]] || id=debian

    [[ "$OSTYPE" == linux* ]] || { __distro_ref=unsupported && return; }
    distro.__family "$id $like" __distro_ref
}

# Install packages with the system package manager
# ${@}: Packages
distro.install_system_package() {
    local fn="distro.install_system_package_$DISTRO"
    declare -F "$fn" >/dev/null || {
        log.err "Installing system packages is not supported on this" \
            "system ($DISTRO). Install them manually: $*"
        return 1
    }
    "$fn" "$@"
}
# Run a package manager as root, keeping the user's proxy settings. Variables
# are named: sudo-rs (Ubuntu >= 25.10) ignores a bare --preserve-env, with a
# warning.
distro.__sudo_pkg() {
    local env='http_proxy,https_proxy,ftp_proxy,all_proxy,no_proxy'
    env+=',HTTP_PROXY,HTTPS_PROXY,FTP_PROXY,ALL_PROXY,NO_PROXY'
    # Explain with the plain command; utils.sudo then needs no new auth
    utils.sudo_auth "$*" || return 1
    utils.sudo --preserve-env="$env" "$@"
}
distro.install_system_package_arch() {
    distro.__sudo_pkg pacman -S --noconfirm --needed "$@"
}
distro.install_system_package_debian() {
    distro.__sudo_pkg apt-get install --yes "$@"
}
distro.install_system_package_fedora() {
    distro.__sudo_pkg dnf install --assumeyes "$@"
}
distro.install_system_package_suse() {
    distro.__sudo_pkg zypper --non-interactive install "$@"
}
distro.install_system_package_alpine() {
    distro.__sudo_pkg apk add "$@"
}
distro.install_system_package_termux() {
    apt-get install --yes "$@"
}

distro.install_aur_package() {
    local err="AUR helper command not specified in config file."
    local exe
    read -r exe _ <<<"${CONF__bdm__aur_helper_cmd:?$err}"
    if ! command -v "$exe" >/dev/null 2>&1; then
        log.err "Cannot find '$exe' in \$PATH."
        return 1
    fi
    local cmd="${CONF__bdm__aur_helper_cmd:?$err} $*"
    $cmd
}

# EXPORTS ######################################################################
################################################################################

XCHOME="${XDG_CONFIG_HOME:-"$HOME/.config"}"
export XCHOME

distro.distro /etc/os-release DISTRO
export DISTRO
