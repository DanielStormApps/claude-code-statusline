#!/bin/bash
#
# Claude Code statusline: directory, git branch, model, version, internet speed,
# weather, context usage, and Swift Package Manager updates.
#
# Usage:
#   statusline.sh                   Render the status line from Claude Code's JSON on stdin
#   statusline.sh force-speedtest   Run a fresh speed test and refresh the cache

# printf "%.0f" rejects "93.45" under comma-decimal locales
export LC_NUMERIC=C

# Per-user cache dir, so other accounts on the Mac can't read or plant cache files
CACHE_DIR="$HOME/.cache/claude-statusline"
mkdir -p -m 700 "$CACHE_DIR" 2>/dev/null

SPEEDTEST_CACHE="$CACHE_DIR/speedtest"
SPEEDTEST_LOCK="$CACHE_DIR/speedtest.lock"

# Where `pip3 install --user` puts scripts for Apple's /usr/bin/python3
PYTHON_USER_BIN="$HOME/Library/Python/3.9/bin"

# Write stdin to a file atomically, so a concurrent render never reads a half-written cache
write_cache() {
    local tmp="$1.$$"
    cat > "$tmp" && mv -f "$tmp" "$1"
}

# Format a number of seconds as "5m", "3h" or "2d"
format_age() {
    local seconds=$1
    [[ $seconds -lt 0 ]] && seconds=$((-seconds))
    if [[ $seconds -lt 3600 ]]; then
        echo "$((seconds / 60))m"
    elif [[ $seconds -lt 86400 ]]; then
        echo "$((seconds / 3600))h"
    else
        echo "$((seconds / 86400))d"
    fi
}

# Find a working speedtest command.
# Prefer running the module through a Python that can import it, so a stale
# `#!/usr/bin/env python3` shebang can't pick a Python without the module
# (which fails silently and leaves the status line stuck on --Mbps).
find_speedtest_cli() {
    local py
    for py in /usr/bin/python3 python3 /opt/homebrew/bin/python3; do
        if command -v "$py" >/dev/null 2>&1 && "$py" -c "import speedtest" >/dev/null 2>&1; then
            echo "$py -m speedtest"
            return
        fi
    done

    # Fall back to a launcher stub only if it actually runs
    if command -v speedtest-cli >/dev/null 2>&1 && speedtest-cli --version >/dev/null 2>&1; then
        echo "speedtest-cli"
    elif [[ -x "$PYTHON_USER_BIN/speedtest-cli" ]] && "$PYTHON_USER_BIN/speedtest-cli" --version >/dev/null 2>&1; then
        echo "$PYTHON_USER_BIN/speedtest-cli"
    fi
}

# Install speedtest-cli into the user's Python site, falling back to Homebrew
install_speedtest_cli() {
    if command -v pip3 >/dev/null 2>&1; then
        # --break-system-packages is needed on externally managed Pythons (PEP 668); --user keeps it out of the system site
        pip3 install --user speedtest-cli || pip3 install --user --break-system-packages speedtest-cli
    else
        false
    fi || {
        command -v brew >/dev/null 2>&1 && brew install speedtest-cli
    }
}

# Turn `speedtest --simple` output into "↓ 150Mbps ↑ 12Mbps", or print nothing
format_speed() {
    local download upload
    download=$(echo "$1" | awk '/^Download:/{print $2}')
    upload=$(echo "$1" | awk '/^Upload:/{print $2}')
    [[ -n "$download" && -n "$upload" ]] || return 1
    printf "↓ %.0fMbps ↑ %.0fMbps" "$download" "$upload"
}

# Take the speed test lock atomically. A lock older than 2 minutes is treated as stale.
acquire_speedtest_lock() {
    mkdir "$SPEEDTEST_LOCK" 2>/dev/null && return 0
    local lock_age=$(( $(date +%s) - $(/usr/bin/stat -f %m "$SPEEDTEST_LOCK" 2>/dev/null || echo 0) ))
    [[ $lock_age -lt 120 ]] && return 1
    rm -rf "$SPEEDTEST_LOCK"
    mkdir "$SPEEDTEST_LOCK" 2>/dev/null
}

