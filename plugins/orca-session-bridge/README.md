# Huantai Session Bridge for Orca

Lightweight Orca companion plugin that exposes a loopback-only authenticated bridge so [换台 Huantai](../../README.md) can:

1. Switch Orca directly to **Git worktrees** and **folder workspaces** (`workspace.open`).
2. Focus Orca **terminal agents** (`terminal.focus`).
3. Keep a local read-only cache of Orca workspace paths and live terminal agents (`~/Library/Application Support/Orca/huantai-bridge/workspaces.json` and `agents.json`) for fast 5-second scans without spawning subprocesses.

## Install into Orca

```bash
orca plugin install ./plugins/orca-session-bridge
# Re-run with the printed --approve <fingerprint> flag after reviewing the permissions.
```

Or load for local development:

```bash
orca plugin dev load ./plugins/orca-session-bridge
```

## Validate & Test

```bash
orca plugin validate ./plugins/orca-session-bridge
orca plugin test ./plugins/orca-session-bridge
```
