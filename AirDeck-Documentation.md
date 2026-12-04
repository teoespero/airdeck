# AirDeck Wi-Fi Finder

**Release 1.9.0 · December 4, 2026 · Author Teo Espero**

AirDeck is a Bash dashboard for finding and joining Wi-Fi networks on Linux. It uses NetworkManager for the actual scan and connection. The terminal dashboard brings the scan results, selected network, internet speed test, and active Wi-Fi monitor together in one screen.

> **Educational purposes only.** AirDeck is provided for learning about Bash, Linux networking, and terminal interfaces. Use it on networks you own or have permission to use. The legal information below is general information and does not constitute legal advice.

## Getting started

Open a terminal inside a desktop session and run the script from the folder where you saved it.

```bash
bash wifi-finder.sh
```

To select a specific adapter, use its interface name. The example below uses `wlan0`, and many Linux systems use a different name.

```bash
bash wifi-finder.sh wlan0
bash wifi-finder.sh --help
```

AirDeck requires a managed Wi-Fi interface with Wi-Fi enabled. On Ubuntu or Debian, it checks for missing commands, updates the package index when it needs to install packages, and installs the corresponding packages. The script uses `sudo` for those package operations when needed. If packages are missing, the first run needs a working internet connection to fetch them.

If Wi-Fi is already connected at launch, AirDeck offers to forget that active profile. **No** is the default. Choose **Yes** to remove the profile and disconnect from it. Once the dashboard opens, use the Saved column to find a **Known** network and press **Enter** on its row to connect.

## Reading the dashboard

| Panel | What it shows |
| --- | --- |
| Nearby Networks | Network name (SSID), saved status, signal percentage, channel, security, and number of access points in the group. A wide terminal can also fit band and advertised rate in the grid. The footer shows the selected row and total, such as **3/18**. A scrollbar appears when the list overflows. |
| Selected Network | Details for the highlighted access point, including its BSSID, security, frequency, band, and advertised rate, space permitting. Use the grid or this panel to connect. |
| Internet Speed Test | Ping, download, and upload results from Speedtest.net via `speedtest-cli`. The moving bar shows activity and elapsed time while the test runs. |
| Live Wi-Fi Monitor | The connected network, signal meter, and channel. A wide layout also shows the active BSSID, IPv4 address, and advertised rate. |

**Known** means AirDeck found a saved profile with the same network name and a compatible security type, or the row is currently connected. **New** means no matching profile was found. A brand name in the SSID is a label chosen by the network operator. AirDeck does not use it to verify who owns the network or who supplies its internet service.

The network rows use the terminal palette. Open is yellow, WEP red, WPA magenta, WPA2 cyan, WPA3 green, and Enterprise or OWE blue. The security name is also shown in text. If a row advertises both WPA2 and WPA3, the grid uses the WPA3 color.

| Key | Action |
| --- | --- |
| **Tab** / **Shift+Tab** | Move forward or backward between the four panels. |
| **↑ / ↓** | Move one row with Nearby Networks focused. |
| **Page Up / Page Down** | Move one visible list page. |
| **Home / End** | Jump to the first or last network. |
| **Enter** | Connect to the highlighted row from Nearby Networks. In the other panels, Enter acts on the focused panel. |
| **C** / **G** | Connect to the selected network or choose a saved profile to forget. |
| **R** / **F** / **S** | Rescan, toggle the open-network filter, or switch between signal and name sorting. |
| **T** / **P** | Run the speed test or open the browser sign-in page. |
| **Q** | Restore the terminal settings, clear the visible screen, and print a goodbye message. |

## How the script works

These excerpts come from `wifi-finder.sh` 1.9.0. Each excerpt depends on functions and variables from the full script.

### Scanning and grouping access points

```bash
    nmcli --wait 15 --terse --escape no --fields "$scan_fields" device wifi list \
        ifname "$adapter" --rescan "$refresh" > "$scan_dir/list" 2>&1 </dev/null &
    scan_pid=$!
```

The trailing `&` starts the scan in the background. AirDeck polls for the result and rebuilds the sorted list when new scan data arrives. Moving the highlight reuses that list, so a keypress does not trigger another scan or sort.