# Identify the current network, so a cached speed is dropped after switching networks.
# macOS no longer reveals the Wi-Fi SSID to scripts, so use the default route's
# interface, gateway and gateway MAC (two home routers often share 192.168.0.1).
get_network_id() {
    local route_info interface gateway gateway_mac
    route_info=$(route -n get default 2>/dev/null)
    interface=$(echo "$route_info" | awk '/interface:/{print $2}')
    gateway=$(echo "$route_info" | awk '/gateway:/{print $2}')
    if [[ -z "$interface" ]]; then
        echo "unknown"
        return
    fi
    [[ -n "$gateway" ]] && gateway_mac=$(arp -n "$gateway" 2>/dev/null | awk '{print $4}')
    echo "$interface:$gateway:$gateway_mac"
}

if [[ "$1" == "force-speedtest" ]]; then
    echo "Running fresh speed test..."
    echo "This may take 30-60 seconds..."

    speedtest_cmd=$(find_speedtest_cli)
    if [[ -z "$speedtest_cmd" ]]; then
        echo "speedtest-cli not found. Installing..."
        install_speedtest_cli
        speedtest_cmd=$(find_speedtest_cli)
        if [[ -z "$speedtest_cmd" ]]; then
            echo "Error: could not install speedtest-cli. Install it manually:"
            echo "  pip3 install --user speedtest-cli"
            echo "  # or"
            echo "  brew install speedtest-cli"
            exit 1
        fi
    fi

    # Take over from any background test so the two don't compete for bandwidth
    rm -rf "$SPEEDTEST_LOCK"
    mkdir "$SPEEDTEST_LOCK" 2>/dev/null
    current_network=$(get_network_id)
    current_time=$(date +%s)

    echo ""
    echo "Testing internet speed..."
    # $speedtest_cmd is intentionally unquoted: it can be a multi-word command like "python3 -m speedtest"
    speedtest_result=$($speedtest_cmd --simple --timeout 60 2>&1)
    speedtest_exit_code=$?
    rm -rf "$SPEEDTEST_LOCK"

    if [[ $speedtest_exit_code -ne 0 || -z "$speedtest_result" ]]; then
        echo ""
        echo "Error: Speed test failed"
        [[ -n "$speedtest_result" ]] && echo "Error details: $speedtest_result"
        exit 1
    fi

    echo ""
    echo "Speed test results:"
    echo "===================="
    echo "$speedtest_result"

    speed_display=$(format_speed "$speedtest_result")
    echo ""
    if [[ -n "$speed_display" ]]; then
        printf '%s\n%s\n%s\n' "$current_time" "$current_network" "$speed_display" | write_cache "$SPEEDTEST_CACHE"
        echo "Results cached for status line display."
        echo "Status line will show: $speed_display"
    else
        echo "Warning: could not read download and upload speeds, so nothing was cached."
    fi
    exit 0
fi

input=$(cat)

model_id=$(echo "$input" | jq -r '.model.id')
version=$(echo "$input" | jq -r '.version')
current_dir=$(echo "$input" | jq -r '.workspace.current_dir')
context_used_percentage=$(echo "$input" | jq -r '.context_window.used_percentage')

cd "$current_dir" 2>/dev/null
# Empty on a detached HEAD, "no-git" outside a repo
git_branch=$(git branch --show-current 2>/dev/null || echo "no-git")

