#!/bin/bash

dotfile.tags() {
    : # T - Tag
}

dotfile.deps() {
    : # D - Dotfiles, E - Executable, F - File, N - Function, V - Virtual
}

# shellcheck disable=all
dotfile.install() {
    : # L - Link, C - Copy, T - Template
}

dotfile.post_install() {
    : # Commands to execute after installing this package
}

dotfile.post_install_all() {
    : # Commands to execute after installing all packages (usually for messages)
}
