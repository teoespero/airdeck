#!/usr/bin/env bash
# AirDeck | Author: Teo Espero
# Revision history
# 1.9.0 (2026-12-04) - Mark saved networks in the scan grid and connect
# directly from the selected row using an existing profile when available.
# 1.8.0 (2026-12-04) - Added a network scrollbar and position footer,
# cached the sorted list, and moved Wi-Fi rescans off the input loop.
# 1.7.0 (2026-12-04) - Added in-place dashboard dialogs, security-specific
# row colors, and a clean goodbye screen after restoring the terminal.
# 1.6.0 (2026-12-04) - Install dependencies on startup, add dashboard meters,
# use a password dialog and desktop keyring, forget saved profiles, and
# optionally activate a saved VPN after Wi-Fi sign-in.
# 1.5.0 (2026-12-04) - Read live terminal dimensions, adapt panel layout,
# scroll the network list independently, and add Tab navigation between panels.
# 1.4.0 (2026-12-04) - Added a four-panel dashboard, partial screen updates,
# live Wi-Fi polling, and a background internet speed test.
# 1.3.0 (2026-12-04) - Added channel, band, advertised link rate, and
# a selected-access-point details panel with exact frequency and BSSID.
# 1.2.0 (2026-12-04) - Grouped access points by network name and security,
# added access-point counts and color-coded box panels.
# 1.1.0 (2026-12-04) - Renamed to AirDeck, added separate terminal panels,
# terminal restoration, and an optional startup prompt to forget active Wi-Fi.
# 1.0.0 (2026-12-04) - Initial release with a scan grid, filters, sorting,
# dependency checks, interactive connections, and captive-portal browser launch.

set -u
export LC_MESSAGES=C LC_NUMERIC=C

usage() {
    printf '%s\n' 'AirDeck 1.9.0 by Teo Espero' \
        'Usage: bash wifi-finder.sh [wifi-interface]' \
        'Installs missing dependencies with apt on Ubuntu or Debian.'
}

if [[ ${1-} == --help || ${1-} == -h ]]; then
    usage
    exit 0
fi

if (( BASH_VERSINFO[0] < 4 )) || [[ ! -t 0 || ! -t 1 ]]; then
    printf 'Run this with Bash 4 or newer in an interactive terminal.\n' >&2
    exit 1