# Internet speed from cache. A stale cache starts a speed test in the background.
get_speed_test() {
    local cache_max_age=3600
    local retry_after_failure=300
    local current_time=$(date +%s)
    local current_network=$(get_network_id)
    local cache_timestamp="" cached_network="" cached_result=""

    if [[ -f "$SPEEDTEST_CACHE" ]]; then
        { read -r cache_timestamp; read -r cached_network; read -r cached_result; } < "$SPEEDTEST_CACHE"
    fi

    local display="${cached_result:-↓ --Mbps ↑ --Mbps}"

    # A failed test leaves an empty result, so a fresh cache can still hold no speed
    if [[ "$cache_timestamp" =~ ^[0-9]+$ && $((current_time - cache_timestamp)) -lt $cache_max_age && "$cached_network" == "$current_network" ]]; then
        printf " | %s" "$display"
        return
    fi

    if ! acquire_speedtest_lock; then
        printf " | %s (testing...)" "$display"
        return
    fi

    # Background jobs must not inherit this function's stdout. It is a $(...) pipe,
    # and the status line would wait for the job to finish before rendering.
    local speedtest_cmd=$(find_speedtest_cli)
    if [[ -z "$speedtest_cmd" ]]; then
        (
            install_speedtest_cli
            rm -rf "$SPEEDTEST_LOCK"
        ) >/dev/null 2>&1 </dev/null &
        printf " | ↓ --Mbps ↑ --Mbps (installing...)"
        return
    fi

    (
        local speed_display timestamp="$current_time"
        # $speedtest_cmd is intentionally unquoted: it can be a multi-word command like "python3 -m speedtest"
        speed_display=$(format_speed "$($speedtest_cmd --simple --timeout 60 2>/dev/null)")
        if [[ -z "$speed_display" ]]; then
            # Back-date the entry so a failed test is retried in 5 minutes, not on every render
            timestamp=$((current_time - cache_max_age + retry_after_failure))
        fi
        printf '%s\n%s\n%s\n' "$timestamp" "$current_network" "$speed_display" | write_cache "$SPEEDTEST_CACHE"
        rm -rf "$SPEEDTEST_LOCK"
    ) >/dev/null 2>&1 </dev/null &

    printf " | %s" "$display"
}

# Context window usage bar. Turns red and shows the percentage at 64% and above.
get_context_progress_bar() {
    local used_percentage="$1"
    local bar=""
    local bar_width=20

    if [[ -z "$used_percentage" || "$used_percentage" == "null" ]]; then
        return
    fi

    local percent_int=$(printf "%.0f" "$used_percentage" 2>/dev/null || echo "0")

    # The shorter bar leaves room for the percentage
    [[ $percent_int -ge 64 ]] && bar_width=16

    local filled_width=$((percent_int * bar_width / 100))
    local i
    for ((i=0; i<bar_width; i++)); do
        if [[ $i -lt $filled_width ]]; then
            bar+="█"
        else
            bar+="░"
        fi
    done

    if [[ $percent_int -ge 64 ]]; then
        printf "\n\033[31m[%s] %d%%\033[0m" "$bar" "$percent_int"
    else
        printf "\n[%s]" "$bar"
    fi
}

