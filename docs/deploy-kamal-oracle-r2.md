# Deploy Vazivo for free: Oracle Cloud ARM + Kamal + Cloudflare R2

One Oracle Cloud **Always Free** Ampere (ARM64) server runs everything:

| Piece | Where | Config |
| --- | --- | --- |
| Web (Puma) behind kamal-proxy, HTTPS by Let's Encrypt | Oracle server | `config/deploy.yml` role `web`, `proxy` |
| Solid Queue worker + recurring jobs (incl. push reminders) | Oracle server | role `job` (`./bin/jobs`) |
| Postgres 17 | Oracle server, Docker volume | accessory `db` (`vazivo-db`) |
| Store photos, proofs, logos (Active Storage) | Cloudflare R2 | service `cloudflare` in `config/storage.yml` |
| Docker image | built on your laptop or on the server, never on Docker Hub | `registry: localhost:5555` |

The Render setup (`render.yaml`, `ACTIVE_STORAGE_SERVICE=amazon`) is untouched and keeps working until you switch DNS.

Nothing below creates a paid resource, but Oracle and Cloudflare both ask for a card when you sign up. On a free-tier Oracle account, an Always Free instance that stays mostly idle for 7 days (low CPU, network and memory use) can be reclaimed. Upgrading the Oracle account to Pay As You Go stops that, and Always Free resources stay free there.

## What only you can do

### 1. Create the Oracle server

1. Oracle Cloud console → **Compute → Instances → Create instance**.
2. Image: **Canonical Ubuntu 24.04**. Shape: **VM.Standard.A1.Flex** (Ampere), for example 2 OCPU / 12 GB (Always Free allows up to 4 OCPU / 24 GB in total). If your home region says "out of capacity", retry later or pick fewer OCPUs.
3. Add your SSH public key. Keep the default user `ubuntu`.
4. Boot volume: 50 GB or more (Always Free includes 200 GB of block storage in total).
5. **Networking → the instance's VCN → Security List → Ingress rules**: allow TCP **80** and **443** from `0.0.0.0/0`. Leave 22 as it is. Do not open 5432.
6. Oracle's Ubuntu image also blocks ports in iptables. On the server:

   ```bash
   ssh ubuntu@YOUR_SERVER_IP
   sudo iptables -I INPUT 6 -m state --state NEW -p tcp --dport 80 -j ACCEPT
   sudo iptables -I INPUT 6 -m state --state NEW -p tcp --dport 443 -j ACCEPT
   sudo netfilter-persistent save
   ```

Kamal installs Docker itself on the first `kamal setup` (the `ubuntu` user has sudo).

### 2. Point DNS at the server

For the apex domain, `www` and **each tenant subdomain** (for example `atlas`), create an `A` record to the server IP. If the domain is on Cloudflare, set these records to **DNS only** (grey cloud) so Let's Encrypt can reach the server.

kamal-proxy gets one certificate per host it is told about, so every tenant subdomain must be listed in `KAMAL_HOSTS` (step 4). Adding a brand later = add its `A` record, add it to `KAMAL_HOSTS`, run `kamal deploy`.

### 3. Create the R2 bucket and an API token

1. Cloudflare dashboard → **R2 Object Storage** → **Create bucket**, for example `vazivo-production`. Location: Automatic (or Europe). Keep public access **off**: Vazivo serves photos through short-lived signed URLs.
2. No CORS rule is needed: photos are uploaded through the Rails app, not straight from the browser.
3. **R2 → Manage API tokens → Create API token**: permission **Object Read & Write**, limited to that bucket. Copy the **Access Key ID** and **Secret Access Key** (shown once).
4. Note your **Account ID** (R2 overview page). The endpoint is built from it: `https://ACCOUNT_ID.r2.cloudflarestorage.com`.

R2's free tier covers 10 GB of storage per month and has no egress fees.

### 4. Set the values on your laptop

Install Kamal once (Ruby needed on your laptop): `gem install kamal`.

Export these in your terminal before each Kamal command (a password manager or a local, untracked file you `source` works well; never commit them, this repository is public):

