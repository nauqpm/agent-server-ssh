# Agent Server SSH

A reusable SSH skill for Codex and Antigravity, with a **single Windows quick-start entrypoint** for Debian servers, including servers managed with CasaOS. It uses ordinary OpenSSH over Tailscale, not Tailscale SSH.

**Keep personal settings out of Git.** Your address, login, and private-key path are saved only in the local Windows User environment. Private-key contents are never saved in environment variables or copied into the repository.

## Fastest start

Clone this repository using its GitHub URL, open **Windows PowerShell 5.1+** in the checkout, and run:

```powershell
.\quickstart.ps1
```

Keep the complete checkout: the wizard embeds all Debian setup commands in this one file and reuses the repository's existing SSH wrapper and skill installer. There is no separate Debian bootstrap script to download.

The wizard:

1. Asks for a currently reachable server address and your existing Debian login, unless already configured.
2. Checks the Windows OpenSSH and Tailscale clients; offers to install missing software and connect Tailscale.
3. Creates a dedicated Ed25519 key without a passphrase if needed, **never overwriting existing keys**.
4. Enrolls only the public key on the selected server account, preserving other keys and existing restrictions.
5. Detects native Debian Tailscale, a Docker/CasaOS Tailscale container, or no Tailscale installation.
6. Offers preparation only when needed, discovers the server's Tailscale IPv4 address, and verifies unattended SSH over that address.
7. Saves the discovered address, login, key path, and port in the Windows User environment, then installs the selected skills.

**Initial setup is interactive.** Expect Tailscale browser login/device approval, SSH fingerprint verification, your existing server password for first key enrollment, and possibly Windows UAC or Debian sudo prompts. Later agent commands use noninteractive public-key authentication. The wizard does not store passwords or Tailscale auth keys, grant sudo, disable expiry, or bypass host-key checking.

If Windows blocks local scripts, review the files first and use a temporary process-only execution policy when your organization's policy permits it. The wizard does not change your execution policy.

## Choose your server's current situation

| Server situation | What the same wizard does |
| --- | --- |
| No Tailscale installed | Uses initial LAN/existing SSH access, then offers to install native Tailscale from the official installer and authenticate it. |
| Tailscale installed directly on Debian | Uses the host CLI, preserves existing preferences, and authenticates/starts the service only if preparation is needed and approved. |
| Tailscale in a Docker/CasaOS app | Uses `docker exec` in the existing container; does not install a second native daemon or redeploy the app. |

**CasaOS runs on Debian.** It does not make Debian a different operating system. A CasaOS machine can have native Tailscale or containerized Tailscale; detection is based on the actual installation, not just whether CasaOS exists.

### A. No Tailscale yet, but SSH works over your LAN

At the address prompt, enter your server's **LAN IP or local hostname**, not a Tailscale IP that does not exist yet. For example, using documentation-only values:

```powershell
.\quickstart.ps1 -ServerHost '192.0.2.10' -User 'serveruser'
```

Replace example values only in your local terminal, never in committed files. When asked, approve the missing Windows clients, Debian Tailscale installation, and login steps. Sign both devices into the intended tailnet; its access policy must allow your Windows device to reach server TCP port 22 (or your configured SSH port).

On Debian, the installer uses `apt-get`, installs missing `openssh-server`, `ca-certificates` and `curl` as needed, and downloads the official `https://tailscale.com/install.sh` over HTTPS before running it with root privileges. This executes vendor-provided code: review/trust the source before approving. It does not open public router ports or alter your firewall rules.

When the server joins Tailscale, the wizard **reads its IPv4 automatically** and uses that address for the final connection and saved environment. You do not have to copy the new IP into source code or configure it again manually.

### B. Neither Tailscale nor initial SSH access exists

A Windows script cannot reach an unconnected server. Start at a **trusted local console**: a physical keyboard/display, a VM console, or another console you already trust. You need Debian with internet access and either root or a normal account with sudo. Have an existing non-root Debian account ready for agent logins.

On Windows, print the embedded Debian setup commands:

```powershell
.\quickstart.ps1 -PrintDebianSetup
```

Copy the **printed shell commands** into the Debian console and run them as that normal sudo-capable user or root. Do not paste the PowerShell invocation itself into Debian. This console step explicitly performs setup: it can install packages/start services, and asks for sudo/Tailscale authentication when necessary. It also detects existing native/container installations rather than blindly installing a duplicate.

After authentication, its final output includes:

```text
SERVER_SSH_KIND=native
SERVER_SSH_STATE=Running
SERVER_SSH_IP=<your-server-tailscale-ip>
```

Return to Windows, run `./quickstart.ps1`, and enter the reported IP and your Debian account. The rest of setup, key enrollment, verification, environment persistence, and skill installation is handled by the same wizard.

