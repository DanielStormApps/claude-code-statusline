# Claude Code Statusline

A statusline script for [Claude Code](https://claude.com/claude-code) that shows your directory, branch, model, version, internet speed, weather, context usage, and Swift package updates at a glance.

```
~/projects/my-app | ⎇ main | claude-opus-5-5 | v2.1.332 | ↓ 150Mbps ↑ 12Mbps | sunny 72°F (78°F/65°F)
[████████████░░░░░░░░]
SPM Updates Available:
  SomePackage: 1.0.0 → 1.1.0 (https://github.com/owner/repo)
```

## Install

1. Copy the script:
   ```bash
   cp statusline.sh ~/.claude/statusline.sh
   chmod +x ~/.claude/statusline.sh
   ```

2. Add this to `~/.claude/settings.json`:
   ```json
   {
     "statusLine": {
       "type": "command",
       "command": "bash ~/.claude/statusline.sh"
     }
   }
   ```

3. Install `jq`:
   ```bash
   brew install jq
   ```
   `speedtest-cli` is optional and installs itself on first run.

4. Optional: add the `/speedtest` skill:
   ```bash
   mkdir -p ~/.claude/skills
   cp -R skills/speedtest ~/.claude/skills/
   ```

## Configure

All settings live in `statusline.sh`. Search for `CUSTOMIZE`.

| Setting | Function | Default |
|---------|----------|---------|
| `latitude`, `longitude`, `timezone` | `get_weather()` | San Francisco, `America/Los_Angeles` |
| `primary_project` | `check_spm_updates()` | Empty: searches the current and parent directories for an `.xcodeproj` |

Find your coordinates at [latlong.net](https://www.latlong.net/) and your timezone in the [tz database list](https://en.wikipedia.org/wiki/List_of_tz_database_time_zones).

**GitHub token (optional):** raises the API limit for SPM update checks from 60 to 5,000 requests per hour.

```bash
mkdir -p ~/.config/github
echo "your_github_token" > ~/.config/github/token
chmod 600 ~/.config/github/token
```

## How it works

| Segment | Source | Refresh |
|---------|--------|---------|
| Speed | `speedtest-cli`, run in the background | Every 60 minutes, or when the Wi-Fi network or interface changes |
| Weather | [Open-Meteo](https://open-meteo.com/) (no key needed) | Every 20 minutes, or when the location changes |
| SPM updates | GitHub Releases, falling back to tags | Every 4 hours, or when the project file changes |
| Context bar | Claude Code's `context_window.used_percentage` | Live. Turns red and shows the percentage at 64% |

Run a fresh speed test with `/speedtest`, or from a terminal:

```bash
bash ~/.claude/statusline.sh force-speedtest
```

## Requirements

- macOS (uses `airport`, `networksetup`, and BSD `stat`)
- `bash`, `curl`, `jq`
- Python 3 for `speedtest-cli` (optional)

## License

MIT. See [LICENSE](LICENSE).
