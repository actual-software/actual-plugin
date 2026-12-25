#!/usr/bin/env bash
# install-cli.sh - Install the actual CLI when it is missing, as a session starts.
#
# Shared by every adapter of this plugin: actual-hook.sh runs it as a Claude
# Code or Codex session starts, and amp/actual.ts carries a copy it runs as an
# Amp thread starts (amp/embed-installer.mjs writes it). It stands
# alone (it sources nothing), and needs only bash 3.2+, curl, tar, and
# sha256sum or shasum. Once installed, the CLI keeps itself up to date
# (`actual update --auto`), so this only ever installs.
#
# Prints at most one message for the user on stdout and exits:
#   0  it installed the CLI; the message says where.
#   1  it couldn't; the message says why and how to install it by hand. It is
#      the whole notice: show it as it is.
#   3  this system has no build of the CLI (Windows, musl, glibc before 2.39,
#      another processor):
#      the same, but no install command can help, so the message names what
#      does (WSL 2, a newer Linux, a build from source).
#   2  it did nothing and printed nothing: `actual` is on PATH, or in
#      ~/.local/bin, /opt/homebrew/bin or /usr/local/bin, already, ACTUAL_CLI_INSTALL=off, CI is set, it runs as root
#      (the CLI won't update itself as root, so that copy would never update),
#      or it tried in the last 24 hours.
#
# How it installs, picking the way that puts `actual` on the PATH:
#   - ~/.local/bin on PATH: the release archive into it, as
#     docs.actual.ai/install-cli#download describes, of the release pinned
#     below (CLI_TAG), over HTTPS only. The archive must match the hash pinned
#     here, which came from that release's signed SHA256SUMS: the release pages
#     can be written by more than the release run, and minisign is rarely
#     installed, so the trust comes with this plugin, not the download. The
#     CLI then updates itself to the latest release, checking each signature.
#   - otherwise, npm whose global bin is on PATH and writable without sudo:
#     `npm install -g @actualai/actual`.
#   - otherwise, the release archive into ~/.local/bin anyway, and the message
#     asks the user to add it to PATH. The hooks find it there regardless
#     (actual-hook.sh looks there too).
# Homebrew isn't used: tapping and installing can outrun a session start's
# time limit.
#
# Everything shares a budget of INSTALL_BUDGET seconds, so the hook that runs
# it still finishes inside its own timeout (SessionStart has 50 seconds in
# hooks/hooks.json).

set -uo pipefail

RELEASES=https://github.com/actual-software/actual-releases/releases
INSTALL_BUDGET=18

# The release a download installs, and each archive's SHA-256 from its
# SHA256SUMS, checked against SHA256SUMS.minisig with release-keys/primary.pub
# before they were copied here. Move the pin with
#   minisign -Vm SHA256SUMS -p primary.pub && cat SHA256SUMS
# on that release's files. It must stay at or above the CLI release
# actual-hook.sh says this plugin needs.
CLI_TAG=v0.26.0
pinned_sha256() {
  case "$1" in
    actual-darwin-arm64.tar.gz) printf '%s' c02237058162c44ca713235e290258360db5d328c1e265b7c8427fef40513078 ;;
    actual-darwin-x64.tar.gz) printf '%s' 173caa7e2c1424aa08478b79e029f9376c3cf4f8ceeaceef7025afae821e2c39 ;;
    actual-linux-x64.tar.gz) printf '%s' 4c6fd83c801171fe2e0570d90a7f52921a8e59cd3053bbf032b52561da580e64 ;;
    actual-linux-arm64.tar.gz) printf '%s' 3a6d32a1a4709be1cd7d46a8d9f48afa6a6524206d87702067107adaa5dbbe31 ;;
  esac
}
# The same commands as actual-hook.sh names for a missing CLI.
BY_HAND='Install it with "brew install actual-software/actual/actual" or "npm install -g @actualai/actual".'

[ -n "${HOME:-}" ] || exit 2
INSTALL_DIR="${HOME}/.local/bin"