fi
if (( $# > 1 )); then
    usage >&2
    exit 2
fi

# Install only packages for commands that are missing. Use the invoking
# user's normal sudo prompt and recheck commands before starting the dashboard.
install_dependencies() {
    local mapping command_name package
    local -A packages=()
    local -a missing=() install=() elevate=()
    local -a dependencies=(
        nmcli:network-manager tput:ncurses-bin xdg-open:xdg-utils
        speedtest-cli:speedtest-cli secret-tool:libsecret-tools
        timeout:coreutils sort:coreutils stty:coreutils mktemp:coreutils
        rm:coreutils rmdir:coreutils id:coreutils
    )
    for mapping in "${dependencies[@]}"; do
        command_name=${mapping%%:*}
        package=${mapping#*:}
        if ! command -v "$command_name" >/dev/null 2>&1; then
            missing+=("$command_name")
            if [[ -z ${packages[$package]-} ]]; then
                install+=("$package")
                packages[$package]=1
            fi
        fi
    done
    # A running Secret Service from another desktop can supply the keyring.
    if ! command -v gnome-keyring-daemon >/dev/null 2>&1 &&
        ! busctl --user status org.freedesktop.secrets >/dev/null 2>&1; then
        install+=(gnome-keyring)
    fi
    (( ${#install[@]} )) || return 0
    if ! command -v apt-get >/dev/null 2>&1; then
        printf 'Install the required packages for your distribution: %s\n' "${install[*]}" >&2
        return 1
    fi
    if (( EUID != 0 )); then
        if ! command -v sudo >/dev/null 2>&1; then
            printf 'Installing dependencies needs sudo: %s\n' "${install[*]}" >&2
            return 1
        fi
        elevate=(sudo)
    fi
    printf 'Installing AirDeck dependencies: %s\n' "${install[*]}"
    if ! "${elevate[@]}" apt-get update || ! "${elevate[@]}" apt-get install -y -- "${install[@]}"; then
        printf 'Dependency installation failed. AirDeck could not start.\n' >&2
        return 1
    fi
    hash -r
    for command_name in "${missing[@]}"; do
        if ! command -v "$command_name" >/dev/null 2>&1; then
            printf 'Required command is still missing: %s\n' "$command_name" >&2
            return 1
        fi
    done
}

install_dependencies || exit 1

if ! devices=$(nmcli --terse --escape no --fields DEVICE,TYPE,STATE device status); then
    printf 'Could not read devices from NetworkManager.\n' >&2
    exit 1
fi
adapter=''
while IFS=: read -r device type state; do
    [[ $type == wifi && $state != unmanaged ]] || continue
    [[ -z ${1-} || $device == "$1" ]] || continue
    adapter=$device
    break
done <<< "$devices"
if [[ -z $adapter ]]; then
    printf 'No matching Wi-Fi adapter is managed by NetworkManager.\n' >&2
    exit 1
fi
if [[ $(nmcli radio wifi) != enabled ]]; then
    printf 'Wi-Fi is off. Turn it on in system settings or run nmcli radio wifi on.\n' >&2
    exit 1
fi

# Treat SSIDs as display text. Strip control characters and dialog markup escapes.
display_text() {
    local value=${1//[[:cntrl:]]/?}
    printf '%s' "${value//\\/?}"
}

portal_url() {
    local uri=''
    # Prefer the same HTTP endpoint NetworkManager uses for its connectivity check.
    if command -v busctl >/dev/null 2>&1; then
        uri=$(busctl --system get-property org.freedesktop.NetworkManager \
            /org/freedesktop/NetworkManager org.freedesktop.NetworkManager \
            ConnectivityCheckUri 2>/dev/null) || uri=''
        uri=${uri#s \"}
        uri=${uri%\"}
    fi
    if [[ $uri == http://* ]]; then
        printf '%s' "$uri"
    else
        printf '%s' 'http://neverssl.com/'
    fi
}

open_portal() {
    local url
    url=$(portal_url)
    if xdg-open "$url" >/dev/null 2>&1; then
        status='Sent the sign-in page to your default browser.'
    else
        status="Browser could not open. Try $url"
    fi
}

check_portal() {
    local overall per_device
    overall=$(nmcli --wait 12 networking connectivity check 2>/dev/null) || overall=unknown
    # An Ethernet or VPN connection can mask a Wi-Fi portal in the global result.
    per_device=$(nmcli --get-values GENERAL.IP4-CONNECTIVITY,GENERAL.IP6-CONNECTIVITY \
        device show "$adapter" 2>/dev/null) || per_device=''
    portal_pending=no
    if [[ $overall == portal || $per_device =~ (^|[[:space:]])2([[:space:]]|$) ]]; then
        portal_pending=yes
        open_portal
    else
        status="Wi-Fi connected. System internet check: $overall."
    fi
}

# Only AirDeck's own WPA-Personal profiles use this keyring namespace. Existing
# system profiles are left available for enterprise and other network types.
wifi_key_management() {
    case $1 in
        *802.1X*|*EAP*) return 1 ;;
        *WPA3*WPA2*|*WPA2*WPA3*|*WPA2*|*WPA1*|WPA) printf 'wpa-psk' ;;
        *WPA3*) printf 'sae' ;;
        *) return 1 ;;
    esac
}

keyring_lookup() {
    secret-tool lookup application AirDeck profile "$1" </dev/null 2>/dev/null
}

activate_personal() {
    # A pipe supplies nmcli's password file. No temporary plaintext file or
    # password in a process argument is needed.
    printf '802-11-wireless-security.psk:%s\n' "$3" |
        nmcli --wait 30 connection up uuid "$1" ifname "$adapter" ap "$2" \
            passwd-file /dev/stdin >/dev/null 2>&1
}

connect_personal() {
    local bssid=$1 label=$2 ssid=$3 key_mgmt=$4 uuid password profile user
    # Tracing would print shell expansions containing secrets.
    set +x
    profile="AirDeck [$adapter/$key_mgmt] $ssid"
    uuid=$(nmcli --get-values connection.uuid connection show id "$profile" 2>/dev/null) || uuid=''
    if [[ -z $uuid ]]; then
        user=$(id -un) || return 1
        if ! nmcli connection add type wifi ifname "$adapter" con-name "$profile" ssid "$ssid" \
            connection.permissions "user:$user" connection.autoconnect no \
            802-11-wireless-security.key-mgmt "$key_mgmt" \
            802-11-wireless-security.psk-flags 2 >/dev/null 2>&1; then
            status="Could not create a profile for $label."
            return 1
        fi
        uuid=$(nmcli --get-values connection.uuid connection show id "$profile" 2>/dev/null) || uuid=''
    fi
    if [[ ! $uuid =~ ^[[:xdigit:]-]{36}$ ]]; then
        status="Could not identify the profile for $label."
        return 1
    fi
    local flags
    flags=$(nmcli --get-values 802-11-wireless-security.psk-flags connection show uuid "$uuid" 2>/dev/null) || flags=''
    if [[ ! $flags =~ ^2([[:space:]]|$) ]]; then
        status='This profile is not set up for keyring-only password storage.'
        return 1
    fi
    if password=$(keyring_lookup "$uuid") && [[ -n $password ]]; then
        if activate_personal "$uuid" "$bssid" "$password"; then return 0; fi
    fi
    if ! show_modal password 'Wi-Fi password' "Enter the password for $label"; then
        status='Connection cancelled.'
        return 1
    fi
    password=$modal_value
    modal_value=''
    if ! activate_personal "$uuid" "$bssid" "$password"; then
        status="Could not connect to $label. Check the password and try again."
        return 1
    fi
    if ! printf '%s' "$password" | secret-tool store --label="AirDeck Wi-Fi: $label" \
        application AirDeck profile "$uuid" >/dev/null 2>&1; then
        keyring_warning=' Password could not be saved in the desktop keyring.'
    fi
}

# Use existing NetworkManager profiles. Standard VPNs can be attached to the
# Wi-Fi device; WireGuard activates its own interface.
choose_vpn() {
    local uuid type name selection
    local -a options=(none 'Connect without starting a VPN')
    local -A names=() types=()
    vpn_uuid='' vpn_type='' vpn_name='' vpn_state='' vpn_started=no
    while IFS=: read -r uuid type name; do
        [[ $type == vpn || $type == wireguard ]] || continue
        [[ $uuid =~ ^[[:xdigit:]-]{36}$ ]] || continue
        name=$(display_text "$name")
        options+=("$uuid" "$name ($type)")
        names[$uuid]=$name
        types[$uuid]=$type
    done < <(nmcli --terse --escape no --fields UUID,TYPE,NAME connection show)
    (( ${#options[@]} > 2 )) || return 0
    show_modal menu 'VPN after Wi-Fi connects' \
        'Choose a saved VPN profile or continue without one.' "${options[@]}" || return 1
    selection=$modal_value
    [[ $selection != none ]] || return 0
    [[ -n ${types[$selection]-} ]] || return 1
    vpn_uuid=$selection
    vpn_type=${types[$selection]}
    vpn_name=${names[$selection]}
    vpn_state='Selected'
}

start_selected_vpn() {
    [[ -n $vpn_uuid ]] || return 0
    [[ $vpn_started == no ]] || return 0
    local -a bind=()
    if [[ $vpn_type == vpn ]]; then bind=(ifname "$adapter"); fi
    vpn_state='Starting'
    draw_screen
    if nmcli --wait 30 connection up uuid "$vpn_uuid" "${bind[@]}" >/dev/null 2>&1; then
        vpn_started=yes
        vpn_state='Connected'
    else
        vpn_state='Failed'
        test_status='VPN failed. Check the saved VPN profile.'
        status="Could not start $vpn_name."
        return 1
    fi
}

connect_network() {
    local bssid=$1 label=$2 active=$3 security=$4 direct=$5 key_mgmt keyring_warning=''
    local saved_uuid native_uuid
    if [[ $active != '*' && $direct != yes ]] && ! show_modal confirm 'Connect to Wi-Fi' \
        "Connect to $label on $adapter?"; then return 0; fi
    if ! choose_vpn; then status='Connection cancelled.'; return 0; fi
    if [[ $active == '*' ]]; then
        check_portal
        auto_test=yes
        return
    fi
    status="Connecting to $label on $adapter..."
    draw_screen
    find_saved_network "${raw_names[$bssid]}" "$security"
    if [[ -n $native_uuid ]] && nmcli --wait 8 connection up uuid "$native_uuid" \
        ifname "$adapter" ap "$bssid" >/dev/null 2>&1; then
        :
    elif key_mgmt=$(wifi_key_management "$security"); then
        if ! connect_personal "$bssid" "$label" "${raw_names[$bssid]}" "$key_mgmt"; then
            vpn_uuid='' vpn_state=''
            return
        fi
    elif ! nmcli --wait 30 device wifi connect "$bssid" ifname "$adapter" >/dev/null 2>&1; then
        status="Could not connect to $label. Check its settings in NetworkManager."
        vpn_uuid='' vpn_state=''
        return
    fi
    live_ip=--
    check_portal
    status+=$keyring_warning
    refresh=no
    auto_test=yes
}

forget_profile() {
    local uuid=$1 label=$2
    if nmcli --wait 15 connection delete uuid "$uuid" >/dev/null 2>&1; then
        secret-tool clear application AirDeck profile "$uuid" </dev/null >/dev/null 2>&1 || :
        status="Deleted the saved profile for $label."
        refresh=no
    else
        status="Could not delete the saved profile for $label."
    fi
}

forget_selected() {
    local ssid=$1 label=$2 uuid profile_ssid profile_name type choice
    local -a profiles=()
    while IFS=: read -r uuid type; do
        [[ $type == 802-11-wireless || $type == wifi ]] || continue
        [[ $uuid =~ ^[[:xdigit:]-]{36}$ ]] || continue
        profile_ssid=$(nmcli --terse --escape no --get-values 802-11-wireless.ssid \
            connection show uuid "$uuid" 2>/dev/null) || continue
        [[ $profile_ssid == "$ssid" ]] || continue
        profile_name=$(nmcli --get-values connection.id connection show uuid "$uuid" 2>/dev/null) || profile_name=$uuid
        profiles+=("$uuid" "$(display_text "$profile_name")")
    done < <(nmcli --terse --escape no --fields UUID,TYPE connection show)
    case ${#profiles[@]} in
        0) status="No saved profile for $label."; return ;;
        2) choice=${profiles[0]} ;;
        *)
            show_modal menu 'Saved Wi-Fi profiles' \
                "Choose which profile to forget for $label" "${profiles[@]}" || return
            choice=$modal_value ;;
    esac
    if show_modal confirm 'Forget Wi-Fi' \
        "Delete the saved profile for $label and disconnect if active?"; then
        forget_profile "$choice" "$label"
    fi
}

# Only offer to delete the profile active on this adapter. UUIDs distinguish
# profiles even when their names are identical.
active_profile() {
    local uuid device profiles
    profiles=$(nmcli --terse --escape no --fields UUID,DEVICE connection show --active) || return 1
    while IFS=: read -r uuid device; do
        if [[ $device == "$adapter" && $uuid =~ ^[[:xdigit:]-]{36}$ ]]; then
            printf '%s' "$uuid"
            return
        fi
    done <<< "$profiles"
}

forget_on_load() {
    local uuid label
    uuid=$(active_profile) || return
    [[ -n $uuid ]] || return
    label=$(nmcli --get-values connection.id connection show uuid "$uuid") || label=$uuid
    label=$(display_text "$label")
    show_modal confirm 'Forget active Wi-Fi?' \
        "Forget $label? This disconnects Wi-Fi and deletes the saved profile." || return 0
    if [[ $(active_profile) != "$uuid" ]]; then
        status='The active Wi-Fi profile changed. No profile was deleted.'
    else
        forget_profile "$uuid" "$label"
    fi
}

# Work on the alternate screen and restore terminal attributes on every exit path.
# Use the terminal palette and reverse video for the selected row.
enter_screen=$(tput smcup) && leave_screen=$(tput rmcup) &&
    normal=$(tput sgr0) && highlight=$(tput rev) || {
    printf 'AirDeck needs a terminal with alternate-screen support.\n' >&2
    exit 1
}
restore_screen() {
    stop_speed_test
    if [[ -n $scan_pid ]]; then
        kill "$scan_pid" 2>/dev/null || :
        wait "$scan_pid" 2>/dev/null || :
    fi
    if [[ -n $known_pid ]]; then
        kill "$known_pid" 2>/dev/null || :
        wait "$known_pid" 2>/dev/null || :
    fi
    if [[ -n $scan_dir ]]; then rm -f -- "$scan_dir/list" "$scan_dir/profiles"; rmdir -- "$scan_dir"; fi
    if [[ -n $test_dir ]]; then rm -f -- "$test_dir/result"; rmdir -- "$test_dir"; fi
    stty "$terminal_state"
    printf '%s%s%s' "$normal" "$leave_screen" "$cursor_show"
    tput home; tput ed
    printf 'Goodbye from AirDeck!\n'
}

# Query the terminal palette once. Monochrome terminals still get text labels.
accent='' open_color='' secured_color='' active_color='' legacy_color='' wep_color='' enterprise_color=''
if (( $(tput colors 2>/dev/null || printf 0) >= 8 )); then
    accent=$(tput setaf 4)
    open_color=$(tput setaf 3)
    secured_color=$(tput setaf 6)
    active_color=$(tput setaf 2)
    legacy_color=$(tput setaf 5)
    wep_color=$(tput setaf 1)
    enterprise_color=$(tput setaf 4)
fi

wifi_band() {
    local mhz=${1%% *}
    band='-'
    if [[ ! $mhz =~ ^[0-9]{4,5}$ ]]; then return; fi
    mhz=$((10#$mhz))
    case $mhz in
        24[0-9][0-9]) band=2.4G ;;
        50[0-9][0-9]|5[1-8][0-9][0-9]|59[0-2][0-9]) band=5G ;;
        59[3-9][0-9]|6[0-9][0-9][0-9]|7[01][0-9][0-9]) band=6G ;;
        5[7-9][0-9][0-9][0-9]|6[0-9][0-9][0-9][0-9]|70[0-9][0-9][0-9]) band=60G ;;
        *) band='-' ;;
    esac
}

# The frame cache avoids clearing the screen or repainting unchanged rows.
# Build both columns in memory, then write every changed line in one batch.
fit_panel() {
    local rail=${4-} value
    local inner=$(($1 - 4 - ${#rail}))
    value=${2:0:inner}
    printf -v panel '%s│%s %s%s%*s%s%s%s │%s' "$accent" "$normal" "${3-}" \
        "$value" "$((inner - ${#value}))" '' "$normal" "$accent" "$rail" "$normal"
}

panel_border() {
    local bar
    printf -v bar '%*s' "$(($1 - 2))" ''
    printf -v panel '%s%s%s%s%s' "$accent" "$2" "${bar// /─}" "$3" "$normal"
}

set_network_line() {
    local index=$1 color marker signal label security bssid active channel frequency rate ap_count band
    local known="…" saved_uuid native_uuid
    IFS=$'\t' read -r signal label security bssid active channel frequency rate ap_count <<< "${rows[index]}"
    marker=' '
    if [[ $known_loaded == yes ]]; then
        known=New
        find_saved_network "${raw_names[$bssid]}" "$security"
        if [[ -n $saved_uuid ]]; then known=Known; fi
    fi
    if [[ $known_loaded == error ]]; then known='?'; fi
    if [[ $active == '*' ]]; then known=Known; fi
    case $security in
        Open) color=$open_color ;;
        *WEP*) color=$wep_color ;;
        *802.1X*|*EAP*|*OWE*) color=$enterprise_color ;;
        *WPA3*) color=$active_color ;;
        *WPA2*) color=$secured_color ;;
        *WPA*) color=$legacy_color ;;
        *) color=$normal ;;
    esac
    if [[ $active == '*' ]]; then marker='*'; fi
    if (( index == selected )); then marker='>'; color+=$highlight; fi
    label=${label:0:name_width}
    if (( compact )); then
        printf -v network_text '%s %s%*s %-5s %4s %3s %-10.10s %3s' \
            "$marker" "$label" "$((name_width - ${#label}))" '' "$known" "$signal%" "$channel" "$security" "$ap_count"
    else
        wifi_band "$frequency"
        printf -v network_text '%s %s%*s %-5s %4s %3s %5s %6s %-10.10s %3s' \
            "$marker" "$label" "$((name_width - ${#label}))" '' "$known" "$signal%" \
            "$channel" "$band" "${rate%% *}" "$security" "$ap_count"
    fi
    network_color=$color
}

network_header() {
    if (( compact )); then
        printf -v network_text '  %-*s %-5s %4s %3s %-10s %3s' "$name_width" 'Network' 'Saved' 'Sig%' 'Ch' 'Security' 'APs'
    else
        printf -v network_text '  %-*s %-5s %4s %3s %5s %6s %-10s %3s' "$name_width" 'Network' 'Saved' 'Sig%' 'Ch' 'Band' 'Mb/s¹' 'Security' 'APs'
    fi
}

# Keep the selection visible without jumping a full page at each boundary.
set_viewport() {
    local last_top=$((${#rows[@]} - list_visible))
    if (( last_top < 0 )); then last_top=0; fi
    if (( list_top > last_top )); then list_top=$last_top; fi
    if (( selected < list_top )); then
        list_top=$selected
    elif (( selected >= list_top + list_visible )); then
        list_top=$((selected - list_visible + 1))
    fi
    local end=$((list_top + list_visible))
    if (( end > ${#rows[@]} )); then end=${#rows[@]}; fi
    list_range="0 / 0"
    list_position="0/0"
    thumb_size=0 thumb_start=0
    if (( end )); then
        list_range="$((list_top + 1))–$end / ${#rows[@]}"
        list_position="$((selected + 1))/${#rows[@]}"
    fi
    if (( last_top )); then
        thumb_size=$((list_visible * list_visible / ${#rows[@]}))
        if (( thumb_size == 0 )); then thumb_size=1; fi
        thumb_start=$(((list_top * (list_visible - thumb_size) + last_top / 2) / last_top))
    fi
}

fit_network_row() {
    local offset=$1 index=$((list_top + $1)) rail=''
    network_text='' network_color=''
    if (( index < ${#rows[@]} )); then set_network_line "$index"; fi
    if (( thumb_size )); then
        rail='░'
        if (( offset >= thumb_start && offset < thumb_start + thumb_size )); then rail='█'; fi
    fi
    fit_panel "$left" "$network_text" "$network_color" "$rail"
}

move_selection() {
    local target=$1
    if (( ! ${#rows[@]} )); then selected=0; return; fi
    if (( target < 0 )); then target=0; fi
    if (( target >= ${#rows[@]} )); then target=$((${#rows[@]} - 1)); fi
    selected=$target
}

# Signal is a measured percentage. Speedtest-cli only supplies final values,
# so show a moving indicator with elapsed time during the test.
signal_meter() {
    local value=${live_signal%%%} fill=0 bar rest
    if [[ $value =~ ^[0-9]{1,3}$ ]]; then
        value=$((10#$value))
        if (( value > 100 )); then value=100; fi
        fill=$((value * 10 / 100))
    fi
    printf -v bar '%*s' "$fill" ''
    printf -v rest '%*s' "$((10 - fill))" ''
    printf '[%s%s] %s' "${bar// /█}" "${rest// /░}" "$live_signal"
}

speed_meter() {
    local position bar rest elapsed
    if [[ -n $test_pid ]]; then
        elapsed=$((SECONDS - test_started))
        position=$((elapsed % 8))
        printf -v bar '%*s' "$position" ''
        printf -v rest '%*s' "$((7 - position))" ''
        printf '[%s███%s] %ss running' "${bar// /░}" "${rest// /░}" "$elapsed"
    elif [[ -n $test_down && -n $test_up ]]; then
        printf '[██████████] Complete'
    else
        printf '[░░░░░░░░░░] Idle'
    fi
}

draw_screen() {
    local width height left right top i index line color panel compact=0 short=0 frame_out=''
    local name_width network_text network_color thumb_size thumb_start list_position band detail_signal detail_label detail_security
    local detail_bssid detail_active detail_channel detail_frequency detail_rate detail_aps
    local signal_bar test_bar
    signal_bar=$(signal_meter)
    test_bar=$(speed_meter)
    local network_title='NEARBY NETWORKS' detail_title='SELECTED NETWORK'
    local test_title='INTERNET SPEED TEST' monitor_title='LIVE WI-FI MONITOR'
    local -a frame=() details=() test_lines=() monitor_lines=()
    case $focus in
        0) network_title="● $network_title" ;;
        1) detail_title="● $detail_title" ;;
        2) test_title="● $test_title" ;;
        3) monitor_title="● $monitor_title" ;;
    esac
    read_screen_size
    if [[ ${last_geometry-} != "$width:$height" ]]; then
        previous_frame=()
        frame_out=$'\e[H\e[J'
        last_geometry="$width:$height"
    fi
    if (( width < 48 || height < 18 )); then
        frame=('Resize to at least 48 columns by 18 rows.' 'Q Quit')
    else
        frame+=("${accent} AirDeck 1.9.0${normal}  |  $adapter")
        details=("$detail_title")
        if (( ${#rows[@]} )); then
            IFS=$'\t' read -r detail_signal detail_label detail_security detail_bssid detail_active \
                detail_channel detail_frequency detail_rate detail_aps <<< "${rows[selected]}"
            wifi_band "$detail_frequency"
            details+=("$detail_label" "Security: $detail_security   Signal: $detail_signal%" \
                "Channel: $detail_channel   Band: $band" \
                "Frequency: $detail_frequency" "Advertised rate: $detail_rate" \
                "Access point: $detail_bssid   APs: $detail_aps" 'Enter or C to connect   G Forget')
            if [[ -n $vpn_state ]]; then details+=("VPN: $vpn_state – $vpn_name"); fi
        else
            details+=('Select a nearby network to connect.')
        fi
        test_lines=("$test_title" "$test_bar" "$test_status" "$test_ping" "$test_down" "$test_up")
        monitor_lines=("$monitor_title" "Network: $live_name" "$signal_bar  Ch $live_channel" \
            "Access point: $live_bssid" "IPv4: $live_ip" "Advertised: $live_rate")
        if (( width >= 84 && height >= 24 )); then
            left=$(( (width - 2) * 58 / 100 ))
            right=$((width - 2 - left))
            top=$((height - 13))
            name_width=$((left - 49))
            if (( name_width < 16 )); then
                compact=1
                name_width=$((left - 36))
            fi
            list_visible=$((top - 3))
            set_viewport
            if (( thumb_size )); then ((name_width--)); fi
            panel_border "$left" '┌' '┐'; line=$panel
            panel_border "$right" '┌' '┐'; frame+=("$line $panel")
            for ((i = 0; i < top; i++)); do
                case $i in
                    0) fit_panel "$left" "$network_title   $list_range   $filter / $sort_by" "$accent" ;;
                    1) network_header; fit_panel "$left" "$network_text" "$accent" ;;
                    "$((top - 1))") fit_panel "$left" "$list_position  ↑↓ PgUp/Dn Home/End Enter Connect" "$accent" ;;
                    *) fit_network_row "$((i - 2))" ;;
                esac
                line=$panel
                color=$normal
                if (( i == 0 )); then color=$accent; fi
                fit_panel "$right" "${details[i]-}" "$color"
                frame+=("$line $panel")
            done
            panel_border "$left" '└' '┘'; line=$panel
            panel_border "$right" '└' '┘'; frame+=("$line $panel")
            panel_border "$left" '┌' '┐'; line=$panel
            panel_border "$right" '┌' '┐'; frame+=("$line $panel")
            for ((i = 0; i < 6; i++)); do
                color=$normal
                if (( i == 0 )); then color=$accent; fi
                fit_panel "$left" "${test_lines[i]}" "$color"; line=$panel
                fit_panel "$right" "${monitor_lines[i]}" "$color"; frame+=("$line $panel")
            done
            panel_border "$left" '└' '┘'; line=$panel
            panel_border "$right" '└' '┘'; frame+=("$line $panel")
        else
            # Stack the panels on a narrow terminal and page the network list.
            left=$((width - 1))
            name_width=$((left - 49))
            if (( name_width < 16 )); then
                compact=1
                name_width=$((left - 36))
            fi
            list_visible=$((height - 23))
            if (( height < 24 )); then
                short=1
                list_visible=$((height - 17))
            fi
            set_viewport
            if (( thumb_size )); then ((name_width--)); fi
            panel_border "$left" '┌' '┐'; frame+=("$panel")
            fit_panel "$left" "$network_title   $list_range   $filter / $sort_by" "$accent"; frame+=("$panel")
            network_header
            fit_panel "$left" "$network_text"; frame+=("$panel")
            for ((i = 0; i < list_visible; i++)); do
                fit_network_row "$i"; frame+=("$panel")
            done
            fit_panel "$left" "$list_position  ↑↓ PgUp/Dn Home/End Enter Connect" "$accent"; frame+=("$panel")
            panel_border "$left" '├' '┤'; frame+=("$panel")
            if (( short )); then
                fit_panel "$left" "${details[0]}  ${details[1]-}" "$accent"; frame+=("$panel")
                fit_panel "$left" "${details[3]-}   Enter or C to connect"; frame+=("$panel")
                panel_border "$left" '├' '┤'; frame+=("$panel")
                fit_panel "$left" "${test_lines[0]}  $test_bar" "$accent"; frame+=("$panel")
                line=$test_status
                if [[ -n $test_down ]]; then line="$test_down / $test_up / $test_ping"; fi
                fit_panel "$left" "$line"; frame+=("$panel")
                panel_border "$left" '├' '┤'; frame+=("$panel")
                fit_panel "$left" "${monitor_lines[0]}" "$accent"; frame+=("$panel")
                fit_panel "$left" "$signal_bar  $live_name"; frame+=("$panel")
            else
                for line in "${details[0]}" "${details[1]-}" "${details[2]-}" "${details[3]-}" "${details[5]-}" 'Enter or C to connect'; do
                    fit_panel "$left" "$line"; frame+=("$panel")
                done
                panel_border "$left" '├' '┤'; frame+=("$panel")
                for line in "${test_lines[0]}  $test_bar" "$test_status" "${test_ping:-Ping: --}   ${test_down:-Down: --}   ${test_up:-Up: --}"; do
                    fit_panel "$left" "$line"; frame+=("$panel")
                done
                panel_border "$left" '├' '┤'; frame+=("$panel")
                for line in "${monitor_lines[0]}" "${monitor_lines[1]}" "${monitor_lines[2]}   IPv4: $live_ip"; do
                    fit_panel "$left" "$line"; frame+=("$panel")
                done
            fi
            panel_border "$left" '└' '┘'; frame+=("$panel")
        fi
        if (( width < 70 )); then
            frame+=(' Tab Focus  ↑↓  Enter Act  G Forget  Q Quit')
        else
            frame+=(' Tab Focus  ↑↓ PgUp/PgDn  Enter Act  G Forget  R Scan  T Test  Q Quit')
        fi
        if [[ -n $scan_pid ]]; then
            frame+=(' Scanning nearby Wi-Fi…')
        else
            frame+=(" ¹ Advertised rate | $status")
        fi
    fi
    for ((i = 0; i < height && (i < ${#frame[@]} || i < ${#previous_frame[@]}); i++)); do
        line=${frame[i]-}
        # Clip footer messages, which are plain text, on narrow terminals.
        if [[ $line == ' '* && $line != *$'\e'* ]]; then line=${line:0:width-1}; frame[i]=$line; fi
        if [[ $line != "${previous_frame[i]-}" ]]; then
            printf -v frame_out '%s\e[%d;1H%s\e[K' "$frame_out" "$((i + 1))" "$line"
        fi
    done
    previous_frame=("${frame[@]}")
    printf '%s' "$frame_out"
}

read_screen_size() {
    width='' height=''
    read -r height width < <(stty size)
    if [[ ! $width =~ ^[1-9][0-9]*$ || ! $height =~ ^[1-9][0-9]*$ ]]; then
        width=$(tput cols)
        height=$(tput lines)
    fi
}

# Draw an in-place modal in the same alternate screen as the dashboard.
# Invalidate only the covered rows when closing so the dashboard fills them in.
show_modal() {
    local mode=$1 title=$2 prompt=$3 width height box_width content_width top column
    local point=0 first=0 visible count index line color output char tail result=1
    local secret='' mask='' geometry='' marker footer
    local -a choices=() lines=() wrapped=()
    shift 3
    choices=("$@")
    modal_value=''
    while :; do
        read_screen_size
        if (( width < 32 || height < 10 )); then break; fi
        if [[ $geometry != "$width:$height" ]]; then
            geometry="$width:$height"
            draw_screen
        fi
        box_width=$((width - 4))
        if (( box_width > 64 )); then box_width=64; fi
        content_width=$((box_width - 4))
        column=$(((width - box_width) / 2 + 1))
        wrapped=()
        for ((index = 0; index < ${#prompt}; index += content_width)); do
            wrapped+=("${prompt:index:content_width}")
        done
        lines=("$title" "${wrapped[@]}" '')
        case $mode in
            confirm)
                if (( point == 1 )); then
                    lines+=('[ Yes ]     No')
                else
                    lines+=('  Yes     [ No ]')
                fi
                footer='Tab or arrows to choose   Enter to confirm'
                ;;
            password)
                printf -v mask '%*s' "${#secret}" ''
                mask=${mask// /•}
                if (( ${#mask} >= content_width )); then mask=${mask: -content_width+1}; fi
                lines+=("$mask▏")
                footer='Enter to connect   Esc to cancel'
                ;;
            menu)
                count=$((${#choices[@]} / 2))
                visible=$((height - ${#lines[@]} - 5))
                if (( visible > 7 )); then visible=7; fi
                if (( visible < 1 )); then visible=1; fi
                if (( point < first )); then first=$point; fi
                if (( point >= first + visible )); then first=$((point - visible + 1)); fi
                for ((index = first; index < first + visible && index < count; index++)); do
                    marker=' '
                    if (( index == point )); then marker='›'; fi
                    lines+=("$marker ${choices[index * 2 + 1]}")
                done
                footer='↑↓ to choose   Enter to select   Esc to cancel'
                ;;
        esac
        lines+=('' "$footer")
        top=$(((height - ${#lines[@]} - 2) / 2 + 1))
        panel_border "$box_width" '┌' '┐'
        printf -v output '\e[%d;%dH%s' "$top" "$column" "$panel"
        previous_frame[top-1]=''
        for index in "${!lines[@]}"; do
            line=${lines[index]}
            color=$normal
            if (( index == 0 )); then color=$accent
            elif [[ $line == '› '* || $line == *'▏' ]]; then color=$highlight; fi
            fit_panel "$box_width" "$line" "$color"
            printf -v output '%s\e[%d;%dH%s' "$output" "$((top + index + 1))" "$column" "$panel"
            previous_frame[top+index]=''
        done
        panel_border "$box_width" '└' '┘'
        printf '%s\e[%d;%dH%s' "$output" "$((top + ${#lines[@]} + 1))" "$column" "$panel"
        previous_frame[top+${#lines[@]}]=''

        # Idle input leaves the box alone. A resize repaints the backdrop.
        while :; do
            IFS= read -rsn1 -t 1 char
            local input_status=$?
            if (( input_status == 0 )); then break; fi
            if (( input_status <= 128 )); then return 1; fi
            read_screen_size
            if [[ $geometry != "$width:$height" ]]; then char=resize; break; fi
        done
        case $char in
            resize) continue ;;
            $'\e')
                IFS= read -rsn2 -t 0.12 tail || break
                case $tail in
                    '[A'|'OA'|'[D'|'OD') char=up ;;
                    '[B'|'OB'|'[C'|'OC'|'[Z') char=down ;;
                    *) continue ;;
                esac
                if [[ $mode == password ]]; then continue; fi
                ;;
        esac
        case $mode in
            confirm)
                case $char in
                    y|Y) result=0; break ;;
                    n|N) break ;;
                    up|down|$'\t') point=$((1 - point)) ;;
                    '') result=$((1 - point)); break ;;
                esac ;;
            password)
                case $char in
                    '') if [[ -n $secret ]]; then modal_value=$secret; result=0; break; fi ;;
                    $'\x7f'|$'\b') secret=${secret%?} ;;
                    [[:cntrl:]]) ;;
                    *) secret+=$char ;;
                esac ;;
            menu)
                case $char in
                    up|k) if (( point > 0 )); then ((point--)); fi ;;
                    down|j|$'\t') if (( point + 1 < count )); then ((point++)); fi ;;
                    '') modal_value=${choices[point * 2]}; result=0; break ;;
                esac ;;
        esac
    done
    return "$result"
}

poll_wifi() {
    local line snapshot old_network=$live_name old_ip=$live_ip
    live_name='Disconnected' live_signal='--' live_channel='--' live_bssid='--' live_rate='--' live_ip='--'
    snapshot=$(nmcli --wait 2 --terse --escape no --fields "$scan_fields" \
        device wifi list ifname "$adapter" --rescan no 2>/dev/null) || snapshot=''
    while IFS= read -r line; do
        [[ $line =~ ^$access_point$ && ${BASH_REMATCH[3]} == '*' ]] || continue
        live_bssid=${BASH_REMATCH[1]}
        live_signal="${BASH_REMATCH[4]}%"
        live_channel=${BASH_REMATCH[6]}
        live_rate=${BASH_REMATCH[8]}
        live_name=${BASH_REMATCH[9]:-(hidden network)}
        live_name=$(display_text "$live_name")
        live_ip=$(nmcli --wait 2 --get-values IP4.ADDRESS device show "$adapter" 2>/dev/null) || live_ip=''
        live_ip=${live_ip%%$'\n'*}
        live_ip=${live_ip%%/*}
        if [[ ! $live_ip =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]]; then live_ip='--'; fi
        break
    done <<< "$snapshot"
    if [[ $old_ip != -- && ( $live_ip != "$old_ip" || $live_name != "$old_network" ) ]]; then
        stop_speed_test
        portal_pending=no
        vpn_uuid='' vpn_state='' vpn_started=no
        test_ping='' test_down='' test_up=''
        test_status='Connection changed. Press T to test.'
    fi
    if [[ $portal_pending == yes && $live_ip != -- ]]; then
        local connectivity
        connectivity=$(nmcli --wait 2 --get-values GENERAL.IP4-CONNECTIVITY \
            device show "$adapter" 2>/dev/null) || connectivity=''
        if [[ $connectivity =~ ^4([[:space:]]|$) ]]; then
            portal_pending=no
            auto_test=no
            if start_selected_vpn; then start_speed_test; fi
        fi
    fi
    next_poll=$((SECONDS + 3))
}

stop_speed_test() {
    if [[ -n $test_pid ]]; then
        kill "$test_pid" 2>/dev/null || :
        wait "$test_pid" 2>/dev/null || :
        test_pid=''
    fi
}

start_speed_test() {
    [[ -z $test_pid ]] || return 0
    if ! command -v speedtest-cli >/dev/null 2>&1; then
        test_status='Install with: sudo apt install speedtest-cli'
        return
    fi
    if [[ $portal_pending == yes ]]; then
        test_status='Waiting for browser sign-in...'
        return
    fi
    if [[ $live_ip == -- ]]; then
        test_status='Connect to Wi-Fi and obtain an IPv4 address first.'
        return
    fi
    if [[ -n $vpn_uuid && $vpn_started == no ]]; then
        if ! start_selected_vpn; then return; fi
    fi
    if [[ ! -d $test_dir ]]; then
        test_dir=$(mktemp -d) || { test_status='Could not create a test workspace.'; return; }
    fi
    test_ping='' test_down='' test_up=''
    test_status="Testing $live_name..."
    # Keep VPN path selection under normal system routing when a VPN was chosen.
    local -a source=(--source "$live_ip")
    if [[ $vpn_started == yes ]]; then source=(); fi
    timeout -k 2 75 speedtest-cli --simple --secure "${source[@]}" \
        >"$test_dir/result" 2>&1 </dev/null &
    test_pid=$!
    test_started=$SECONDS
}

poll_speed_test() {
    local line error=''
    [[ -n $test_pid ]] || return 0
    kill -0 "$test_pid" 2>/dev/null && return 0
    if wait "$test_pid"; then
        while IFS= read -r line; do
            case $line in
                'Ping: '*) test_ping=$(display_text "$line") ;;
                'Download: '*) test_down="Down: $(display_text "${line#Download: }")" ;;
                'Upload: '*) test_up="Up: $(display_text "${line#Upload: }")" ;;
            esac
        done < "$test_dir/result"
        test_status='Test complete.'
    else
        IFS= read -r error < "$test_dir/result" || :
        test_status="Test failed. $(display_text "$error")"
    fi
    test_pid=''
}

filter=all
sort_by=signal
status='Select a network and press Enter.'
refresh=yes
focus=0 selected=0 list_top=0 list_visible=1 list_range=''
scan='' scan_pid='' scan_dir='' rebuild=no
known_pid='' known_refresh=yes known_loaded=no
declare -A known_profiles=() native_profiles=()
declare -A raw_names=()
previous_frame=()
test_started=0 test_dir='' test_pid='' test_ping='' test_down='' test_up=''
test_status='Connect to Wi-Fi, then press T.'
if ! command -v speedtest-cli >/dev/null 2>&1; then
    test_status='Install with: sudo apt install speedtest-cli'
fi
live_name='Disconnected' live_signal='--' live_channel='--' live_bssid='--' live_rate='--' live_ip='--'
next_poll=0 auto_test=no portal_pending=no
vpn_uuid='' vpn_type='' vpn_name='' vpn_state='' vpn_started=no
cursor_hide=$(tput civis 2>/dev/null) || cursor_hide=''
cursor_show=$(tput cnorm 2>/dev/null) || cursor_show=''
startup_prompt=yes modal_value=''
terminal_state=$(stty -g) || exit 1
trap restore_screen EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP
trap 'redraw=yes' WINCH
stty -echo
printf '%s%s' "$enter_screen" "$cursor_hide"

# Split on the fixed fields first. SSID is last and can include literal colons.
access_point='(([[:xdigit:]]{2}:){5}[[:xdigit:]]{2}):([^:]*):([0-9]{1,3}):([^:]*):([^:]*):([^:]*):([^:]*):(.*)'
scan_fields=BSSID,IN-USE,SIGNAL,SECURITY,CHAN,FREQ,RATE,SSID
rows=()
# Refresh via a background nmcli process so a radio scan cannot block input.
start_scan() {
    if [[ -z $scan_dir ]]; then
        scan_dir=$(mktemp -d) || { status='Could not start a Wi-Fi scan.'; refresh=''; return; }
    fi
    nmcli --wait 15 --terse --escape no --fields "$scan_fields" device wifi list \
        ifname "$adapter" --rescan "$refresh" > "$scan_dir/list" 2>&1 </dev/null &
    scan_pid=$!
    known_refresh=yes
    refresh=''
}

poll_scan() {
    [[ -n $scan_pid ]] || return 1
    if kill -0 "$scan_pid" 2>/dev/null; then return 1; fi
    if wait "$scan_pid"; then
        scan=$(< "$scan_dir/list")
        rebuild=yes
    else
        local error
        IFS= read -r error < "$scan_dir/list" || :
        status="Scan failed. $(display_text "$error")"
    fi
    scan_pid=''
    return 0
}

# Index saved Wi-Fi profiles by exact SSID and authentication type. This
# reads profile settings only; it never requests NetworkManager's secrets.
collect_known_profiles() {
    local profiles uuid type timestamp name ssid key_mgmt
    profiles=$(nmcli --wait 2 --terse --escape no --fields UUID,TYPE,TIMESTAMP,NAME connection show) || return 1
    while IFS=: read -r uuid type timestamp name; do
        [[ $type == 802-11-wireless || $type == wifi ]] || continue
        [[ $uuid =~ ^[[:xdigit:]-]{36}$ ]] || continue
        # An abandoned AirDeck profile can exist after a cancelled password prompt.
        if [[ $name == 'AirDeck ['* && $timestamp == 0 ]]; then continue; fi
        ssid=$(nmcli --wait 2 --terse --escape no --get-values 802-11-wireless.ssid \
            connection show uuid "$uuid" 2>/dev/null) || continue
        [[ -n $ssid ]] || continue
        key_mgmt=$(nmcli --wait 2 --terse --escape no --get-values 802-11-wireless-security.key-mgmt \
            connection show uuid "$uuid" 2>/dev/null) || key_mgmt=''
        [[ -n $key_mgmt && $key_mgmt != -- ]] || key_mgmt=open
        printf '%s\0%s\0%s\0%s\0' "$ssid" "$key_mgmt" "$uuid" "$name"
    done <<< "$profiles"
}

start_known_refresh() {
    [[ -n $scan_dir && -z $known_pid ]] || return 0
    collect_known_profiles > "$scan_dir/profiles" 2>/dev/null &
    known_pid=$!
    known_refresh=no
}

poll_known_profiles() {
    local ssid key_mgmt uuid name key
    [[ -n $known_pid ]] || return 1
    if kill -0 "$known_pid" 2>/dev/null; then return 1; fi
    if wait "$known_pid"; then
        known_profiles=() native_profiles=()
        while IFS= read -r -d '' ssid && IFS= read -r -d '' key_mgmt &&
            IFS= read -r -d '' uuid && IFS= read -r -d '' name; do
            key="${#ssid}:$ssid:$key_mgmt"
            known_profiles[$key]=$uuid
            if [[ $name != 'AirDeck ['* ]]; then native_profiles[$key]=$uuid; fi
        done < "$scan_dir/profiles"
        known_loaded=yes
    elif [[ $known_loaded != yes ]]; then
        known_loaded=error
    fi
    known_pid=''
    return 0
}

find_saved_network() {
    local ssid=$1 security=$2 key auth
    local -a candidates=()
    saved_uuid='' native_uuid=''
    case $security in
        Open) candidates=(open) ;;
        *802.1X*|*EAP*) candidates=(wpa-eap wpa-eap-suite-b-192 ieee8021x) ;;
        *OWE*) candidates=(owe) ;;
        *WEP*) candidates=(none) ;;
        *WPA2*WPA3*|*WPA3*WPA2*) candidates=(sae wpa-psk) ;;
        *WPA3*) candidates=(sae) ;;
        *WPA*) candidates=(wpa-psk) ;;
    esac
    for auth in "${candidates[@]}"; do
        key="${#ssid}:$ssid:$auth"
        if [[ -z $saved_uuid ]]; then saved_uuid=${known_profiles[$key]-}; fi
        if [[ -z $native_uuid ]]; then native_uuid=${native_profiles[$key]-}; fi
    done
}

rebuild_networks() {
    local bssid active signal security channel frequency rate ssid label group index score line
    local -a counts=() sort_args=()
    local -A group_index=() group_score=()
    rows=()
    raw_names=()
    while IFS= read -r line; do
        [[ $line =~ ^$access_point$ ]] || continue
        bssid=${BASH_REMATCH[1]}
        active=${BASH_REMATCH[3]}
        signal=${BASH_REMATCH[4]}
        security=${BASH_REMATCH[5]}
        channel=${BASH_REMATCH[6]}
        frequency=${BASH_REMATCH[7]}
        rate=${BASH_REMATCH[8]}
        ssid=${BASH_REMATCH[9]}
        [[ -n $ssid && $ssid != -- ]] || continue
        label=${ssid//[[:cntrl:]]/?}
        label=${label//\\/?}
        raw_names[$bssid]=$ssid
        [[ -n $security && $security != -- ]] || security=Open
        [[ $filter == all || $security == Open ]] || continue
        # Group by the original SSID and security. Prefer the active AP,
        # then the strongest signal. Keep the selected BSSID for connecting.
        group="${#ssid}:$ssid:$security"
        index=${group_index[$group]-${#rows[@]}}
        score=$((10#$signal))
        [[ $active != '*' ]] || ((score += 1000))
        counts[index]=$((${counts[index]-0} + 1))
        if (( score > ${group_score[$group]:--1} )); then
            group_index[$group]=$index
            group_score[$group]=$score
            rows[index]="$signal"$'\t'"$label"$'\t'"$security"$'\t'"$bssid"$'\t'"${active:-.}"$'\t'"${channel:--}"$'\t'"${frequency:--}"$'\t'"${rate:--}"
        fi
    done <<< "$scan"
    for index in "${!rows[@]}"; do
        rows[index]+=$'\t'${counts[index]}
    done
    if (( ${#rows[@]} )); then
        sort_args=(-t $'\t' -k1,1nr -k2,2f)
        [[ $sort_by == signal ]] || sort_args=(-t $'\t' -k2,2f -k1,1nr)
        mapfile -t rows < <(printf '%s\n' "${rows[@]}" | sort "${sort_args[@]}")
    fi
    if (( selected >= ${#rows[@]} )); then selected=0; fi
    rebuild=no
}

while :; do
    poll_scan || :
    poll_known_profiles || :
    if [[ -n $refresh && -z $scan_pid ]]; then start_scan; fi
    if [[ $known_refresh == yes ]]; then start_known_refresh; fi
    if [[ $rebuild == yes ]]; then rebuild_networks; fi

    if (( SECONDS >= next_poll )); then poll_wifi; fi
    if [[ $auto_test == yes ]]; then
        if [[ $portal_pending == yes ]]; then
            test_status='Waiting for browser sign-in...'
            if [[ -n $vpn_uuid ]]; then vpn_state='Waiting for Wi-Fi sign-in'; fi
        else
            start_speed_test
        fi
        auto_test=no
    fi
    poll_speed_test
    redraw=no
    draw_screen
    if [[ $startup_prompt == yes ]]; then
        startup_prompt=no
        forget_on_load
        continue
    fi
    # A short timeout lets the WINCH trap redraw even if Bash restarts the read.
    while :; do
        IFS= read -rsn1 -t 1 key
        read_status=$?
        (( read_status == 0 )) && break
        (( read_status > 128 )) || exit 0
        if poll_scan || poll_known_profiles; then key=scan_done; break; fi
        if (( SECONDS >= next_poll )); then
            poll_wifi
            redraw=yes
        fi
        if [[ -n $test_pid ]]; then
            poll_speed_test
            redraw=yes
        fi
        if [[ $redraw == yes ]]; then
            redraw=no
            draw_screen
        fi
    done
    if [[ $key == $'\e' ]]; then
        IFS= read -rsn2 -t 0.15 key || continue
        case $key in
            '[A'|'OA') key=k ;;
            '[B'|'OB') key=j ;;
            '[Z') key=back_tab ;;
            '[H'|'OH') key=home ;;
            '[F'|'OF') key=end ;;
            '[5'|'[6'|'[1'|'[4'|'[7'|'[8')
                IFS= read -rsn1 -t 0.15 suffix || continue
                [[ $suffix == '~' ]] || continue
                case $key in
                    '[5') key=page_up ;;
                    '[6') key=page_down ;;
                    '[1'|'[7') key=home ;;
                    *) key=end ;;
                esac ;;
            *) continue ;;
        esac
    fi
    # Enter acts on the focused panel. Dedicated shortcuts remain global.
    if [[ -z $key ]]; then
        case $focus in
            0|1) key=c ;;
            2) key=t ;;
            3) key=monitor ;;
        esac
    fi
    case $key in
        $'\t') focus=$(((focus + 1) % 4)) ;;
        back_tab) focus=$(((focus + 3) % 4)) ;;
        monitor) poll_wifi ;;
        q|Q) break ;;
        k|j|page_up|page_down|home|end)
            (( focus == 0 )) || continue
            case $key in
                k) move_selection "$((selected - 1))" ;;
                j) move_selection "$((selected + 1))" ;;
                page_up) move_selection "$((selected - list_visible))" ;;
                page_down) move_selection "$((selected + list_visible))" ;;
                home) move_selection 0 ;;
                end) move_selection "${#rows[@]}" ;;
            esac ;;
        r|R) refresh=yes; status='Select a network and press Enter.' ;;
        f|F)
            if [[ $filter == all ]]; then filter=open; else filter=all; fi
            selected=0; rebuild=yes ;;
        s|S)
            if [[ $sort_by == signal ]]; then sort_by=name; else sort_by=signal; fi
            selected=0; rebuild=yes ;;
        t|T) poll_wifi; start_speed_test ;;
        p|P) open_portal ;;
        g|G)
            if (( ${#rows[@]} )); then
                IFS=$'\t' read -r signal label security bssid active _ <<< "${rows[selected]}"
                forget_selected "${raw_names[$bssid]}" "$label"
                next_poll=0
            fi ;;
        c|C)
            if (( ${#rows[@]} )); then
                IFS=$'\t' read -r signal label security bssid active _ <<< "${rows[selected]}"
                stop_speed_test
                direct=no
                if (( focus == 0 )); then direct=yes; fi
                connect_network "$bssid" "$label" "$active" "$security" "$direct"
                next_poll=0
            fi ;;
    esac
done