Leaving the first address prompt blank also prints these console commands without installing anything on Windows. No separate server-side file is required. If no console, LAN path, or other initial access exists, establish one first; the script cannot bypass that boundary.

### C. Tailscale is installed directly on Debian

Enter the existing Tailscale IP, MagicDNS name, or reachable LAN address. The wizard calls the host's `tailscale` CLI. If the daemon is connected, it does not reinstall it or run `tailscale up` unnecessarily.

For manual identification on the server:

```sh
command -v tailscale
tailscale status
tailscale ip -4
```

If authentication is needed, the confirmed preparation step runs `tailscale up --timeout=120s`. It never uses `--reset` or silently discards existing flags. A custom configuration may require completing the CLI's suggested command manually, then rerunning the wizard. Device approval may also be required in your tailnet.

### D. Tailscale runs inside Docker/CasaOS

`tailscale: command not found` on the Debian host is normal in this case. The wizard inspects container names/images, including stopped containers, and uses the container CLI instead:

```sh
sudo docker ps -a --format 'table {{.Names}}\t{{.Image}}\t{{.Networks}}'
sudo docker exec tailscale tailscale status
sudo docker exec tailscale tailscale ip -4
```

Replace `tailscale` with your actual container name when running these manual commands. With multiple Tailscale containers, select the intended one explicitly:

```powershell
.\quickstart.ps1 -TailscaleContainer 'tailscale'
```

For accessing **Debian host OpenSSH** through this container, the existing app must use:

- Docker **host networking** (`network_mode: host`).
- Kernel networking: normally **`TS_USERSPACE=false`**, access to **`/dev/net/tun`**, and the required **`NET_ADMIN`** capability. Detection checks the live Tailscale interface (`TS_TUN` or `tailscale0`), not just an environment-variable value: an existing image can configure kernel mode without setting `TS_USERSPACE`.
- Persistent Tailscale state so recreating the app does not unnecessarily register a new device.

A bridge-networked or userspace-only Tailscale container does not automatically expose the Debian host's SSH service. The wizard rejects unsupported setups rather than claiming success. Review/change that app through CasaOS/Docker using the official guidance; it is not silently recreated, restarted, or switched to a different networking mode. A stopped existing container can be started during explicitly approved preparation.

The wizard needs permission to inspect Docker: your existing Docker access or noninteractive `sudo -n docker` access. **It does not grant Docker permissions.** Docker access is effectively root-level. If detection cannot inspect Docker, it stops rather than assuming Tailscale is absent and installing a duplicate. Use `-PrintDebianSetup` at the trusted server console to perform the same detection/preparation with interactive sudo, then rerun the Windows wizard after arranging an appropriately authorized inspection path.

Native and container Tailscale detected together are treated as ambiguous and require manual resolution. A custom image/name that does not identify itself as Tailscale can be selected using `-TailscaleContainer`.

If you have CasaOS but have not installed any Tailscale app, the missing-installation branch offers native Debian Tailscale. To use a CasaOS app instead, install/configure that app first, then rerun the wizard.

## SSH identity and authentication

Before accepting a first-time SSH fingerprint, compare it through a trusted server console. On Debian:

```sh
sudo ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub
```

Connecting first over LAN and later over a Tailscale IP can require verification for both addresses. The wizard never auto-accepts fingerprints, removes known-host entries, or disables checking.

This project expects **ordinary OpenSSH**. If Tailscale SSH is enabled (`RunSSH=true`), setup stops for review rather than changing that authentication mode. A Tailscale CLI inside Docker must be invoked with `docker exec`; the wizard does not assume the host has it installed.

The default new key is `~/.ssh/agent_server`. To reuse an existing dedicated key, supply its path and keep its matching `.pub` file available:

```powershell
.\quickstart.ps1 -KeyPath "$env:USERPROFILE\.ssh\my_server_key" -Agent Codex
```

Passphrase-protected keys require an already unlocked SSH agent for the final unattended test. The wizard does not remove passphrases or read private-key contents. A private key without a passphrase is convenient but increases risk: anyone with that file and network access can impersonate your login. Protect its Windows file permissions and use a least-privileged server account.

## Options and repeat runs

| Option | Purpose |
| --- | --- |
| `-ServerHost` | Initially reachable SSH IP/hostname; saved env is used when omitted. |
| `-User` | Existing Debian login; saved env is used when omitted. |
| `-KeyPath` | Existing dedicated private key, or a new path; saved env/default is used when omitted. |
| `-Port` | Existing SSH port; saved env or `22` when omitted. The wizard does not change the server's port. |
| `-TailscaleContainer` | Explicit container name/ID for custom or multiple installations. |
| `-Agent All/Codex/Antigravity/None` | Which skills to install; defaults to `All`. `None` only configures SSH. |
| `-PrintDebianSetup` | Print console bootstrap shell commands, with no Windows changes. |
| `-CheckOnly` | Read-only verification using existing settings/key; no installation, enrollment, login, environment persistence, or skill copying. |

