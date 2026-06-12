#!/usr/bin/env bash
#------------------------------------------------------------------------------
# Title         : Fresh machine bootstrap
#------------------------------------------------------------------------------
# File          : bootstrap.sh
# Author        : Nicolas Esseiva  <nicolas.esseiva@gmail.com>
# Created       : 06.2026
#------------------------------------------------------------------------------
# Description :
# First command on a fresh Debian machine. Installs the base packages,
# generates an ssh key and waits until GitHub accepts it, installs chezmoi,
# clones the (private) dotfiles repo over ssh, then hands over to
# 'make setup' after one confirmation. Idempotent: every step skips work
# that is already done. Contains no secrets; the canonical copy lives in
# setup-chezmoi and is published to github.com/esseivan/bootstrap by
# 'make publish-bootstrap', which also prints the sha256 to pin.
#------------------------------------------------------------------------------
# Copyright (C) 2026 Nicolas Esseiva
# SPDX-License-Identifier: MIT
#
# This file is licensed under the MIT License; you may not use this file
# except in compliance with the License. You may obtain a copy of the License
# in the LICENSE file at the root of this repository or at
# https://opensource.org/licenses/MIT. The software is provided "AS IS",
# without warranty of any kind, express or implied.
#------------------------------------------------------------------------------

set -u -o pipefail

#--- Parameters (override via environment) ------------------------------------
CHEZMOI_REPO=${CHEZMOI_REPO:-git@github.com:esseivan/chezmoi.git}
EMAIL=${EMAIL:-nicolas.esseiva@gmail.com}
SSH_KEY=${SSH_KEY:-$HOME/.ssh/id_ed25519}
DRY_RUN=${DRY_RUN:-0}      # forwarded to 'make setup' (preview, no installs)
# Extra 'chezmoi init' args for unattended runs; pre-seeding [data] in
# ~/.config/chezmoi/chezmoi.toml also skips the prompts entirely.
CHEZMOI_INIT_ARGS=${CHEZMOI_INIT_ARGS:-}
BOOTSTRAP_PKGS=${BOOTSTRAP_PKGS:-make curl ca-certificates gnupg git openssh-client}

# The source repo stores scripts under chezmoi names (executable_*), so make
# must run from the applied working copy, not from the source directory.
CHEZMOI_SRC=$HOME/.local/share/chezmoi
SETUP_DIR=$HOME/setup-chezmoi
CHEZMOI_BIN=$HOME/.local/bin/chezmoi

#--- Helpers -------------------------------------------------------------------
info() { printf '[bootstrap] %s\n' "$*"; }
err()  { printf '[bootstrap] ERROR: %s\n' "$*" >&2; }
die()  { err "$*"; exit 1; }

# Read one line from the terminal, or from piped stdin for unattended runs.
read_tty() {
	if [ -t 0 ]; then
		read -r REPLY
	elif { read -r REPLY < /dev/tty; } 2>/dev/null; then
		:
	else
		read -r REPLY || die "stdin closed; cannot ask for confirmation"
	fi
}

#--- 0. Sanity -----------------------------------------------------------------
[ "$(id -u)" != 0 ] || die "run as your normal user, not root (sudo is used where needed)"
command -v sudo >/dev/null || die "sudo is required; install it and add this user to sudoers"
sudo -v || die "this user cannot use sudo; add it to sudoers first"
grep -qi debian /etc/os-release 2>/dev/null \
	|| info "WARNING: this does not look like Debian, continuing anyway"

#--- 1. Base packages ----------------------------------------------------------
info "installing base packages: $BOOTSTRAP_PKGS"
sudo apt-get update || die "apt-get update failed"
# shellcheck disable=SC2086  # word splitting of the package list is intended
sudo apt-get install -y $BOOTSTRAP_PKGS || die "apt-get install failed"

#--- 2. ssh key ----------------------------------------------------------------
mkdir -p "$HOME/.ssh" && chmod 700 "$HOME/.ssh"
if [ -f "$SSH_KEY" ]; then
	info "ssh key already present: $SSH_KEY"
else
	info "generating ssh key $SSH_KEY (no passphrase, replace later if unwanted)"
	ssh-keygen -t ed25519 -C "$EMAIL" -f "$SSH_KEY" -N "" || die "ssh-keygen failed"
fi
ssh-keygen -F github.com >/dev/null 2>&1 \
	|| ssh-keyscan -t ed25519 github.com >> "$HOME/.ssh/known_hosts" 2>/dev/null

#--- 3. Wait until GitHub accepts the key --------------------------------------
until GIT_TERMINAL_PROMPT=0 git ls-remote "$CHEZMOI_REPO" HEAD >/dev/null 2>&1; do
	echo ""
	info "GitHub does not accept this key yet."
	info "Add it at https://github.com/settings/keys, then press Enter to retry:"
	cat "$SSH_KEY.pub"
	read_tty
done
info "ssh access to $CHEZMOI_REPO: OK"

#--- 4. chezmoi binary ---------------------------------------------------------
if command -v chezmoi >/dev/null; then
	CHEZMOI_BIN=$(command -v chezmoi)
	info "chezmoi already installed: $CHEZMOI_BIN"
elif [ -x "$CHEZMOI_BIN" ]; then
	info "chezmoi already installed: $CHEZMOI_BIN"
else
	info "installing chezmoi to ~/.local/bin"
	sh -c "$(curl -fsLS get.chezmoi.io)" -- -b "$HOME/.local/bin" \
		|| die "chezmoi install failed"
fi

#--- 5. Clone the dotfiles repo ------------------------------------------------
if [ -d "$CHEZMOI_SRC/.git" ]; then
	info "chezmoi source already initialized: $CHEZMOI_SRC"
else
	info "cloning $CHEZMOI_REPO (chezmoi init prompts once for the git identity)"
	# eval keeps quoted values intact, e.g. --promptString "Git user name=X Y"
	eval "set -- $CHEZMOI_INIT_ARGS"
	"$CHEZMOI_BIN" init "$@" "$CHEZMOI_REPO" || die "chezmoi init failed"
fi
if [ ! -d "$SETUP_DIR" ]; then
	info "materializing $SETUP_DIR (chezmoi apply)"
	"$CHEZMOI_BIN" apply "$SETUP_DIR" || die "chezmoi apply $SETUP_DIR failed"
fi
[ -d "$SETUP_DIR" ] || die "clone succeeded but $SETUP_DIR is missing"

#--- 6. Confirm gate, then full setup ------------------------------------------
echo ""
info "clone OK: $SETUP_DIR"
info "next: 'make setup' (bootstrap + apps + settings)"
[ "$DRY_RUN" = 1 ] && info "DRY_RUN=1: setup only previews, nothing is installed"
printf '[bootstrap] press Enter to continue, Ctrl-C to stop here: '
read_tty
exec make -C "$SETUP_DIR" setup DRY_RUN="$DRY_RUN"
