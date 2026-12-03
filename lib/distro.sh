#!/bin/bash
if [[ -n $__DEFINED_DISTRO_SH ]]; then return; fi
declare __DEFINED_DISTRO_SH=1

# From https://unix.stackexchange.com/questions/6345
distro.distro() { (
    if [[ -f /etc/os-release ]]; then
        # freedesktop.org and systemd
        . /etc/os-release
        OS=$NAME
        VER=$VERSION_ID
    elif type lsb_release >/dev/null 2>&1; then
        # linuxbase.org
        OS=$(lsb_release -si)
        VER=$(lsb_release -sr)
        VER=${VER%.*}
    elif [[ -f /etc/lsb-release ]]; then
        # For some versions of Debian/Ubuntu without lsb_release command
        . /etc/lsb-release
        OS=$DISTRIB_ID
        VER=$DISTRIB_RELEASE
        VER=${VER%.*}
    elif [[ -f /etc/debian_version ]]; then
        # Older Debian/Ubuntu/etc.
        OS=Debian
        VER=$(cat /etc/debian_version)
        VER=${VER%.*}
    elif command -v termux-setup-storage >/dev/null 2>&1; then
        OS="Termux"
        VER=$(uname -r)
    else
        # Fall back to uname, e.g. "Linux <version>", also works for BSD, etc.
        OS=$(uname -s)
        VER=$(uname -r)
    fi

    if [[ ${OS} =~ ^(Arch|Manjaro) ]]; then
        echo "arch"
    elif [[ ${OS} =~ ^(Debian|Ubuntu) ]]; then
        echo "debian"
    elif [[ ${OS} == Termux ]]; then
        echo "termux"
    elif [[ ${OS} =~ ^Linux ]]; then
        echo "linux" # general linux
    else
        echo "unsupported"
    fi
); }

distro.install_system_package_arch() {
    utils.sudo --preserve-env pacman -S --noconfirm --needed "$@"
}
distro.install_system_package_debian() {
    utils.sudo --preserve-env apt install --yes "$@"
}
distro.install_system_package_termux() {
    apt install --yes "$@"
}
distro.install_system_package_linux() {
    log.err "General linux package not supported"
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

distro.install_userland_package_pkgsrc() {
    if [[ ! -e "${CONF__pkgsrc__prefix:?}/bin/bmake" ]]; then
        log.err "command 'bmake' not found." \
            "Please check the installation of pkgsrc, and make sure" \
            "the [pkgsrc] section in the config file is correctly configured."
        return 1
    fi
    local pkg='' ret=0
    for pkg in "$@"; do
        pushd "${CONF__pkgsrc__src_root:?}/$pkg" >/dev/null || {
            log.err "Failed to find pkgsrc package: $pkg"
            return 1
        }
        { "${CONF__pkgsrc__prefix:?}/bin/bmake" install &&
            "${CONF__pkgsrc__prefix:?}/bin/bmake" package; } || {
            log.err "Failed to build pkgsrc package: $pkg"
            ret=1
        }
        popd >/dev/null || {
            log.err "Internal error: popd"
            return 1
        }
        [[ $ret -eq 0 ]] || return "$ret"
    done
}

# EXPORTS ######################################################################
################################################################################

XCHOME="${XDG_CONFIG_HOME:-"$HOME/.config"}"
export XCHOME

DISTRO=$(distro.distro)
export DISTRO