A repeated setup reuses saved settings and existing key files. Public-key enrollment does not append a duplicate key or bypass restrictions on an existing entry. Matching skill copies are retained; conflicting installations are not overwritten. Setup is not transactional: software installed and keys enrolled in earlier approved steps remain if a later step fails. Persistent connection settings are saved only after the final unattended SSH test passes.

Read-only check:

```powershell
.\quickstart.ps1 -CheckOnly
```

That check also verifies the discovered Tailscale IP. Its host key must already be trusted; it does not add a new known-host entry. It checks only the setup path, not unrelated services or applications on your server.

## Environment and daily use

| Variable | Meaning |
| --- | --- |
| `HOME_SERVER_SSH_HOST` | Automatically discovered server Tailscale IPv4 after successful quick start. |
| `HOME_SERVER_SSH_USER` | Debian login name. |
| `HOME_SERVER_SSH_KEY` | Absolute path to the local private-key file, never key contents. |
| `HOME_SERVER_SSH_PORT` | SSH port, default `22`. |

The wrapper checks each process variable first, then its Windows User value. Environment variables are not encrypted secrets and may be read by other processes running as your Windows user. No `.env` file is created or loaded. Restart existing agent applications to inherit saved settings.

Run commands directly from the checkout:

```powershell
.\skills\server-ssh\scripts\server.ps1 -Command 'whoami; hostname'
.\skills\server-ssh\scripts\server.ps1 -Command 'df -h /; free -h'
$LASTEXITCODE
```

Commands run in the **remote shell**, not PowerShell. Single-quote simple command strings; use `&&` when later operations depend on earlier success. Never interpolate untrusted input. The wrapper preserves remote/SSH exit codes, uses strict host-key checking, and has no interactive terminal or stdin.

For an already configured network where discovery is unnecessary, configure explicit local settings without running the wizard:

```powershell
.\skills\server-ssh\scripts\server.ps1 -Configure `
    -ServerHost '192.0.2.10' -User 'serveruser' `
    -KeyPath "$env:USERPROFILE\.ssh\agent_server"
```

The IP and login above are documentation examples only. Add `-SessionOnly` for process-only settings or `-Port` for a custom port. No server values should be edited into repository files.

## Skill installation

The wizard installs the self-contained `server-ssh` skill for your selected agents:

| Target | Personal skill directory |
| --- | --- |
| Codex | `~/.agents/skills/server-ssh/` |
| Antigravity | `~/.gemini/config/skills/server-ssh/` |
| Antigravity legacy compatibility | `~/.gemini/antigravity/skills/server-ssh/` |

Start a new conversation, then ask:

> Use the server-ssh skill to check the server's disk usage. Do not change anything.

You can also install manually using `./install.ps1 -Agent Codex`, `-Agent Antigravity`, or `-Destination 'C:\path\to\skills'`. The destination is the parent skills directory. The standalone installer refuses existing installations; move an old/conflicting copy aside before upgrading. An existing differently named SSH skill is not changed.

## Security and limits

- Never publish keys, passwords, real connection values, environment dumps, or private setup screenshots. `.gitignore` excludes common key/secret paths but is not a complete secret detector and does not protect already tracked files.
- SSH login does not grant root. Use `sudo -n` only for authorized administration. This project never enables passwordless sudo or changes group membership.
- Ordinary SSH keys can be revoked and may be subject to expiry policies. Tailscale device-key expiry, ACLs, and device approval are independent. Disabling device-key expiry is an optional decision in the Tailscale admin console, not something the wizard does.
- Keepalives do not bypass agent approval rules or tool timeouts. Use a verified `tmux` session or suitable `systemd` service for authorized long-running work.
- Do not restart networking or a Tailscale container as a first troubleshooting step: it can sever access.

## Local checks

```powershell
powershell.exe -NoProfile -File .\tests\Check.ps1
powershell.exe -NoProfile -File .\tests\Quickstart.ps1
```

The quick-start checks require **Git for Windows** for its Bash executable. Tests use temporary dummy/generated keys, process-only settings, an isolated installation destination, and shell fixtures for native/container/missing-installation branches. No real packages are installed, no real server is changed, and no saved User settings are changed. To verify your actual setup without modifying it, use `./quickstart.ps1 -CheckOnly`.

References: [Tailscale installation](https://tailscale.com/download) · [Tailscale Docker guidance](https://tailscale.com/kb/1282/docker) · [Tailscale CLI flags](https://tailscale.com/kb/1241/tailscale-up) · [Codex skills](https://developers.openai.com/codex/skills/) · [Antigravity customization discovery](https://antigravity.google/docs/customization-discovery/).
