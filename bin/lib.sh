#!/bin/bash
#
# Shared helpers for bin/install and bin/update. Sourced, never executed.

BLUE='\033[0;34m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m'

step()    { echo ""; echo -e "${BLUE}➜${NC} $1"; }
success() { echo -e "${GREEN}✓${NC} $1"; }
warn()    { echo -e "${YELLOW}⚠${NC} $1"; }
error()   { echo -e "${RED}✗${NC} $1"; exit 1; }

# Machine profile: "full" (personal Mac) or "vm" (core dev tools only).
# bin/install records it in a gitignored file so bin/update needs no flag.
# A missing file means full, which keeps machines set up before profiles
# existed on their old behavior.
PROFILE_FILE=~/.dotfiles/.profile

read_profile() {
    local profile
    profile=$(cat "$PROFILE_FILE" 2>/dev/null || echo full)
    case "$profile" in
        full|vm) echo "$profile" ;;
        *) error "Unknown profile '$profile' in $PROFILE_FILE (expected full or vm)" >&2 ;;
    esac
}

# Brewfile is the core set every machine gets. Brewfile.full is layered on
# top for the full profile only; its taps need trusting first.
brew_bundle() {
    local profile="$1"
    brew bundle --file=~/.dotfiles/config/Brewfile || warn "Some core packages failed"
    if [ "$profile" = full ]; then
        brew trust --tap stripe/stripe-cli stripe/stripe-mock upsun/tap || warn "brew trust failed"
        brew bundle --file=~/.dotfiles/config/Brewfile.full || warn "Some full profile packages failed"
    fi
}

# Report drift between what Homebrew has installed and the profile's
# Brewfiles: installed but untracked (add to a Brewfile or uninstall), and
# tracked but missing. Untracked formulae are limited to `brew leaves` so the
# dependencies of an untracked tool do not bury the tool itself.
report_brew_drift() {
    local profile="$1" combined cleanup missing untracked
    step "Comparing Homebrew with Brewfiles ($profile profile)"
    combined=$(mktemp)
    cat ~/.dotfiles/config/Brewfile > "$combined"
    [ "$profile" = full ] && cat ~/.dotfiles/config/Brewfile.full >> "$combined"
    # Both commands exit non-zero when they find drift, so ignore the status.
    cleanup=$(brew bundle cleanup --file="$combined" 2>/dev/null || true)
    missing=$(brew bundle check --verbose --no-upgrade --file="$combined" 2>/dev/null | sed -n 's/^→ /    /p' || true)
    rm -f "$combined"

    untracked=$(echo "$cleanup" | awk '
        NR == FNR { leaf[$0] = 1; next }
        /^Run `brew bundle cleanup/ { section = ""; next }
        /^Would untap:/ { section = "Taps"; next }
        /^Would uninstall .*:$/ { section = $0; sub(/^Would uninstall /, "", section); sub(/:$/, "", section); next }
        section == "" { next }
        section == "formulae" && !($0 in leaf) { next }
        { if (section != printed) { print "  " toupper(substr(section, 1, 1)) substr(section, 2) ":"; printed = section } print "    " $0; items[section] = items[section] " " $0 }
        END {
            if (printed == "") exit
            print ""
            print "  To uninstall:"
            if (items["casks"] != "") print "    brew uninstall --cask" items["casks"]
            if (items["formulae"] != "") { print "    brew uninstall" items["formulae"]; print "    brew autoremove" }
            if (items["Taps"] != "") print "    brew untap" items["Taps"]
        }
    ' <(brew leaves) -)

    if [ -n "$untracked" ]; then
        warn "Installed but not in any Brewfile:"
        echo "$untracked"
    else
        success "Nothing installed outside the Brewfiles"
    fi
    if [ -n "$missing" ]; then
        warn "In a Brewfile but not installed:"
        echo "$missing"
    else
        success "Everything in the Brewfiles is installed"
    fi
}

# brew bundle cannot drive installer-type casks, so LogiTune needs a hand.
check_installer_casks() {
    step "Checking installer-type casks"
    if [ ! -d "/Applications/Logi Tune.app" ] && [ ! -d "/Applications/LogiTune.app" ]; then
        local installer
        installer=$(find /opt/homebrew/Caskroom/logitune -name "LogiTuneInstaller.app" -maxdepth 2 2>/dev/null | head -1)
        if [ -n "$installer" ]; then
            warn "LogiTune needs manual installation, opening installer"
            open "$installer"
        fi
    fi
    success "Installer-type casks checked"
}

# Claude Duet has no Homebrew cask, so it comes straight from Anthropic's DMG.
# Only installed when missing: the app updates itself through Sparkle.
install_claude_duet() {
    step "Installing Claude Duet"
    if [ -d "/Applications/Claude Duet.app" ]; then
        success "Claude Duet already installed"
        return 0
    fi
    local tmp
    tmp=$(mktemp -d)
    if curl --proto '=https' --tlsv1.2 -fsSL -o "$tmp/Claude-Duet.dmg" \
            https://downloads.claude.ai/claude-duet/mac/latest/Claude-Duet.dmg \
        && hdiutil attach -quiet -nobrowse -readonly -mountpoint "$tmp/mnt" "$tmp/Claude-Duet.dmg"; then
        ditto "$tmp/mnt/Claude Duet.app" "/Applications/Claude Duet.app" \
            && success "Claude Duet installed" \
            || warn "Claude Duet copy failed"
        hdiutil detach -quiet "$tmp/mnt" || warn "Could not unmount Claude Duet DMG"
    else
        warn "Claude Duet download failed"
    fi
    rm -rf "$tmp"
}

# Rust via rustup, the officially recommended installer. Installs when
# missing, otherwise updates rustup itself and the installed toolchains.
# --no-modify-path because zsh/exports already puts ~/.cargo/bin on PATH.
install_rust() {
    step "Installing Rust"
    if [ -x ~/.cargo/bin/rustup ]; then
        ~/.cargo/bin/rustup self update || warn "rustup self update failed"
        ~/.cargo/bin/rustup update || warn "rustup update failed"
    else
        curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --no-modify-path \
            || warn "Rust installation failed"
    fi
    success "Rust installed"
}

# fnm scopes global packages per Node version, so these are installed rather
# than updated. A package present under one version is absent under the next.
install_npm_globals() {
    step "Installing global npm packages"
    if ! command -v fnm &>/dev/null; then
        warn "fnm not found, skipping global npm packages"
        return 0
    fi
    eval "$(fnm env --use-on-cd)" || warn "fnm activation failed"
    fnm use lts-latest || warn "fnm use failed"
    npm install -g --allow-scripts=agent-browser agent-browser defuddle || warn "Global npm install failed"
    agent-browser install 2>/dev/null || warn "agent-browser setup skipped"
    # agent-browser's skill is a thin stub that resolves its content from the
    # installed CLI at runtime, so it is pulled from upstream rather than
    # vendored. It lands in config/claude/skills, which .gitignore excludes.
    # Only added when missing (bin/install wipes ~/.claude/skills); refreshing an
    # existing copy is the job of the `skills update` step in bin/update.
    if [ -f ~/.dotfiles/config/claude/skills/agent-browser/SKILL.md ]; then
        success "agent-browser skill already installed"
    else
        npx -y skills@latest add -g vercel-labs/agent-browser --copy -a claude-code -y \
            || warn "agent-browser skill install failed"
    fi
    success "npm packages processed"
}
