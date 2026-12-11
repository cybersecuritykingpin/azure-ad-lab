#!/usr/bin/env bash
#
# A wizard walks a human through a manual procedure, step by step.
# Interactive setup for the Azure AD lab.

set -euo pipefail

# ──────────────────────────────────────────────────────────────────────────
# Wizard library: delightful, consistent UX, identical across every wizard.
# ──────────────────────────────────────────────────────────────────────────

if [[ -t 1 ]] && command -v tput >/dev/null 2>&1 && [[ "$(tput colors 2>/dev/null || echo 0)" -ge 8 ]]; then
  BOLD=$(tput bold); DIM=$(tput dim); RESET=$(tput sgr0)
  BLUE=$(tput setaf 4); GREEN=$(tput setaf 2); YELLOW=$(tput setaf 3); RED=$(tput setaf 1)
else
  BOLD=""; DIM=""; RESET=""; BLUE=""; GREEN=""; YELLOW=""; RED=""
fi

# Author sets this at the top of the stages section.
TOTAL_STAGES=0

_STAGE_INDEX=0

# _clear wipes the terminal so only the current step is on screen. No-op when
# output isn't a terminal, so piped logs stay readable.
_clear() {
  [[ -t 1 ]] || return 0
  if command -v tput >/dev/null 2>&1; then tput clear; else printf '\033[2J\033[3J\033[H'; fi
}

# banner "Title" shows the opening frame: what this wizard does.
banner() {
  _clear
  printf '\n%s%s  %s%s\n' "$BOLD" "$BLUE" "$1" "$RESET"
  printf '%s  %s stages%s\n\n' "$DIM" "$TOTAL_STAGES" "$RESET"
  printf '%s  You drive the browser; this wizard tells you exactly what to do and\n' "$DIM"
  printf '  captures the values you copy back. Stop any time with Ctrl-C and re-run\n'
  printf '  later, since it remembers values already saved.%s\n' "$RESET"
  pause "Ready to start?"
}

# stage "Name" clears the screen, then announces a stage and shows progress.
# Clearing keeps only the current step on screen.
stage() {
  _clear
  _STAGE_INDEX=$((_STAGE_INDEX + 1))
  printf '\n%s%s▸ Stage %s/%s · %s%s\n' \
    "$BOLD" "$BLUE" "$_STAGE_INDEX" "$TOTAL_STAGES" "$1" "$RESET"
}

# say "..." prints a plain instruction line.
say()  { printf '  %s\n' "$1"; }
# step "..." is a numbered-feeling action the human takes in the browser.
step() { printf '  %s•%s %s\n' "$BLUE" "$RESET" "$1"; }
note() { printf '  %s%s%s\n' "$DIM" "$1" "$RESET"; }
warn() { printf '  %s⚠ %s%s\n' "$YELLOW" "$1" "$RESET"; }

# open_url URL opens it in the human's browser, cross-platform incl. WSL.
open_url() {
  local url="$1"
  printf '  %s↗ opening%s %s\n' "$GREEN" "$RESET" "$url"
  { if   command -v wslview     >/dev/null 2>&1; then wslview "$url"
    elif command -v explorer.exe >/dev/null 2>&1; then explorer.exe "$url"
    elif command -v xdg-open    >/dev/null 2>&1; then xdg-open "$url"
    elif command -v open        >/dev/null 2>&1; then open "$url"
    else warn "couldn't open a browser; visit it manually: $url"; fi
  } >/dev/null 2>&1 || warn "couldn't open a browser, so visit it manually: $url"
}

# pause "msg" waits for the human to confirm they've done the manual part.
pause() {
  printf '  %s%s%s ' "$DIM" "${1:-Press Enter to continue}" "$RESET"
  read -r _ || true
}

# confirm "question" is a y/N gate; returns success on yes.
confirm() {
  local reply=""
  printf '  %s? %s [y/N] ' "$YELLOW" "$1"
  read -r reply || true
  [[ "$reply" =~ ^[Yy] ]]
}

# Read a value into the caller's variable.
ask() {
  local key="$1" prompt="$2" input
  printf '  %s%s%s ' "$BOLD" "$prompt" "$RESET"
  read -r input || true
  printf -v "$key" '%s' "$input"
}