# Current conditions and today's high/low from Open-Meteo, cached for 20 minutes
get_weather() {
    local cache_file="$CACHE_DIR/weather"
    local cache_max_age=1200
    local retry_after_failure=120
    local current_time=$(date +%s)
    local weather_json=""

    # CUSTOMIZE: Set your location coordinates and timezone
    # Find coordinates at: https://www.latlong.net/
    # Default: San Francisco (Anthropic HQ) - Update these for your location
    local latitude="37.790024"
    local longitude="-122.400833"
    local timezone="America/Los_Angeles"

    local location_id="${latitude},${longitude}"
    local cache_timestamp="" cached_location=""

    if [[ -f "$cache_file" ]]; then
        { read -r cache_timestamp; read -r cached_location; } < "$cache_file"
    fi

    if [[ "$cache_timestamp" =~ ^[0-9]+$ && $((current_time - cache_timestamp)) -lt $cache_max_age && "$cached_location" == "$location_id" ]]; then
        weather_json=$(tail -n +3 "$cache_file" 2>/dev/null)
    else
        local api_url="https://api.open-meteo.com/v1/forecast?latitude=${latitude}&longitude=${longitude}&current=temperature_2m,weather_code&daily=temperature_2m_max,temperature_2m_min&temperature_unit=fahrenheit&timezone=${timezone}&forecast_days=1"
        weather_json=$(curl -s --connect-timeout 2 -m 3 "$api_url" 2>/dev/null)

        local timestamp="$current_time"
        # Captive portals and API errors return a body without a temperature
        if ! echo "$weather_json" | jq -e '.current.temperature_2m != null' >/dev/null 2>&1; then
            weather_json=""
            # Back-date the entry so an offline fetch is retried in 2 minutes, not on every render
            timestamp=$((current_time - cache_max_age + retry_after_failure))
        fi
        printf '%s\n%s\n%s\n' "$timestamp" "$location_id" "$weather_json" | write_cache "$cache_file"
    fi

    local current_temp weather_code high_temp low_temp weather_text
    read -r current_temp weather_code high_temp low_temp < <(echo "$weather_json" | jq -r '[.current.temperature_2m, .current.weather_code, .daily.temperature_2m_max[0], .daily.temperature_2m_min[0]] | map(. // "null") | @tsv' 2>/dev/null)

    if [[ -z "$current_temp" || "$current_temp" == "null" || "$weather_code" == "null" || "$high_temp" == "null" || "$low_temp" == "null" ]]; then
        printf " | weather --"
        return
    fi

    # WMO weather interpretation codes
    case "$weather_code" in
        0) weather_text="sunny" ;;
        1|2) weather_text="partly-cloudy" ;;
        3) weather_text="cloudy" ;;
        45|48) weather_text="fog" ;;
        51|53|55|56|57) weather_text="drizzle" ;;
        66|67) weather_text="freezing-rain" ;;
        61|63|65|80|81|82) weather_text="rain" ;;
        71|73|75|77|85|86) weather_text="snow" ;;
        95|96|99) weather_text="thunderstorm" ;;
        *) weather_text="fair" ;;
    esac

    printf " | %s %.0f°F (%.0f°F/%.0f°F)" "$weather_text" "$current_temp" "$high_temp" "$low_temp"
}

# GET a GitHub API URL with response headers. The token goes through curl's
# stdin config, so it never shows up in `ps`.
github_get() {
    if [[ -n "$github_token" ]]; then
        printf 'header = "Authorization: Bearer %s"\n' "$github_token" | curl -K - -s -i --connect-timeout 2 -m 5 "$1" 2>/dev/null
    else
        curl -s -i --connect-timeout 2 -m 5 "$1" 2>/dev/null
    fi
}

# Print the epoch to wait until if the response is a GitHub rate limit
github_rate_limit_reset() {
    local response="$1" status reset
    status=$(echo "$response" | head -1 | awk '{print $2}')
    if [[ "$status" != "429" ]] && ! [[ "$status" == "403" && "$response" == *"rate limit"* ]]; then
        return 1
    fi
    reset=$(echo "$response" | tr -d '\r' | awk 'tolower($1) == "x-ratelimit-reset:" {print $2}')
    [[ "$reset" =~ ^[0-9]+$ ]] || reset=$(( $(date +%s) + 900 ))
    echo "$reset"
}