[ "${ACTUAL_CLI_INSTALL:-on}" = off ] && exit 2
command -v actual >/dev/null 2>&1 && exit 2
# The folders the hooks also look in (find_cli in actual-hook.sh),
# so a Homebrew install off the agent's PATH doesn't get a second copy.
for dir in "$INSTALL_DIR" /opt/homebrew/bin /usr/local/bin; do
  [ -x "${dir}/actual" ] && exit 2
done
[ -n "${CI:-}" ] && exit 2
[ "${EUID:-$(id -u)}" = 0 ] && exit 2

# One try a day. Stamped before trying, so two sessions starting together
# don't both install. A stamp that can't be written only means the next
# session tries again.
stamp="${ACTUAL_HOOK_CACHE_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/actual-skill}/cli-install-tried"
if [ -f "$stamp" ] && [ -n "$(find "$stamp" -mmin -1440 2>/dev/null)" ]; then
  exit 2
fi
{ mkdir -p "${stamp%/*}" && : >"$stamp"; } 2>/dev/null

deadline=$((SECONDS + INSTALL_BUDGET))

failed() {
  printf "Actual couldn't install its CLI: %s. %s\n" "$1" "${2:-$BY_HAND}"
  exit "${3:-1}"
}

on_path() {
  case ":${PATH}:" in *":$1:"* | *":$1/:"*) return 0 ;; esac
  return 1
}

# Run "$@" with its output discarded, and stop it, with everything it started,
# once the budget runs out. Each runs in a process group of its own (set -m),
# so the watchdog's kill reaches npm's children too.
within_budget() {
  local limit=$((deadline - SECONDS)) pid watchdog status
  [ "$limit" -gt 0 ] || return 124
  set -m
  "$@" </dev/null >/dev/null 2>&1 &
  pid=$!
  ( sleep "$limit"; kill -KILL -- "-$pid" 2>/dev/null || kill -KILL "$pid" ) </dev/null >/dev/null 2>&1 &
  watchdog=$!
  set +m
  wait "$pid"
  status=$?
  kill -- "-$watchdog" 2>/dev/null || kill "$watchdog" 2>/dev/null
  # Reaped here, so bash 3.2 doesn't report the killed job on stderr.
  wait "$watchdog" 2>/dev/null
  return "$status"
}

# curl over HTTPS only, within the budget less PROBE_TIME, which the
# `--version` probe after it keeps. Extra arguments go before the URL.
PROBE_TIME=3
fetch() {
  local limit=$((deadline - SECONDS - PROBE_TIME))
  [ "$limit" -gt 0 ] || return 1
  curl -fsSL --proto '=https' --proto-redir '=https' --connect-timeout 5 --max-time "$limit" "$@" 2>/dev/null
}

sha256_of() {
  local sum rest
  if command -v sha256sum >/dev/null 2>&1; then
    read -r sum rest < <(sha256sum "$1")
  else
    read -r sum rest < <(shasum -a 256 "$1")
  fi
  printf '%s' "$sum"
}

# --- The platforms the CLI has builds for (docs.actual.ai/install-cli#platforms) ---

os=$(uname -s 2>/dev/null)
arch=$(uname -m 2>/dev/null)
case "$os" in
  Darwin) os=darwin ;;
  Linux) os=linux ;;
  *) failed "it runs only on macOS and Linux" "On Windows, run your agent in WSL 2." 3 ;;
esac
case "$arch" in
  x86_64 | amd64) arch=x64 ;;
  arm64 | aarch64) arch=arm64 ;;
  *) failed "it runs only on x64 and arm64 processors" "Run your agent on one of those." 3 ;;
