---
name: server-ssh
description: Use when accessing a Debian or Linux server over SSH, running remote commands, or troubleshooting unattended key authentication with HOME_SERVER_SSH_HOST, HOME_SERVER_SSH_USER, and HOME_SERVER_SSH_KEY, including connections over Tailscale.
---

# Server SSH

Use the user's existing OpenSSH connection. All connection settings come from local environment variables, never from this skill or repository files. This skill's bundled scripts require Windows PowerShell 5.1 or newer on Windows.

## Settings

| Variable | Meaning |
| --- | --- |
| `HOME_SERVER_SSH_HOST` | Bare IP address or hostname; no username or URL |
| `HOME_SERVER_SSH_USER` | Remote Unix login name |
| `HOME_SERVER_SSH_KEY` | Path to a local private-key file, never its contents |
| `HOME_SERVER_SSH_PORT` | Optional SSH port; defaults to 22 |

The script checks each process variable first, then its Windows User environment value. Do not print these values into logs, prompts, issues, or committed files. Environment variables are local configuration, not an encrypted secret store.

## Execute

Resolve `scripts/server.ps1` relative to this SKILL.md, not the current working directory. In PowerShell, invoke the absolute script path:

```powershell
& '<skill-directory>\scripts\server.ps1' -Command 'whoami; hostname'
```

`<skill-directory>` means the directory containing this loaded SKILL.md. Substitute its actual path locally; never publish that path. From another shell, use `powershell.exe -NoProfile -File <absolute-script-path> -Command <remote-command>` with that shell's correct argument quoting.

The script validates settings, uses noninteractive public-key authentication, preserves host-key verification, and propagates the SSH exit code. Exit 255 usually means an SSH-layer failure; other nonzero exits can come from the remote command. Check the tool's exit status immediately. Do not run a remote command until the user's requested task calls for it.

## Operating rules

- Remote commands use the server's shell. For a simple command, single-quote the PowerShell string. Use `&&` when one step depends on another. Do not interpolate untrusted input into shell commands.
- Missing configuration: direct the user to the README setup command. Never guess a server, hardcode connection values, regenerate keys, or fall back to password prompts.
- First connection or changed host key: stop and have the user independently verify the server fingerprint. Never disable strict checking, delete known-host entries, or auto-accept a changed fingerprint.
- Never read, display, upload, or commit private keys. Do not dump environments, Docker inspection output containing secrets, or full Tailscale preferences.
- SSH access does not imply root privileges. For an authorized administrative task, use `sudo -n` so missing permissions fail without prompting. Never add passwordless sudo or alter authentication/networking without explicit task authorization.
- Tailscale provides network reachability; it is not automatically the SSH authentication service. Do not enable Tailscale SSH or restart a networking container to fix an ordinary OpenSSH login failure.
- A normal SSH key need not expire, but can be revoked. Tailscale device-key expiry, ACLs, agent approval rules, and tool timeouts remain independent.
- Keepalives do not make jobs persistent. The wrapper is noninteractive and supplies no stdin. For a requested long-running task, check for `tmux` or an appropriate `systemd` service, then launch and verify the job there. Do not claim completion just because it started.