# Swift package updates for the current Xcode project, cached for 4 hours per project
check_spm_updates() {
    local cache_max_age=14400
    local backoff_file="$CACHE_DIR/spm.backoff"
    local current_time=$(date +%s)
    local project_pbxproj=""

    # CUSTOMIZE: Set your primary Xcode project path (optional)
    # If set, this project is always checked, whatever the current directory
    # Example: "/Users/yourname/Projects/your-app/YourApp.xcodeproj/project.pbxproj"
    local primary_project=""

    if [[ -n "$primary_project" && -f "$primary_project" ]]; then
        project_pbxproj="$primary_project"
    else
        # Search the current directory and up to 4 parents
        local search_dir="$(pwd)"
        local depth=0 xcodeproj
        while [[ $depth -lt 5 && -n "$search_dir" ]]; do
            for xcodeproj in "$search_dir"/*.xcodeproj; do
                if [[ -d "$xcodeproj" ]]; then
                    project_pbxproj="$xcodeproj/project.pbxproj"
                    break 2
                fi
            done
            search_dir="${search_dir%/*}"
            depth=$((depth + 1))
        done
    fi

    [[ -f "$project_pbxproj" ]] || return

    local cache_file="$CACHE_DIR/spm-$(printf %s "$project_pbxproj" | cksum | cut -d' ' -f1)"
    local project_mod_time=$(/usr/bin/stat -f %m "$project_pbxproj" 2>/dev/null || echo "0")
    local cache_timestamp="" cached_mod_time="" cached_updates=""

    if [[ -f "$cache_file" ]]; then
        { read -r cache_timestamp; read -r cached_mod_time; } < "$cache_file"
        cached_updates=$(tail -n +3 "$cache_file" 2>/dev/null)
    fi
    [[ "$cache_timestamp" =~ ^[0-9]+$ ]] || cache_timestamp=""

    if [[ -n "$cache_timestamp" && $((current_time - cache_timestamp)) -lt $cache_max_age && "$cached_mod_time" == "$project_mod_time" ]]; then
        [[ -n "$cached_updates" ]] && printf "\n%b\033[90m (checked %s ago)\033[0m" "$cached_updates" "$(format_age $((current_time - cache_timestamp)))"
        return
    fi

    # While rate limited or offline, keep showing the last result without touching the network
    local backoff_until=$(cat "$backoff_file" 2>/dev/null)
    if [[ "$backoff_until" =~ ^[0-9]+$ && $current_time -lt $backoff_until ]]; then
        [[ -n "$cached_updates" && -n "$cache_timestamp" ]] && printf "\n%b\033[90m (cached %s ago, offline or rate limited)\033[0m" "$cached_updates" "$(format_age $((current_time - cache_timestamp)))"
        return
    fi

    # Read each GitHub package's URL and version requirement from the pbxproj.
    # Relies on Xcode writing repositoryURL before the requirement block and closing
    # each package with `};`. Branch and revision requirements have no version and are skipped.
    local spm_packages=$(awk '
        /XCRemoteSwiftPackageReference/ {
            in_package = 1
            url = ""
            version = ""
        }
        in_package && /repositoryURL = / {
            gsub(/.*repositoryURL = "/, "")
            gsub(/";.*/, "")
            url = $0
        }
        in_package && (/version = / || /minimumVersion = /) {
            if (/version = /) {
                gsub(/.*version = /, "")
            } else {
                gsub(/.*minimumVersion = /, "")
            }
            gsub(/"/, "")
            gsub(/;.*/, "")
            version = $0
        }
        in_package && /};$/ {
            if (url != "" && version != "" && match(url, /github\.com/)) {
                print url "|" version
            }
            in_package = 0
        }
    ' "$project_pbxproj" 2>/dev/null)

    [[ -z "$spm_packages" ]] && return

    local updates_found=""
    local network_failed=false

    # Read by github_get. A token raises the API limit from 60 to 5,000 requests per hour.
    local github_token=""
    [[ -f "$HOME/.config/github/token" ]] && github_token=$(tr -d '[:space:]' < "$HOME/.config/github/token" 2>/dev/null)

    local line repo_url current_version package_name github_path api_response latest_version reset
    while read -r line; do
        repo_url="${line%%|*}"
        current_version="${line#*|}"
        current_version="${current_version#v}"
        [[ -z "$repo_url" || -z "$current_version" ]] && continue

        package_name=$(basename "$repo_url" .git)

        # owner/repo from an HTTPS or SSH GitHub URL
        github_path=$(echo "$repo_url" | sed -E 's|^https://github\.com/||; s|^git@github\.com:||; s|\.git$||')
        [[ "$github_path" =~ ^[^/]+/[^/]+$ ]] || continue

        # Try GitHub Releases first. /tags sorts lexicographically, so for repos
        # with v8/v9/v10+ tags the first page can miss the actual latest.
        latest_version=""
        api_response=$(github_get "https://api.github.com/repos/$github_path/releases/latest")
        if reset=$(github_rate_limit_reset "$api_response"); then
            echo "$reset" > "$backoff_file"
            network_failed=true
            break
        fi
        if [[ -z "$api_response" ]]; then
            network_failed=true
            break
        fi
        if echo "$api_response" | head -1 | grep -q " 200"; then
            latest_version=$(echo "$api_response" | tr -d '\r' | sed '1,/^$/d' | jq -r '.tag_name // empty' 2>/dev/null | \
                grep -E '^v?[0-9]+\.[0-9]+\.[0-9]+$' | \
                sed 's/^v//')
        fi

        # Fall back to /tags for repos without GitHub Releases (e.g. RevenueCat).
        # 100 per page makes it more likely the latest semver tag is in the window.
        if [[ -z "$latest_version" ]]; then
            api_response=$(github_get "https://api.github.com/repos/$github_path/tags?per_page=100")
            if reset=$(github_rate_limit_reset "$api_response"); then
                echo "$reset" > "$backoff_file"
                network_failed=true
                break
            fi
            if [[ -z "$api_response" ]]; then
                network_failed=true
                break
            fi
            latest_version=$(echo "$api_response" | tr -d '\r' | sed '1,/^$/d' | jq -r '.[].name' 2>/dev/null | \
                grep -E '^v?[0-9]+\.[0-9]+\.[0-9]+$' | \
                sed 's/^v//' | \
                sort -t. -k1,1nr -k2,2nr -k3,3nr | \
                head -1)
        fi

        [[ -z "$latest_version" || "$current_version" == "$latest_version" ]] && continue

        local current_num=$(echo "$current_version" | awk -F. '{printf "%d%03d%03d", $1, $2, $3}' 2>/dev/null)
        local latest_num=$(echo "$latest_version" | awk -F. '{printf "%d%03d%03d", $1, $2, $3}' 2>/dev/null)

        # 10# forces base 10, since the zero padding would otherwise read as octal
        if [[ -n "$current_num" && -n "$latest_num" && "10#$latest_num" -gt "10#$current_num" ]]; then
            [[ -n "$updates_found" ]] && updates_found+="\n"
            updates_found+="  $package_name: $current_version → $latest_version ($repo_url)"
        fi
    done <<< "$spm_packages"

    # Keep the last good result instead of caching a partial or empty check
    if [[ "$network_failed" == true ]]; then
        # Offline: wait 5 minutes before trying again. A rate limit already wrote its reset time.
        [[ -z "$reset" ]] && echo $((current_time + 300)) > "$backoff_file"
        [[ -n "$cached_updates" && -n "$cache_timestamp" ]] && printf "\n%b\033[90m (cached %s ago, offline or rate limited)\033[0m" "$cached_updates" "$(format_age $((current_time - cache_timestamp)))"
        return
    fi

    rm -f "$backoff_file"
    {
        echo "$current_time"
        echo "$project_mod_time"
        if [[ -n "$updates_found" ]]; then
            printf "\033[33mSPM Updates Available:\033[0m\n"
            echo -e "$updates_found"
        fi
    } | write_cache "$cache_file"

    [[ -n "$updates_found" ]] && printf "\n\033[33mSPM Updates Available:\033[0m\n%b" "$updates_found"
}

# The last two path components, with ~ for the home directory
if [[ "$current_dir" == "$HOME" ]]; then
    short_path="~"
elif [[ "$current_dir" == "$HOME/"* ]]; then
    relative_dir="${current_dir#"$HOME"/}"
    if [[ "$relative_dir" == */* ]]; then
        parent_dir="${relative_dir%/*}"
        relative_dir="${parent_dir##*/}/${current_dir##*/}"
    fi
    short_path="~/$relative_dir"
else
    parent_dir="${current_dir%/*}"
    short_path="${parent_dir##*/}/${current_dir##*/}"
fi

printf "%s | ⎇ %s | %s | v%s%s%s" \
    "$short_path" \
    "$git_branch" \
    "$model_id" \
    "$version" \
    "$(get_speed_test)" \
    "$(get_weather)"

get_context_progress_bar "$context_used_percentage"

check_spm_updates

# A trailing `[[ ]] && printf` that skips leaves status 1, which hides the statusline
exit 0