esac
if [ "$os" = linux ]; then
  # "glibc 2.41"; musl and other C libraries answer nothing.
  glibc=$(getconf GNU_LIBC_VERSION 2>/dev/null)
  glibc=${glibc##* }
  major=${glibc%%.*} minor=${glibc#*.}
  minor=${minor%%.*}
  case "${major}${minor}" in '' | *[!0-9]*) major=0 minor=0 ;; esac
  if [ "$major" -lt 2 ] || { [ "$major" -eq 2 ] && [ "$minor" -lt 39 ]; }; then
    if [ -n "$glibc" ]; then
      reason="it needs glibc 2.39 or later (Ubuntu 24.04, Debian 13 or newer), and this Linux has ${glibc}"
    else
      reason="it needs a Linux that uses glibc 2.39 or later, such as Ubuntu 24.04 or Debian 13"
    fi
    failed "$reason" \
      'With Rust installed, build it from source with "cargo install --git https://github.com/actual-software/actual-cli.git actual-cli".' 3
  fi
fi

# --- npm, when ~/.local/bin isn't on PATH and npm's global bin is ---

if ! on_path "$INSTALL_DIR" && command -v npm >/dev/null 2>&1; then
  # From $HOME, so a repository's .npmrc can't steer the choice.
  prefix=$(cd "$HOME" && npm prefix -g 2>/dev/null </dev/null)
  if [ -n "$prefix" ] && on_path "${prefix}/bin" && [ -w "${prefix}/bin" ] && [ -w "${prefix}/lib/node_modules" ]; then
    if within_budget npm install -g --no-fund --no-audit --loglevel=error @actualai/actual \
      && within_budget "${prefix}/bin/actual" --version; then
      printf '%s\n' "Installed the Actual CLI with npm. It keeps itself up to date."
      exit 0
    fi
    failed "npm couldn't install it" 'Run "npm install -g @actualai/actual" in your terminal to see why, or install it with "brew install actual-software/actual/actual".'
  fi
fi

# --- The release archive, into ~/.local/bin ---

# An executable may have arrived since the first lookup. A different file
# or a dangling link belongs to the user, even though it can't run.
check_destination() {
  local dest="${INSTALL_DIR}/actual"
  [ -f "$dest" ] && [ -x "$dest" ] && exit 2
  if [ -e "$dest" ] || [ -L "$dest" ]; then
    failed "the path ~/.local/bin/actual already exists"
  fi
}
check_destination

command -v curl >/dev/null 2>&1 || failed "curl isn't installed"
command -v sha256sum >/dev/null 2>&1 || command -v shasum >/dev/null 2>&1 \
  || failed "neither sha256sum nor shasum is installed to check the download"
mkdir -p "$INSTALL_DIR" 2>/dev/null && [ -w "$INSTALL_DIR" ] || failed "it can't write to ~/.local/bin"

# Unpack on the same filesystem so the verified file can be hard-linked into place.
work=$(mktemp -d "${INSTALL_DIR}/.actual-install.XXXXXX" 2>/dev/null) || failed "it can't write to ~/.local/bin"
trap 'rm -rf "$work"' EXIT

archive="actual-${os}-${arch}.tar.gz"
fetch -o "${work}/${archive}" "${RELEASES}/download/${CLI_TAG}/${archive}" \
  || failed "the download didn't finish"
[ "$(sha256_of "${work}/${archive}")" = "$(pinned_sha256 "$archive")" ] \
  || failed "the download isn't the release Actual signed"

tar -xzf "${work}/${archive}" -C "$work" actual 2>/dev/null && [ -f "${work}/actual" ] \
  || failed "the download couldn't be unpacked"
chmod 755 "${work}/actual"
within_budget "${work}/actual" --version || failed "the downloaded CLI doesn't run on this system"

# Create the name only if it is still free. Give ln the parent so a directory
# named actual can't turn the destination into actual/actual. The EXIT trap
# removes the temporary name, leaving the new link in place.
if ! ln "${work}/actual" "${INSTALL_DIR}/" 2>/dev/null; then
  check_destination
  failed "it couldn't create a hard link in ~/.local/bin"
fi

if on_path "$INSTALL_DIR"; then
  printf '%s\n' 'Installed the Actual CLI in ~/.local/bin. It keeps itself up to date.'
else
  printf '%s\n' 'Installed the Actual CLI in ~/.local/bin. It keeps itself up to date. To run actual in your own terminal, add ~/.local/bin to your PATH.'
fi
exit 0
