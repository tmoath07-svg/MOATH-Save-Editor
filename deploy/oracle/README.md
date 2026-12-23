# Oracle Cloud Always Free deployment

This prepares MOATH Save Companion Server for a personal Oracle Cloud Always
Free Ubuntu ARM VM. It does not create an Oracle account or publish anything by
itself.

Based on Save Garage by NotHGM (https://github.com/NotHGM/save-garage)

This is a modified, unofficial integration. It is not made, checked, or
supported by NotHGM. The upstream engine is fetched separately into the ignored
`SaveGarage/` directory and mounted read-only; it is not vendored in this repo.

## Recommended VM

- Shape: `VM.Standard.A1.Flex`
- Size: 2 OCPUs, 12 GB RAM (stay inside the current Always Free allowance)
- Image: Canonical Ubuntu 24.04 ARM64
- Boot volume: within the 200 GB Always Free block-storage allowance
- Public IPv4 enabled
- VCN ingress: TCP 22 from your IP only; TCP 80 and 443 from anywhere for
  Caddy/Let's Encrypt and the iOS app

Oracle may reclaim Always Free compute that remains idle for a long period.
Keep backups outside the VM and do not treat it as the only copy of a save.

## Hostname and HTTPS

The iOS app should use HTTPS for a public server. Point a hostname you control
to the VM public IPv4 address with an A record. A free DuckDNS hostname is one
option. Caddy obtains and renews the Let's Encrypt certificate automatically.

Do not expose the FastAPI port 8000 directly to the internet. Only Caddy ports
80/443 are published; the API key is still required for every route except
`GET /health`.

## Deploy

Clone the integration branch on the VM, then run from the repository root:

```bash
SAVE_SERVER_DOMAIN=moath-save.duckdns.org sh deploy/oracle/bootstrap-ubuntu.sh
```

If Docker was just installed, log out and back in, then rerun the command.
The script:

1. Fetches and verifies pinned Save Garage v1.68.0 into ignored `SaveGarage/`.
2. Generates `deploy/oracle/.env` with a random API key and mode `600` if absent.
3. Configures UFW for SSH/HTTP/HTTPS.
4. Builds the server with upstream dependencies and starts Caddy + FastAPI.

The API key is never committed or printed by the script. Read it only on the VM
when entering it into the app, where it is stored in Keychain.

## Verify

```bash
curl https://moath-save.duckdns.org/health
docker compose --env-file deploy/oracle/.env -f deploy/oracle/docker-compose.yml ps
docker compose --env-file deploy/oracle/.env -f deploy/oracle/docker-compose.yml logs --tail=100
```

Then enter `https://moath-save.duckdns.org` and the API key in MOATH Save
Editor, enable the companion server, and run the connection test. It should
report the engine as mounted with all required modules loaded.

## Update

```bash
git pull
sh scripts/mount-save-garage.sh
docker compose --env-file deploy/oracle/.env -f deploy/oracle/docker-compose.yml up -d --build
```

Backups are stored in the `save_backups` Docker volume. Download important
modified copies to the iPad/iPhone or another location; the VM is not a backup.