An SSID is the network name you see. A BSSID identifies an individual access point. Several BSSIDs can broadcast the same SSID, so AirDeck groups entries by **exact SSID and security**. It keeps the active access point when one is connected, otherwise it uses the strongest reported signal in the group. The **APs** column counts the members of that group. Channel, frequency, rate, and signal describe the representative access point. [NetworkManager command reference](https://networkmanager.pages.freedesktop.org/NetworkManager/NetworkManager/nmcli.html)

### Matching and reusing a saved network

```bash
    find_saved_network "${raw_names[$bssid]}" "$security"
    if [[ -n $native_uuid ]] && nmcli --wait 8 connection up uuid "$native_uuid" \
        ifname "$adapter" ap "$bssid" >/dev/null 2>&1; then
        :
    # Additional connection paths follow in the full script.
    fi
```

A saved profile lookup reads the SSID and key-management settings, then indexes them by exact network name and authentication type. That keeps an open network and a WPA2 network with the same name separate. AirDeck first tries to activate a matching system profile by UUID. For its own WPA-Personal profiles it can retrieve the password from the desktop keyring. [NetworkManager settings reference](https://networkmanager.pages.freedesktop.org/NetworkManager/NetworkManager/nm-settings-nmcli.html)

### Providing a WPA password

```bash
activate_personal() {
    # A pipe supplies nmcli's password file. No temporary plaintext file or
    # password in a process argument is needed.
    printf '802-11-wireless-security.psk:%s\n' "$3" |
        nmcli --wait 30 connection up uuid "$1" ifname "$adapter" ap "$2" \
            passwd-file /dev/stdin >/dev/null 2>&1
}
```

When AirDeck needs a WPA-Personal password, it shows a masked box in the dashboard. Its NetworkManager profile uses `psk-flags 2`, which tells NetworkManager to treat the secret as unsaved. The password is supplied to `nmcli` through a pipe. After a successful connection, AirDeck passes it to `secret-tool` on standard input and stores it in the desktop keyring under the profile UUID. The keyring manages storage, encryption, and unlocking. Availability and protection depend on the desktop keyring setup. Forgetting the profile also attempts to clear the matching AirDeck keyring entry. [NetworkManager secret flags](https://networkmanager.pages.freedesktop.org/NetworkManager/NetworkManager/nm-settings-nmcli.html) · [secret-tool manual](https://manpages.ubuntu.com/manpages/noble/man1/secret-tool.1.html)

### Browser sign-in and VPN selection

```bash
    portal_pending=no
    if [[ $overall == portal || $per_device =~ (^|[[:space:]])2([[:space:]]|$) ]]; then
        portal_pending=yes
        open_portal
    else
        status="Wi-Fi connected. System internet check: $overall."
    fi
}
```

A captive portal is the landing page a venue uses for guest sign-in or terms. AirDeck checks the system and Wi-Fi interface connectivity state, then opens the default browser when it detects a portal. You complete sign-in on the venue's page. Press **P** to open the browser for portal discovery manually. If NetworkManager does not report the portal or report when it clears, automatic detection or follow-up can be delayed. [NetworkManager connectivity settings](https://networkmanager.pages.freedesktop.org/NetworkManager/NetworkManager/NetworkManager.conf.html)

When connecting, you can select a VPN or WireGuard profile already configured in NetworkManager. AirDeck waits for a detected portal to clear before activating the selected VPN. The VPN profile and the system's routes govern what traffic travels through the tunnel. AirDeck does not provision a VPN account or enforce a kill switch.

### Speed test, live signal, and rendering

```bash
    local -a source=(--source "$live_ip")
    if [[ $vpn_started == yes ]]; then source=(); fi
    timeout -k 2 75 speedtest-cli --simple --secure "${source[@]}" \
        >"$test_dir/result" 2>&1 </dev/null &
    test_pid=$!
```

The speed test measures connectivity to a remote test server. It starts after connecting through AirDeck when its prerequisites are met, or on demand with **T**. The test needs a Wi-Fi IPv4 address in this release. Without a selected VPN, AirDeck supplies that address as the test source. With the selected VPN up, it uses normal system routing, so results reflect the route chosen by the system. The timeout limits how long the test can run. `speedtest-cli` reports its measurements after completion, so AirDeck shows activity rather than a guessed completion percentage. The advertised rate in the scan is an access-point capability figure and can differ substantially from measured internet throughput. [speedtest-cli project](https://github.com/sivel/speedtest-cli)

```bash
        if [[ $line != "${previous_frame[i]-}" ]]; then
            printf -v frame_out '%s\e[%d;1H%s\e[K' "$frame_out" "$((i + 1))" "$line"
        fi
```

The live monitor polls NetworkManager about every three seconds for the active AP and IP address. Its signal bar represents NetworkManager's reported **0–100%** signal value, rather than a transfer rate. The renderer builds a frame in memory, compares it with the previous one, and writes the changed rows. It reads live terminal dimensions to switch between side-by-side and stacked layouts. The network viewport keeps the selection in view while the other panels stay in place.

## Dependencies

| Component | Ubuntu/Debian package | What AirDeck uses it for |
| --- | --- | --- |
| [GNU Bash](https://www.gnu.org/software/bash/) 4 or newer | `bash` | Runs the script, arrays, background jobs, and key handling. Bash must be available before startup. |
| [NetworkManager and nmcli](https://networkmanager.pages.freedesktop.org/NetworkManager/NetworkManager/nmcli.html) | `network-manager` | Scans, reads profiles, activates Wi-Fi and VPNs, and checks connectivity. The service must be running and managing the adapter. |
| [ncurses tput](https://invisible-island.net/ncurses/man/tput.1.html) | `ncurses-bin` | Terminal capabilities, color, cursor controls, and alternate-screen handling. |
| [GNU Coreutils](https://www.gnu.org/software/coreutils/manual/) | `coreutils` | Supplies `timeout`, `sort`, `stty`, `mktemp`, `rm`, `rmdir`, and `id`. |
| [xdg-open](https://portland.freedesktop.org/doc/xdg-open.html) | `xdg-utils` | Opens the sign-in page in the desktop's default browser. |
| [speedtest-cli](https://github.com/sivel/speedtest-cli) | `speedtest-cli` | Runs the internet speed test. The upstream repository is archived, so compatibility may depend on the packaged version and the service. |
| [libsecret secret-tool](https://manpages.ubuntu.com/manpages/noble/man1/secret-tool.1.html) | `libsecret-tools` | Looks up, stores, and clears AirDeck Wi-Fi passwords. |
| [GNOME Keyring](https://wiki.gnome.org/Projects/GnomeKeyring) or another compatible Secret Service | `gnome-keyring` when needed | Provides the desktop keyring behind `secret-tool`. A compatible, accessible keyring is needed to remember passwords. |
| [systemd busctl](https://www.freedesktop.org/software/systemd/man/latest/busctl.html) | `systemd` | Optional helper for checking the desktop Secret Service and reading the NetworkManager connectivity-check URL. |
| [APT](https://manpages.debian.org/stable/apt/apt-get.8.en.html) and [sudo](https://www.sudo.ws/docs/man/sudo.man/) | `apt` and `sudo` | Install missing packages on supported distributions. `sudo` is used for package installation when the invoking user is not root. |

The password, VPN, and confirmation boxes are drawn by AirDeck in the terminal. They do not need the separate `dialog` command.

## Legal and authorized use

AirDeck runs ordinary Wi-Fi discovery and connection commands. It displays access-point information available through NetworkManager, submits credentials you provide or already saved, and leaves portal sign-in to your browser. It does not crack passwords, bypass a portal, or capture other users' traffic.

Use it on your own network, on a guest network offered to you, or on a network whose operator has given you permission. An **Open** label describes the Wi-Fi security setting. It does not tell you whether the operator permits you to use the network. At a venue, follow the posted terms, including any limits on VPN use or high-volume speed tests.

In the United States, **18 U.S.C. § 1030** covers specified acts involving unauthorized computer access. In California, **Penal Code § 502(c)(7)** addresses knowingly accessing a computer, system, or network without permission. Whether a particular use violates either law depends on the facts and applicable law. [Federal statute](https://www.govinfo.gov/content/pkg/USCODE-2024-title18/html/USCODE-2024-title18-partI-chap47-sec1030.htm) · [California statute](https://leginfo.legislature.ca.gov/faces/codes_displaySection.xhtml?lawCode=PEN&sectionNum=502.) · [California text mirror](https://law.justia.com/codes/california/code-pen/part-1/title-13/chapter-5/section-502/)

## How AirDeck evolved

| Release | Change |
| --- | --- |
| 1.0–1.2 | Started as a scanner and connection menu. It gained the AirDeck name, terminal panels, grouped access points, and color. |
| 1.3–1.5 | Added radio details, live Wi-Fi monitoring, speed tests, terminal resizing, and Tab navigation. |
| 1.6–1.7 | Added package checks and installation, keyring-backed passwords, Forget, optional VPN selection, and dialogs that match the dashboard. |
| 1.8–1.9 | Moved rescans to the background, added the network scrollbar and position footer, and made saved networks identifiable and connectable from the grid. |

Simulated terminal tests exercised scrolling, delayed scans, masked input, keyring reuse, captive-portal sequencing, and saved-profile connections. Results on a real laptop depend on the adapter, desktop keyring, NetworkManager configuration, and network.
