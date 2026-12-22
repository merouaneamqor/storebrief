# Deploy Vazivo on a Raspberry Pi: Kamal + Cloudflare Tunnel + R2

One Raspberry Pi at home (4 GB RAM, 64-bit OS) runs everything. Nothing is opened on the router.

| Piece | Where | Config |
| --- | --- | --- |
| HTTPS for `vazivo.com` and every tenant subdomain | Cloudflare edge | Cloudflare Tunnel public hostnames |
| Tunnel connector (`cloudflared`), outbound only | Pi | accessory `tunnel` |
| Web (Puma) behind kamal-proxy, plain HTTP inside Docker | Pi | role `web`, `proxy` |
| Solid Queue worker + recurring jobs (incl. push reminders) | Pi | role `job` (`./bin/jobs`) |
| Postgres 17, data on the USB stick | Pi | accessory `db` (`vazivo-db`, volume `vazivo_pgdata`) |
| Nightly `pg_dump` to R2, 14 days kept | Pi → R2 | accessory `backup` (`script/pg-backup-r2.sh`) |
| Photos, proofs, logos (Active Storage) | Cloudflare R2 | service `cloudflare` in `config/storage.yml` |
| Docker image | built on your laptop or on the Pi, never on Docker Hub | `registry: localhost:5555` |

The Render setup (`render.yaml`, `ACTIVE_STORAGE_SERVICE=amazon`) is untouched and keeps serving until you move the `vazivo.com` hostnames to the tunnel. The same `config/deploy.yml` works on any other ARM64 server reachable over SSH. The `ARM64 image` GitHub workflow builds the production image on an ARM64 runner whenever the Dockerfile, Gemfile or deploy config changes.

**What a home server means**: if the power or the internet drops, Vazivo is down until it comes back (stores keep working offline in the PWA and sync later). The database is backed up to R2 every night; add a small UPS before real stores depend on it.

## 1. Prepare the Pi

1. Flash **Raspberry Pi OS Lite (64-bit)** with Raspberry Pi Imager. In the Imager settings, set a user (for example `pi`), enable SSH and add your laptop's SSH **public** key.
2. Give the Pi a fixed address on your network (a DHCP reservation in the router), for example `192.168.1.50`.
3. Check it is 64-bit and that you can log in without a password:

   ```bash
   ssh pi@192.168.1.50 uname -m        # must print aarch64
   ```

4. Put Docker's data on the USB stick (keeps Postgres and images off the SD card). This **erases** the stick:

   ```bash
   lsblk                                     # find the stick, usually sda / sda1
   sudo mkfs.ext4 -L vazivo /dev/sda1
   sudo mkdir -p /mnt/data /etc/docker
   echo 'LABEL=vazivo /mnt/data ext4 defaults,noatime,nofail 0 2' | sudo tee -a /etc/fstab
   sudo mount -a
   echo '{ "data-root": "/mnt/data/docker" }' | sudo tee /etc/docker/daemon.json
   ```

   If Docker is already installed, run `sudo systemctl restart docker` and check `docker info | grep "Docker Root Dir"` shows `/mnt/data/docker`. Otherwise `kamal setup` installs Docker and it uses that folder from the start.

## 2. Cloudflare: R2 and the tunnel

`vazivo.com` is already a zone on your Cloudflare account.

**R2** (turning it on asks for a payment method and terms in the dashboard; the free tier covers 10 GB-month and has no egress fees):

1. **R2 Object Storage → Create bucket** twice, both private: `vazivo-production` (photos) and `vazivo-backups` (database dumps).
2. No CORS rule is needed: photos are uploaded through Rails, not straight from the browser.
3. **R2 → Manage API tokens → Create API token**: **Object Read & Write**, limited to those two buckets. Copy the **Access Key ID** and **Secret Access Key** (shown once) and note the **Account ID**.

**Tunnel**:

1. **Networking → Tunnels → Create a tunnel**, type Cloudflared, name `vazivo`. On the install screen choose **Docker** and copy only the token (`eyJ...`). Do not run the command: Kamal runs `cloudflared` for you.
2. Add a published application (public hostname) `pi.vazivo.com` → service **HTTP** `kamal-proxy:80`. Use it to test the Pi before moving real traffic: `https://pi.vazivo.com/up` must return 200 after step 4.
3. When you move from Render (section 5), add `vazivo.com` and `*.vazivo.com`, both → **HTTP** `kamal-proxy:80`. If the dashboard does not create the wildcard DNS record, add it in **DNS**: `CNAME *` → `TUNNEL_ID.cfargotunnel.com`, proxied.
4. **SSL/TLS → Edge Certificates → Always Use HTTPS**: on.

Cloudflare's free Universal certificate covers `vazivo.com` and first-level subdomains (`atlas.vazivo.com`), so a new brand needs no certificate and no deploy: the wildcard route already sends it to the Pi.

