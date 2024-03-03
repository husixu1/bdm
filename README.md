# BDM -- Bash Dotfile Manager

![](https://github.com/husixu1/bdm/actions/workflows/testing.yml/badge.svg)
![](image:https://img.shields.io/badge/License-GPLv3-blue.svg)

BDM is a small dotfile manager written in pure bash. It does several jobs:

* Install dotfiles (obviously) by either symlinking or copying files, and keep track of the installed files.
* Dependency management, including:
    * Inter-dotfile dependencies
    * Dependency on system packages
    * User-defined dependencies
* Execute arbitrary scripts during and after installation.

<!-- TODO: demo -->
![](./demo.gif)

## Development Status

The current development status of this is stalled (v0.3). BDM is fully functional and used on multiple machines of mine, but mass deployment should be reconsidered due to performance issues (bash-related). Optimizations such as caching and batching has been performed on the codebase, but the performance is still unsatisfactory. (Maybe one day I will rewrite this project in a language that compiles to native code to fix this issue). Lessons learned: Don't write compute intensive routines in bash.

# Installation

- Dependencies: coreutils, sudo.
- To build bdm, run:
    ```bash
    ./compile.sh
    ```

## Using PKGBUILD (Arch Linux)
<!--TODO-->

# Quick Start

## Config Files

BDM config file is essentially an bash script that is executed at the beginning of every bdm execution. The resulting variables having the form `CONF__<pkg>__<var>` will have its value feed to `<pkg>` during installation. When config file contains non-alphanumeric characters, replace them by `_` in the variable name.

BDM search for config files in the following order, and load the first it founds

- `$HOME/.bdmrc`
- `$HOME/.bdm/.bdmrc`
- `$HOME/.config/bdmrc`
- `$HOME/.config/bdm/bdmrc`
- `/etc/bdmrc`


## Writing `bootstrap.sh`

Executing `bdm new <name>`, bdm will create a new `bootstrap.sh` from a template. If the `$EDITOR` environment variable is set, bdm will also open this file for editing. Follow the instruction in the generated [bootstrap.sh](templates/bootstrap.sh) to complete package setup.

A configured `bootstrap.sh` for looks like this:

```bash

```

### Installation Rules
### Dependencies
### Hooks
### Tags and Others

## Actions

### Actions on packages

```bash

```

### Actions on files

```bash

```

Contributing
------------
See [CONTRIBUTING.md](CONTRIBUTING.md).
