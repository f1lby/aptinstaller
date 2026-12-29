#!/bin/bash

# Kali Linux APT Package Auto Installer
# F1lby
# V2.0.1 - December 2026
# V2.0 - December 2026
# V1.0 - November 2025 (tested with Kali Linux x64 2025.4)
#
# Installs Google Chrome, Microsoft Edge and Visual Studio Code from vendor own apt repositories
#
# Usage: sudo ./aptinstaller.sh [-y] [-n] [-d] [package-file]
#   -y            skip the 5 second "press any key to quit" countdown
#   -n            do not install the vendor apps (Chrome, Edge, VS Code)
#   -d            XFCE desktop: turn off power saving and the screensaver, and use a
#                 plain black wallpaper. The screen will no longer lock by itself.
#   package-file  one package per line, # for comments
#                 (default: aptpackages.txt next to this script)
#
# Exit codes: 0 = all packages installed, 1 = could not run, 2 = something failed (see the log)

set -uo pipefail

# Use only trusted system directories, as this runs as root.
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

readonly LOG_FILE="/var/log/kali-package-installer.log"
readonly NEEDRESTART_DROPIN="/etc/needrestart/conf.d/50-auto-restart.conf"

# Attempts per package. apt already retries failed downloads (see APT_OPTS), so
# this only needs increasing on a very unreliable network.
readonly MAX_ATTEMPTS=1
readonly RETRY_DELAY=10

# Apps from vendor repositories. To leave one out, put a # in front of its line.
# Fields: name|package|architectures|repository|signing key|key fingerprint|file name|keyring
# The file names and keyrings are the ones each vendor's own package uses, so the
# package takes over these files instead of adding a duplicate repository.
readonly GOOGLE_KEY="https://dl.google.com/linux/linux_signing_key.pub|EB4C1BFD4F042F6DDDCCEC917721F63BD38B4796"
readonly MICROSOFT_KEY="https://packages.microsoft.com/keys/microsoft.asc|BC528686B50D79E339D3721CEB3E94ADBE1229CF"
readonly VENDOR_APPS=(
    "Google Chrome|google-chrome-stable|amd64 arm64|https://dl.google.com/linux/chrome-stable/deb/|$GOOGLE_KEY|google-chrome|google-chrome"
    "Microsoft Edge|microsoft-edge-stable|amd64|https://packages.microsoft.com/repos/edge-stable|$MICROSOFT_KEY|microsoft-edge|microsoft-edge"
    "Visual Studio Code|code|amd64 arm64|https://packages.microsoft.com/repos/code|$MICROSOFT_KEY|vscode|microsoft"
)
readonly KEYRING_DIR="/usr/share/keyrings"
readonly SOURCES_DIR="/etc/apt/sources.list.d"

# Debian package name, with an optional architecture such as wine32:i386.
# A leading "-" (an apt option) and a trailing "-" (apt's "remove this package"
# syntax) are both rejected.
readonly PACKAGE_REGEX='^[a-z0-9][a-z0-9+.-]*[a-z0-9+](:[a-z0-9]+)?$'

# Never prompt: keep existing config files on upgrade, wait for another apt
# process to finish instead of failing, and retry failed downloads.
export DEBIAN_FRONTEND=noninteractive
readonly APT_OPTS=(
    -y
    -o Dpkg::Options::=--force-confdef
    -o Dpkg::Options::=--force-confold
    -o DPkg::Lock::Timeout=300
    -o Acquire::Retries=3
)