## 3. Set the values on your laptop

Install Kamal once (Ruby needed on your laptop): `gem install kamal`.

Export these before each Kamal command (a password manager or a local, untracked file you `source` works well; never commit them, this repository is public):

```bash
# Where and what to deploy
export KAMAL_SERVER_IP=192.168.1.50     # the Pi on your network
export KAMAL_SSH_USER=pi
export APP_HOST=vazivo.com

# Secrets (read by .kamal/secrets)
export SECRET_KEY_BASE=...          # reuse Render's value so sessions and encrypted SSO secrets keep working
export POSTGRES_PASSWORD=$(openssl rand -hex 24)   # save it somewhere safe
export TUNNEL_TOKEN=eyJ...
export R2_ACCOUNT_ID=...
export R2_ACCESS_KEY_ID=...
export R2_SECRET_ACCESS_KEY=...
export R2_BUCKET=vazivo-production
export R2_BACKUP_BUCKET=vazivo-backups
export SMTP_ADDRESS=... SMTP_USERNAME=... SMTP_PASSWORD=...   # empty = emails are only logged
export VAPID_PUBLIC_KEY=... VAPID_PRIVATE_KEY=...             # same as Render, or phones must re-subscribe
```

Push reminders run from Solid Queue on the `job` role. Set `PUSH_REMINDERS_SCHEDULE` in `config/deploy.yml` to the time of the Render `push-reminders` cron job (default `every day at 10am`, app time zone).

## 4. First deploy

From the repository on your laptop, on the same network as the Pi:

```bash
kamal setup      # installs Docker, starts Postgres, the tunnel and the backup, builds, boots web + job
kamal backup     # one backup now: check that a .dump file appears in the vazivo-backups bucket
```

- On an Apple Silicon Mac (arm64) the image builds locally in minutes. On an Intel/AMD laptop it is built on the Pi itself over SSH (`builder.remote`): it works but takes 15 to 30 minutes.
- The image goes through a temporary registry on your laptop and the SSH tunnel, so no Docker Hub account is needed.
- First boot runs `db:prepare`, which creates the schema on the empty database.

Later deploys: `kamal deploy`. Useful: `kamal logs`, `kamal console`, `kamal dbc`, `kamal accessory logs tunnel`, `kamal accessory logs backup`.

## 5. Moving from Render

Do this in a quiet hour; stores can keep working offline and sync after.

1. **Database**: copy the external connection string of `vazivodb` in Render, stop the new app so nothing writes during the restore, then restore:

   ```bash
   kamal app stop
   pg_dump --no-owner --no-acl -Fc "RENDER_EXTERNAL_DATABASE_URL" -f vazivo.dump
   scp vazivo.dump pi@192.168.1.50:/tmp/
   ssh pi@192.168.1.50 'docker cp /tmp/vazivo.dump vazivo-db:/tmp/vazivo.dump && docker exec vazivo-db pg_restore --clean --if-exists --no-owner -U vazivo -d vazivo_production /tmp/vazivo.dump'
   kamal app boot      # the entrypoint runs db:prepare, which applies pending migrations
   ```

2. **Photos**: files keep the service they were stored with (`active_storage_blobs.service_name`). If Render stores them in S3 (`amazon`), copy that bucket into `vazivo-production` with Cloudflare's free **R2 → Data Migration (Super Slurper)**, keeping the same keys, then in `kamal dbc`:

   ```sql
   UPDATE active_storage_blobs SET service_name = 'cloudflare' WHERE service_name = 'amazon';
   ```

   If Render used local disk, those files did not survive Render redeploys anyway.

3. **Switch traffic**: add the `vazivo.com` and `*.vazivo.com` routes to the tunnel (step 2.3). This replaces the DNS records that point at Render. Check `https://vazivo.com/up` returns 200 and log in.
4. Pause the Render web service, worker and cron job once the Pi is confirmed working.

## Backups and restore

The `backup` accessory dumps `vazivo_production` every night at 02:00 UTC (03:00 in Casablanca) into `vazivo-backups/postgres/` and deletes dumps older than 14 days (`BACKUP_HOUR_UTC`, `BACKUP_KEEP_DAYS` in `config/deploy.yml`; run `kamal accessory reboot backup` after changing them).

To restore one: download the `.dump` file from the bucket in the Cloudflare dashboard, then:

```bash
kamal app stop
scp vazivo_production-YYYYMMDDTHHMMSSZ.dump pi@192.168.1.50:/tmp/restore.dump
ssh pi@192.168.1.50 'docker cp /tmp/restore.dump vazivo-db:/tmp/restore.dump && docker exec vazivo-db pg_restore --clean --if-exists --no-owner -U vazivo -d vazivo_production /tmp/restore.dump'
kamal app boot
```
