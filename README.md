# Agent Server SSH

A reusable SSH skill for Codex and Antigravity. Configure your server once on your Windows computer, then let your agent run authorized commands without password prompts. Works with ordinary OpenSSH over a LAN, VPN, or Tailscale.

**No server address, login name, private key, or personal key path belongs in this repository.** Connection settings are read from your local environment at runtime. The repository does not discover or store your IP address: you supply it once during setup, and Windows saves it locally.

## Requirements

- Windows with PowerShell 5.1+ and the OpenSSH client (`ssh`, `ssh-keygen`).
- A reachable Debian/Linux server running OpenSSH, and an existing way to log in for initial setup.
- For Tailscale: both devices must have an allowed network path. This skill uses ordinary OpenSSH; it does not require Tailscale SSH.

The bundled scripts target Windows. The remote server can run Linux. This is a skill and a small native SSH wrapper, not a hosted service or an SSH daemon.

## 1. Create a dedicated SSH key

Run in Windows PowerShell. If you already have a suitable dedicated key, skip key generation and use its path in step 3.

```powershell
New-Item -ItemType Directory -Force "$env:USERPROFILE\.ssh" | Out-Null
$keyPath = "$env:USERPROFILE\.ssh\agent_server"
if (Test-Path -LiteralPath $keyPath) { throw 'Key already exists. Do not overwrite it.' }
ssh-keygen -t ed25519 -f "$keyPath" -C 'agent-server-ssh'
```

For fully unattended use, press Enter at both passphrase prompts to leave it empty. This increases risk: anyone who obtains the private key and network access can log in as that user. Restrict the file's Windows permissions and use a dedicated, least-privileged server account. A passphrase-protected key with a separately unlocked SSH agent is another option; unattended authentication depends on that agent remaining available.

Never send the private-key file to an AI agent, chat, issue, or repository. Only the `.pub` file is intended for enrollment on the server.

## 2. Enroll the public key and verify host identity

The address `192.0.2.10` below is a documentation-only example, not a real server. Replace it and `serveruser` **only in your local terminal**. For a nonstandard SSH port, add `-p <port>` to this enrollment command.

Before accepting a first-time SSH host key, compare its fingerprint using a trusted server console or an already trusted channel. On Debian, the server's Ed25519 fingerprint can be displayed with:

```sh
sudo ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub
```

Then enroll the public key from Windows:

```powershell
Get-Content "$keyPath.pub" |
    ssh serveruser@192.0.2.10 'umask 077; mkdir -p ~/.ssh; cat >> ~/.ssh/authorized_keys; chmod 700 ~/.ssh; chmod 600 ~/.ssh/authorized_keys'
if ($LASTEXITCODE -ne 0) { throw 'Public-key enrollment failed.' }
```

This initial enrollment can ask for your existing server password. Run it once; repeated runs append duplicate public-key lines. Do not disable host-key verification to bypass a warning.

## 3. Save connection settings locally

From the cloned repository, run this with your real values:

```powershell
.\skills\server-ssh\scripts\server.ps1 -Configure `
    -ServerHost '192.0.2.10' `
    -User 'serveruser' `
    -KeyPath "$env:USERPROFILE\.ssh\agent_server"