log() { printf '%s %s\n' "$(date '+%F %T')" "$*" | tee -a "$LOG_FILE"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

# stdin comes from /dev/null so that a package's install script cannot read
# (and swallow) input meant for this script.
# Output is also logged, as apt only prints dependency conflicts to the terminal.
# pipefail (set above) makes this return apt-get's exit status, not tee's.
apt_get() { apt-get "${APT_OPTS[@]}" "$@" < /dev/null 2>&1 | tee -a "$LOG_FILE"; }

is_installed() {
    dpkg-query -W -f='${db:Status-Status}\n' "$1" 2>/dev/null | grep -qx 'installed'
}

install_package() {
    local package=$1 attempt
    for (( attempt = 1; attempt <= MAX_ATTEMPTS; attempt++ )); do
        if (( attempt > 1 )); then
            sleep "$RETRY_DELAY"
            apt_get update
        fi
        apt_get install -- "$package" && return 0
        log "[WARNING] Attempt $attempt of $MAX_ATTEMPTS to install $package failed."
    done
    return 1
}

# Print the fingerprint of each primary key in a key file.
key_fingerprints() {
    gpg --homedir "$work_dir" --batch --quiet --with-colons --show-keys -- "$1" 2>/dev/null \
        | awk -F: '$1 == "pub" { want = 1 } $1 == "fpr" && want { print $10; want = 0 }'
}

# Install a vendor's signing key, only if it is exactly the key we expect.
install_vendor_key() {
    local url=$1 fingerprint=$2 keyring=$3
    local download="$work_dir/key.asc" binary="$work_dir/key.gpg"

    # Reuse an existing keyring, as other Microsoft packages may share it.
    if [[ -e $keyring ]]; then
        key_fingerprints "$keyring" | grep -qx -- "$fingerprint" && return 0
        log "[ERROR] $keyring already exists but does not hold the expected key."
        return 1
    fi

    if ! curl --proto '=https' --proto-redir '=https' --tlsv1.2 -fsSL --retry 3 \
            --max-time 60 -o "$download" -- "$url"; then
        log "[ERROR] Could not download the signing key from $url."
        return 1
    fi
    if [[ $(key_fingerprints "$download") != "$fingerprint" ]]; then
        log "[ERROR] The signing key from $url is not the expected key. Not trusting it."
        return 1
    fi
    gpg --homedir "$work_dir" --batch --yes --quiet --dearmor -o "$binary" -- "$download" \
        && mkdir -p -- "$KEYRING_DIR" \
        && install -m 0644 -- "$binary" "$keyring"
}

# Add a vendor's repository and install its app.
install_vendor_app() {
    local package=$1 repo=$2 key_url=$3 fingerprint=$4 keyring=$5 sources=$6
    local created=false

    install_vendor_key "$key_url" "$fingerprint" "$keyring" || return 1

    if [[ ! -e $sources ]]; then
        printf '%s\n' "Types: deb" "URIs: $repo" "Suites: stable" "Components: main" \
            "Architectures: $system_arch" "Signed-By: $keyring" > "$work_dir/repo.sources"
        install -m 0644 -- "$work_dir/repo.sources" "$sources" || return 1
        created=true
    fi

    # Refresh only this repository, and treat any problem with it as an error.
    if apt_get -o Dir::Etc::sourcelist="$sources" -o Dir::Etc::sourceparts=- \
            -o APT::Get::List-Cleanup=0 -o APT::Update::Error-Mode=any update \
        && install_package "$package"; then
        return 0
    fi

    # Do not leave behind a repository that could break later apt updates.
    if [[ $created == true ]]; then
        rm -f -- "$sources"
        log "[NOTE] Removed $sources because $package did not install."
    fi
    return 1
}

# Runs as the desktop user, not root, with their session's settings service.
apply_desktop_settings() {
    local rc=0 count name number path
    local -A paths=()

    set_value() { xfconf-query -c "$1" -p "$2" -n -t "$3" -s "$4" || rc=1; }

    # Screen power-off and automatic suspend (0 = never).
    local pm=/xfce4-power-manager
    set_value xfce4-power-manager "$pm/dpms-enabled" bool false
    for name in dpms-on-ac-sleep dpms-on-ac-off dpms-on-battery-sleep dpms-on-battery-off \
            inactivity-on-ac inactivity-on-battery; do
        set_value xfce4-power-manager "$pm/$name" uint 0
    done

    # Screensaver. Locking by hand and locking on suspend still work.
    set_value xfce4-screensaver /saver/enabled bool false
    set_value xfce4-screensaver /saver/idle-activation/enabled bool false

    # X has its own blanking timer, which is reset at each login.
    mkdir -p -- "$HOME/.config/autostart" \
        && printf '%s\n' '[Desktop Entry]' 'Type=Application' 'Name=Disable screen blanking' \
            'Exec=xset s off -dpms' > "$HOME/.config/autostart/disable-screen-blanking.desktop" \
        || rc=1
    xset s off -dpms 2>/dev/null || echo "Screen blanking will be turned off at the next login."

    # Wallpaper is stored per monitor and workspace: use those XFCE already knows
    # about, plus every connected monitor on every workspace.
    while IFS= read -r path; do
        paths[$path]=1
    done < <(xfconf-query -c xfce4-desktop -l 2>/dev/null \
        | sed -nE 's#^(/backdrop/screen[0-9]+/monitor[^/]+/workspace[0-9]+)/.*#\1#p')
    count=$(xfconf-query -c xfwm4 -p /general/workspace_count 2>/dev/null)
    [[ $count =~ ^[1-9][0-9]?$ ]] || count=4
    while IFS= read -r name; do
        for (( number = 0; number < count; number++ )); do
            paths[/backdrop/screen0/monitor$name/workspace$number]=1
        done
    done < <(xrandr --query 2>/dev/null | awk '$2 == "connected" { print $1 }')

    if (( ${#paths[@]} == 0 )); then
        echo "No monitors found, so the wallpaper was not changed."
        return 1
    fi
    for path in "${!paths[@]}"; do
        set_value xfce4-desktop "$path/image-style" int 0    # no picture
        set_value xfce4-desktop "$path/color-style" int 0    # one solid colour
        xfconf-query -c xfce4-desktop -p "$path/rgba1" -n \
            -t double -s 0 -t double -s 0 -t double -s 0 -t double -s 1 || rc=1
    done
    return "$rc"
}

configure_desktop() {
    local user=${SUDO_USER:-root} uid home tool
    uid=$(id -u -- "$user") && home=$(getent passwd "$user" | cut -d: -f6) && [[ -n $home ]] || {
        log "[ERROR] Cannot find the desktop user $user."
        return 1
    }
    for tool in xfconf-query xrandr xset; do
        command -v "$tool" > /dev/null || {
            log "[ERROR] $tool not found. The -d option needs the XFCE desktop."
            return 1
        }
    done
    if [[ ! -S /run/user/$uid/bus ]]; then
        log "[ERROR] $user is not logged in. Log in to the desktop, then run this again with -d."
        return 1
    fi
    runuser -u "$user" -- env -i PATH="$PATH" HOME="$home" USER="$user" LANG=C.UTF-8 \
        DISPLAY="${DISPLAY:-:0}" XAUTHORITY="${XAUTHORITY:-$home/.Xauthority}" \
        XDG_RUNTIME_DIR="/run/user/$uid" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" \
        bash -c "$(declare -f apply_desktop_settings); apply_desktop_settings" \
        < /dev/null 2>&1 | tee -a "$LOG_FILE"
}

# --- Arguments and pre-flight checks -----------------------------------------

assume_yes=false
desktop=false
vendor_apps=("${VENDOR_APPS[@]}")
while getopts ':yndh' opt; do
    case $opt in
        y) assume_yes=true ;;
        n) vendor_apps=() ;;
        d) desktop=true ;;
        h) echo "Usage: sudo $0 [-y] [-n] [-d] [package-file]"; exit 0 ;;
        *) die "Unknown option -$OPTARG. Usage: sudo $0 [-y] [-n] [-d] [package-file]" ;;
    esac
