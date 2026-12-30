# openport-tunnel

One-command installer that turns a fresh VPS into an always-on
[OpenPort](https://openport.pw) tunnel for any TCP port you choose —
`22` for SSH, `25565` for Minecraft, `8080`, `443`, whatever you need —
and keeps it running across reboots and crashes via `systemd`.

Each port gets its **own** systemd service instance
(`openport@<port>.service`), so ports can be added, removed, restarted
and monitored independently.

## Quick start

On a fresh VPS, as root (or with `sudo`):

```bash
curl -fsSL https://raw.githubusercontent.com/<you>/openport-tunnel/main/install.sh -o install.sh
chmod +x install.sh
sudo ./install.sh 22
```

Tunnel several ports at once:

```bash
sudo ./install.sh 22 25565 8080
```

Or via an environment variable (handy for automation/cloud-init):

```bash
sudo PORTS="22,25565,8080" ./install.sh
```

Once a port's service is enabled, the OpenPort client connects out to
`openport.pw` and gives that port a public endpoint — a shared
server IP plus a port number assigned by OpenPort (not a dedicated
IPv4 of your own). Find the exact assigned address with:

```bash
journalctl -u openport@22.service -n 50
```

## Managing tunnels

```bash
# status of one tunnel
systemctl status openport@22.service

# live logs (this is where the public endpoint is printed)
journalctl -u openport@22.service -f

# add one more port later
sudo ./install.sh 25565

# stop one tunnel without uninstalling anything else
sudo systemctl disable --now openport@25565.service

# list every active tunnel
systemctl list-units 'openport@*.service'
```

## Uninstall

```bash
sudo ./uninstall.sh
```

This stops every `openport@<port>` instance, removes the systemd
template unit, deletes the installed binaries, and clears state in
`/etc/openport-tunnel`.

## How it works

- `install.sh` downloads the `openport` CLI and the matching
  `openport-core` binary for your OS/arch from `openport.pw`,
  verifies their SHA-256 checksums when a checksum file is published,
  and installs them to `/usr/local/openport` (symlinked into
  `/usr/local/bin`).
- It writes a systemd **template** unit,
  `/etc/systemd/system/openport@.service`, where `%i` is substituted
  with the port number. That's what lets the same unit back any port
  — there's nothing hardcoded to `22`.
- For every port you pass in, it runs
  `systemctl enable --now openport@<port>.service`, so each tunnel
  starts on boot and is restarted automatically (`Restart=always`,
  5s backoff) if it ever exits.
- Enabled ports are tracked in `/etc/openport-tunnel/ports` so
  `uninstall.sh` knows what to clean up.

## Security notes — read before using

- This exposes a service on your machine to the public internet
  through a third-party relay (`openport.pw`), bypassing your VPS's
  firewall/NAT. Only tunnel ports you actually intend to expose.
- Tunneling port 22 (SSH) means anyone who learns the assigned
  address can attempt to log in. Keep SSH hardened (key-only auth,
  fail2ban or similar, a non-default user) if you do this.
- The binaries you run come from `openport.pw`; this repo can't
  vouch for that service's code, only for the installer script
  itself. Review `install.sh` before running it with `sudo`, as you
  should with any script piped into a shell.
- For a private point-to-point connection instead of a public relay
  (e.g. SSH access to your own machines), consider Tailscale or
  WireGuard — they don't expose anything to the public internet.

## Files

```
install.sh                    # the one-command installer (idempotent)
uninstall.sh                  # clean removal
systemd/openport@.service     # reference copy of the template unit
```

## License

MIT