# Read a password without echoing it.
ask_secret() {
  local key="$1" prompt="$2" input
  printf '  %s%s%s ' "$BOLD" "$prompt" "$RESET"
  read -rs input || true
  printf '\n'
  printf -v "$key" '%s' "$input"
}

# finish clears, then shows a closing summary of everything configured.
finish() {
  _clear
  printf '\n%s%s  ✓ Setup complete%s\n' "$BOLD" "$GREEN" "$RESET"
  printf '\n'
}

# ──────────────────────────────────────────────────────────────────────────
# STAGES: author this section. One stage() per step the human takes.
# Replace the example below. Set TOTAL_STAGES to match the stages you write.
# ──────────────────────────────────────────────────────────────────────────

TOTAL_STAGES=4

# gen_password prints 24 chars with upper, lower, digit and symbol, no spaces.
gen_password() {
  local p
  while :; do
    p="$(LC_ALL=C tr -dc 'A-Za-z0-9!@#%^*_+=' </dev/urandom | head -c 24)"
    [[ "$p" =~ [A-Z] && "$p" =~ [a-z] && "$p" =~ [0-9] && "$p" =~ [^A-Za-z0-9] ]] && { printf '%s' "$p"; return; }
  done
}

# store_password SERVICE LABEL puts a password in the login Keychain, never on screen.
store_password() {
  local service="$1" label="$2" pw=""
  if security find-generic-password -a adlab -s "$service" >/dev/null 2>&1; then
    note "$service is already in the Keychain."
    confirm "Replace it? (only if the lab isn't built yet, or you'll break sign-in)" || return 0
  fi
  if confirm "Generate a random password for $label?"; then
    pw="$(gen_password)"
  else
    ask_secret pw "Type the $label password (no spaces, 12+ chars, Windows complexity):"
  fi
  security add-generic-password -U -a adlab -s "$service" -w "$pw"
  printf '  %s✓ stored%s %s in the login Keychain\n' "$GREEN" "$RESET" "$service"
  note "Read it later with: security find-generic-password -a adlab -s $service -w"
}

banner "azure-ad-lab: one-time setup"

stage "Sign in to Azure"
say "Sign in to the Azure tenant where you want to deploy the lab."
step "A browser opens. Sign in with your admin account and approve MFA."
ask tenant "Azure tenant ID or domain (optional):"
login_args=()
if [[ -n "$tenant" ]]; then
  login_args+=(--tenant "$tenant")
fi
az login --only-show-errors -o none ${login_args[@]+"${login_args[@]}"}
printf '  %s✓ signed in%s as %s\n' "$GREEN" "$RESET" "$(az account show --query user.name -o tsv)"
pause

stage "Pick the subscription"
az account list --query "[].{name:name, id:id, default:isDefault}" -o table
say ""
ask SUB "Subscription name or ID to build the lab in (Enter keeps the default):"
[[ -n "${SUB:-}" ]] && az account set --subscription "$SUB"
printf '  %s✓ using%s %s\n' "$GREEN" "$RESET" "$(az account show --query name -o tsv)"
pause

stage "Lab passwords → macOS Keychain"
say "Two passwords. Neither one ever goes in the repo."
step "adlab-admin: the VMs' local admin, which becomes LAB\\labadmin (Domain + Enterprise Admin) and the DSRM password."
step "adlab-user: the seeded LAB\\lab.da and LAB\\lab.delegated accounts."
say ""
store_password adlab-admin "LAB\\labadmin"
say ""
store_password adlab-user "LAB\\lab.da and LAB\\lab.delegated"
pause

stage "Register resource providers"
say "Auto-shutdown schedules need Microsoft.DevTestLab. Compute and Network are usually already on."
for ns in Microsoft.DevTestLab Microsoft.Compute Microsoft.Network; do
  state="$(az provider show -n "$ns" --query registrationState -o tsv 2>/dev/null || echo NotRegistered)"
  if [[ "$state" == "Registered" ]]; then
    note "$ns: already registered"
  else
    az provider register -n "$ns" --wait -o none
    printf '  %s✓ registered%s %s\n' "$GREEN" "$RESET" "$ns"
  fi
done
pause

finish
say "Next: build the lab (about 40 minutes the first time):"
say "  ${BOLD}pwsh ./build.ps1${RESET}"
printf '\n'