done
shift $(( OPTIND - 1 ))

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd) || die "Cannot find the script directory."
package_file=${1:-$script_dir/aptpackages.txt}

(( EUID == 0 )) || die "This script must be run as root. Try again using sudo."
[[ -f $package_file && -r $package_file ]] || die "Package file not found or not readable: $package_file"

# Read the whole list up front, so mistakes are found before anything changes.
packages=()
invalid=()
while IFS= read -r line || [[ -n $line ]]; do
    line=${line%%#*}                    # strip comments
    line=${line//[[:space:]]/ }         # tabs and Windows line endings to spaces
    read -r line <<< "$line"            # trim
    [[ -z $line ]] && continue
    if [[ $line =~ $PACKAGE_REGEX ]]; then
        packages+=("$line")
    else
        invalid+=("$line")
    fi
done < "$package_file"

if (( ${#invalid[@]} > 0 )); then
    printf 'Invalid package name: %q\n' "${invalid[@]}" >&2
    die "Fix the entries above in $package_file (one package per line). Nothing has been changed."
fi
(( ${#packages[@]} > 0 )) || die "No packages listed in $package_file."

system_arch=$(dpkg --print-architecture) || die "Cannot find the system architecture."
work_dir=$(mktemp -d) || die "Cannot create a temporary directory."
trap 'rm -rf -- "$work_dir"' EXIT

vendor_names="none"
if (( ${#vendor_apps[@]} > 0 )); then
    vendor_names=$(printf '%s, ' "${vendor_apps[@]%%|*}")
    vendor_names=${vendor_names%, }
fi

# --- Disclaimer and chance to quit -------------------------------------------

cat << EOF
Kali Linux Additional Package Installer by F1lby

Disclaimer 1: Running this script assumes that all packages are trustworthy, fit
for purpose and free of malicious code. The onus is on you to ensure you are happy
with these packages from a C, I and A perspective.

Disclaimer 2: No warranty is given for any failures of this script.

This will:
  - upgrade the whole system (apt-get full-upgrade)
  - permanently set needrestart to restart services without asking
  - add vendor repositories, and trust their signing keys, for: $vendor_names
  - install those apps, then ${#packages[@]} package(s) from $package_file
  - remove packages that are no longer needed (apt-get autoremove)
EOF
if [[ $desktop == true ]]; then
    echo "  - turn off power saving and the screensaver, and set a black wallpaper, for ${SUDO_USER:-root}"
    echo "    (security note: the screen will NOT lock by itself; lock it by hand when you leave)"
fi
echo

if [[ $assume_yes == false && -t 0 ]]; then
    echo "Press any key within 5 seconds to quit..."
    if read -r -s -n 1 -t 5; then
        echo "Key pressed. Terminating. Nothing has been changed."
        exit 0
    fi
fi

echo "This can take a while. You might want to make yourself a cup of tea....."
echo

# --- System update -----------------------------------------------------------

log "=== Run started: ${#packages[@]} package(s) from $package_file ==="

apt_get update || die "apt-get update failed. Check your network and /etc/apt/sources.list."

# needrestart: restart services automatically rather than prompting. A drop-in
# file leaves the packaged needrestart.conf untouched; delete it to undo this.
if apt_get install needrestart \
    && mkdir -p -- "${NEEDRESTART_DROPIN%/*}" \
    && printf '%s\n' "\$nrconf{restart} = 'a';" > "$NEEDRESTART_DROPIN"; then
    log "[OK] needrestart set to restart services automatically."
else
    log "[WARNING] Could not configure needrestart. Continuing."
fi

# Kali is a rolling release, so full-upgrade is needed rather than upgrade.
if apt_get full-upgrade; then
    log "[OK] System upgraded."
else
    log "[WARNING] System upgrade failed. Continuing with the package installs."
fi

# --- Vendor apps and package installs --------------------------------------------------------

installed=0
skipped=0
unavailable=0
failed=()
confirmed=()    # packages seen to be installed, re-checked at the end

if (( ${#vendor_apps[@]} > 0 )); then
    apt_get install ca-certificates curl gpg || log "[WARNING] Could not install the tools for vendor apps."
fi

for app in ${vendor_apps[@]+"${vendor_apps[@]}"}; do
    IFS='|' read -r name package arches repo key_url fingerprint file keyring <<< "$app"
    if is_installed "$package"; then
        log "[SKIP] $name is already installed."
        skipped=$(( skipped + 1 ))
        confirmed+=("$package")
    elif [[ " $arches " != *" $system_arch "* ]]; then
        log "[SKIP] $name is not available for $system_arch."
        unavailable=$(( unavailable + 1 ))
    elif install_vendor_app "$package" "$repo" "$key_url" "$fingerprint" \
            "$KEYRING_DIR/$keyring.gpg" "$SOURCES_DIR/$file.sources"; then
        log "[SUCCESS] $name installed."
        installed=$(( installed + 1 ))
        is_installed "$package" && confirmed+=("$package")
    else
        log "[ERROR] Failed to install $name."
        failed+=("$package")
    fi
done

for package in "${packages[@]}"; do
    if is_installed "$package"; then
        log "[SKIP] $package is already installed."
        skipped=$(( skipped + 1 ))
        confirmed+=("$package")
    elif install_package "$package"; then
        log "[SUCCESS] $package installed."
        installed=$(( installed + 1 ))
        is_installed "$package" && confirmed+=("$package")
    else
        log "[ERROR] Failed to install $package."
        failed+=("$package")
    fi
done

# --- Desktop settings --------------------------------------------------------

desktop_failed=false
if [[ $desktop == true ]]; then
    if configure_desktop; then
        log "[OK] Power saving and screensaver turned off, wallpaper set to black."
    else
        log "[ERROR] Some desktop settings could not be applied."
        desktop_failed=true
    fi
fi

# --- Clean up and summary ----------------------------------------------------

apt_get autoremove || log "[WARNING] autoremove failed."
apt_get clean || log "[WARNING] clean failed."

# Installing one package can make apt remove another that conflicts with it (for
# example podman-docker removes docker.io), so check that everything is still there.
for package in ${confirmed[@]+"${confirmed[@]}"}; do
    if ! is_installed "$package"; then
        log "[ERROR] $package was installed but then removed, probably by a conflicting package. Search for REMOV in $LOG_FILE."
        failed+=("$package")
    fi
done

echo
log "=== Finished: $installed installed, $skipped already present, $unavailable unavailable, ${#failed[@]} failed or removed ==="
[[ -f /var/run/reboot-required ]] && log "[NOTE] A reboot is required to finish the upgrade."
echo "Full log, including apt output: $LOG_FILE"

if (( ${#failed[@]} > 0 )); then
    log "Failed or removed packages: ${failed[*]}"
fi
if (( ${#failed[@]} > 0 )) || [[ $desktop_failed == true ]]; then
    exit 2
fi

echo "F1lby thanks you for using his code :-) - Have a nice day"