```bash
# Where and what to deploy (not secrets, but kept out of the public repo)
export KAMAL_SERVER_IP=YOUR_SERVER_IP
export APP_HOST=vazivo.ma                                       # your apex domain
export KAMAL_HOSTS="vazivo.ma,www.vazivo.ma,atlas.vazivo.ma"    # apex, www, every tenant

# Secrets (read by .kamal/secrets)
export SECRET_KEY_BASE=...          # reuse Render's value so sessions and encrypted data keep working
export POSTGRES_PASSWORD=$(openssl rand -hex 24)   # save it somewhere safe
export R2_ACCOUNT_ID=...
export R2_ACCESS_KEY_ID=...
export R2_SECRET_ACCESS_KEY=...
export R2_BUCKET=vazivo-production
export SMTP_ADDRESS=... SMTP_USERNAME=... SMTP_PASSWORD=...   # empty = emails are only logged
export VAPID_PUBLIC_KEY=... VAPID_PRIVATE_KEY=...             # same as Render, or phones must re-subscribe
```

`SECRET_KEY_BASE` must be the same as on Render if you move existing data: SSO secrets are encrypted with a key derived from it.

Push reminders run from Solid Queue on the `job` role. Set `PUSH_REMINDERS_SCHEDULE` in `config/deploy.yml` to the same time as the Render `push-reminders` cron job (it is `every day at 10am` by default, in the app time zone).

### 5. First deploy

```bash
kamal setup      # installs Docker, starts Postgres, builds, boots web + job, gets certificates
```

- If your laptop is an Apple Silicon Mac (arm64), the image is built locally. On an Intel/AMD laptop it is built on the Oracle server over SSH (`builder.remote`), which is faster than emulation.
- The image is pushed to a temporary registry on your laptop and pulled by the server through the SSH tunnel. No Docker Hub account is needed. On a slow connection, you can switch `registry` to GitHub Container Registry instead.
- First boot runs `db:prepare`, which creates the schema on an empty database.

Later deploys: `kamal deploy`. Useful: `kamal logs`, `kamal console`, `kamal dbc`, `kamal app details`.

## Moving from Render

Do this in a quiet hour; stores can keep working offline and sync after.

1. **Database**: in Render, copy the external connection string of `vazivodb`, then stop the new app so nothing writes during the restore:

   ```bash
   kamal app stop
   pg_dump --no-owner --no-acl -Fc "RENDER_EXTERNAL_DATABASE_URL" -f vazivo.dump
   scp vazivo.dump ubuntu@YOUR_SERVER_IP:/tmp/
   ssh ubuntu@YOUR_SERVER_IP
   docker cp /tmp/vazivo.dump vazivo-db:/tmp/vazivo.dump
   docker exec -it vazivo-db pg_restore --clean --if-exists --no-owner -U vazivo -d vazivo_production /tmp/vazivo.dump
   ```

   Then `kamal app boot` from your laptop: the entrypoint runs `db:prepare`, which applies any pending migrations to the restored data.

2. **Photos**: existing files keep the service they were stored with (`active_storage_blobs.service_name`).
   - If Render stores them in S3 (`ACTIVE_STORAGE_SERVICE=amazon`), copy the bucket into R2 with Cloudflare's free **R2 → Data Migration (Super Slurper)**, keeping the same object keys. Then, in `kamal dbc`:

     ```sql
     UPDATE active_storage_blobs SET service_name = 'cloudflare' WHERE service_name = 'amazon';
     ```

   - If Render used local disk, those files did not survive Render redeploys anyway; only new uploads will exist.

3. **DNS**: switch the `A` records to the Oracle IP (step 2) and check `https://APP_HOST/up` returns 200.
4. Pause the Render web service, worker and cron job only once the new server is confirmed working.

## Backups

Postgres lives on the server's disk. At least, dump it regularly and keep a copy off the server (an R2 bucket works):

```bash
ssh ubuntu@YOUR_SERVER_IP 'docker exec vazivo-db pg_dump -Fc -U vazivo vazivo_production' > vazivo-$(date +%F).dump
```