```

Add `-Port 2222` if needed. The script validates the inputs, resolves the key file path without reading its contents, and saves:

| Variable | Value |
| --- | --- |
| `HOME_SERVER_SSH_HOST` | Server IP address or DNS/MagicDNS hostname |
| `HOME_SERVER_SSH_USER` | Remote Unix login name |
| `HOME_SERVER_SSH_KEY` | Absolute path to your private-key file, not the key contents |
| `HOME_SERVER_SSH_PORT` | SSH port; defaults to `22` |

Settings are persisted in the **Windows User environment**, outside the checkout, and also applied to the current PowerShell process. Restart existing agent applications to inherit them. Runtime lookup uses each process variable first, then its Windows User value. An unset port defaults to `22`; the other three variables are required.

For a temporary configuration, add `-SessionOnly`. It affects only the PowerShell process running the script and does not change saved User values. A new process will not inherit changes made inside a child PowerShell process.

No `.env` file is created or automatically loaded. Changing your IP/hostname later only requires rerunning configuration, not editing or committing any files. Prefer a stable DNS/MagicDNS hostname when available.

## 4. Test unattended access

```powershell
.\skills\server-ssh\scripts\server.ps1 -Command 'whoami; hostname'
$LASTEXITCODE
```

Expect your remote login and hostname, followed by exit code `0`, with no password prompt. The wrapper preserves SSH/remote exit codes. It uses strict host-key checking, public-key-only authentication, a 10-second connection timeout, and SSH keepalives. It provides no interactive terminal or stdin.

Examples:

```powershell
.\skills\server-ssh\scripts\server.ps1 -Command 'df -h /; free -h'
.\skills\server-ssh\scripts\server.ps1 -Command 'uptime'
```

The command runs in the **remote shell**. Single-quote simple PowerShell command strings and use `&&` when later operations must depend on earlier success. Do not interpolate untrusted text into remote shell commands.

## 5. Install the skill

```powershell
.\install.ps1 -Agent Codex
# Or:
.\install.ps1 -Agent Antigravity
```

Run `./install.ps1` to install for both. The installer copies the self-contained `server-ssh` skill and its script; it never copies keys or environment values.

| Target | Personal skill directory |
| --- | --- |
| Codex | `~/.agents/skills/server-ssh/` |
| Antigravity | `~/.gemini/config/skills/server-ssh/` |
| Antigravity legacy compatibility | `~/.gemini/antigravity/skills/server-ssh/` |

For another compatible skills directory:

```powershell
.\install.ps1 -Destination 'C:\path\to\your\skills'
```

`-Destination` is the parent skills directory; the installer creates `server-ssh` inside it. Start a new conversation after installation. Ask your agent:

> Use the server-ssh skill to check the server's disk usage. Do not change anything.

The skill resolves its bundled script relative to its own directory. No personal addresses or paths are embedded in installed copies. Installation refuses to overwrite an existing `server-ssh` directory. To update, move the previous installation aside, then reinstall. An existing differently named SSH skill is not modified; explicitly select `server-ssh` if both are available.

References: [Codex skills](https://developers.openai.com/codex/skills/) · [Antigravity customization discovery](https://antigravity.google/docs/customization-discovery/).

## Security and troubleshooting

- Environment variables are **not encrypted secrets**. Other processes running as your Windows user may read them. Store only a key path, never key contents or passwords.
- `.gitignore` excludes common key files, `.env` files, and local secret folders. It is not a complete secret detector and cannot protect files already tracked by Git. Inspect changes before every push; never put personal settings in examples, test fixtures, screenshots, or issue reports.
- Missing setting/key: rerun configuration with the existing key. Do not generate a replacement automatically.
- First-time/changed host-key rejection: verify the fingerprint through a trusted channel. The wrapper deliberately does not accept it automatically.
- Authentication failure: check the login, selected key, public-key enrollment, and server permissions. Batch mode intentionally refuses password fallback.
- `sudo` privileges are separate from SSH login. Use `sudo -n` only for authorized administration; this project never enables passwordless sudo.
- Ordinary SSH keys do not automatically expire unless an expiry policy is configured, but can be revoked by removing their authorized public keys. Tailscale device-key expiry, ACLs, and device approval remain separate. Disabling device-key expiry is an optional security decision in the Tailscale admin console, not something this project changes.
- Keepalives do not bypass agent approval policies or tool execution timeouts. For long-running work, use a verified `tmux` session or suitable `systemd` service on the server.
- Do not restart networking or a Tailscale container as a first troubleshooting step: doing so may disconnect you.

## Local checks

No third-party PowerShell modules are required:

```powershell
powershell.exe -NoProfile -File .\tests\Check.ps1
```

Checks use temporary dummy files, process-only environment settings, and an isolated skill destination. They do not connect to a server, enroll keys, modify saved User settings, or install into your real agent directories. A real connection smoke test is the command in step 4.
