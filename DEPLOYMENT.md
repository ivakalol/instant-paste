# InstantPaste image deployment

GitHub-hosted ARM64 runners build and test each image before publishing it to
GHCR. Use the published image digest for production. The Pi pulls the image
and runs it with Docker Compose.

## Approved image and staging

The manual cutover uses the image built from commit
`208fa7e46f786506fe00cd958924f8c391ad0bc4`.

```text
ghcr.io/ivakalol/instant-paste@sha256:a769c69a042e26c2d1cd8dc802395ddb0e0d2734b053dc094678c14874102a3c
```

The Pi already has this image. The ARM64 canary passed on
`127.0.0.1:3100` with the production origin and temporary credentials. It
verified HTTP, authenticated health, WebSocket origin checks, room isolation,
clipboard relay, text and binary file relay, and large-file authorization.
The health probe and startup succeeded with a mode-600 dotenv file mounted
read-only. Keep Cloudflare pointed at port 3000.

## Manual cutover on the Pi

1. Confirm no legacy deploy run is active, then disable the **Build and
   Deploy** workflow in GitHub Actions. Keep `INSTANTPASTE_IMAGE_MODE` unset
   and the candidate branch separate from `main`.
2. Verify InstantPaste is the only app in the live PM2 process list and both
   saved PM2 dumps. Confirm Docker is enabled at boot and verify the live
   services. Schedule a quiet window. The script waits for WebSocket clients to
   disconnect so in-memory rooms and transfers can drain.
3. From the laptop run the command below and enter the Pi sudo password at the
   local prompt. Keep the SSH terminal open through the ten-minute monitor.

   ```powershell
   ssh -t ivko@192.168.88.3 'sudo -v && bash ~/.local/share/instant-paste-cutover-208fa7e/cutover.sh'
   ```

4. The staged script copies the original PM2 dumps and unit into its private
   `recovery/` directory. The old PM2 checkout has no dotenv file. The script
   writes the origin and separate health and large-file passwords to
   `~/.config/instant-paste/production.env` with mode 600. Retrieve the
   large-file password only on the Pi or via an approved private channel.
   Backup and restore the file as a secret.
5. The script disables `pm2-ivko.service` at boot and verifies the live PM2
   process is still online before switching. It then executes
   `scripts/deploy-production.sh cutover` against the pinned image and waits
   for Docker health. The Compose restart policy is `unless-stopped` and
   Docker itself starts at boot. An offline systemd test verified that
   disabling the PM2 unit removes its boot link and that enabling it restores
   that link.
6. Verify public HTTP, WebSockets, rooms, clipboard and text and binary file
   transfers through `https://paste.ivaylo.tech`. The script also verifies
   file authorization locally and checks Home Assistant, Spendime, SSH and
   Tailscale throughout monitoring. Review the private `cutover.log` for the
   final outcome.

## Current production state

The manual cutover completed and passed all ten one-minute checks. Public
HTTP and WebSocket upgrades passed through Cloudflare. The initial and final
public smoke tests verified rooms, clipboard, and text and binary file relay.
The container finished healthy with zero restarts. Home Assistant and Spendime
passed local HTTP checks, and SSH worked over the LAN and Cloudflare. The Pi
was online in Tailscale throughout monitoring. Direct Tailscale SSH was
unverified because the laptop was disconnected from the tailnet.

Docker is enabled at boot and the live container uses `unless-stopped`.
The original PM2 app is stopped and its systemd unit is disabled at boot. Its
saved dumps match the private recovery copies. The legacy workflow is
disabled and automatic image mode is off. No reboot was performed.

## Recovery

The script rolls back on a critical failure and re-enables PM2 at boot. For a
manual rollback after the first cutover, run the following on the Pi as
`ivko`. Confirm that public HTTP and WebSocket traffic are healthy afterwards.

```bash
cd ~/.local/share/instant-paste-cutover-208fa7e
export INSTANTPASTE_ENV_FILE="$HOME/.config/instant-paste/production.env"
bash scripts/deploy-production.sh rollback
sudo systemctl enable pm2-ivko.service
pm2 status
curl -fsS -o /dev/null https://paste.ivaylo.tech/
```

The original PM2 unit, saved dumps and checkout are retained. The private
`recovery/` copies are for rebuilding that setup if the originals are lost.
Keep the active image cached. After subsequent image deployments, retain the
previous digest as well. The script uses a pending checkpoint to recover an
interrupted replacement.

## Automatic releases after approval

Merge the reviewed PR while the repository variable
`INSTANTPASTE_IMAGE_MODE` stays unset. This retires the legacy workflow and
lets the hosted main run verify and publish its image. After separate approval
set the variable to `true`. Rerun the whole latest `main` workflow if deploying
that revision immediately, or wait for the next `main` push. The production
job requires the repository owner's environment approval.

The production environment accepts only the `main` branch, with admin bypass
disabled. The deploy job requires the repository's Pi runner with the
`instantpaste-production` label. The job discards superseded main runs. A
GitHub concurrency group and a Pi filesystem lock serialize deployments.
Leave the legacy workflow disabled until the merge removes it.

The hosted verify job tests the Linux ARM64 container and the deployment
lifecycle. The publish job gives `packages: write` only to its job token and
checks the packaged image ID and Git revision before uploading. The Pi pulls
the public GHCR package anonymously. The deploy job has only
`contents: read`, uses the digest from the successful publish job in the same
run and validates its Linux ARM64 revision after pull.

The Pi runner uses `~/.config/instant-paste/production.env`, owned by
`ivko` with mode 600 and mounted read-only. Keep the public production origin
and the existing passwords in that file. Include this path in any private
configuration backup before relying on that backup for recovery.

Deploying the already-running healthy digest exits before the registry pull,
Compose changes, or release-state writes. An unhealthy or mismatched live
container requires operator inspection. For a different digest the script
keeps the previous healthy version cached, waits for health, and restores the
previous version if the replacement fails. An interrupted change leaves a
pending checkpoint. Run `bash scripts/deploy-production.sh rollback` from the
reviewed checkout before retrying. The script retains the prior release
marker across recovery and supports the first manual cutover's two-line
checkpoint.

If returning to PM2, re-enable `pm2-ivko.service` after confirming the old
application serves traffic. When working after a reboot, the script can
restore the retained single-app PM2 dump if the daemon no longer has the app
definition. A manual cutover from PM2 with the reviewed script requires
`INSTANTPASTE_EXPECTED_REVISION` set to the full commit from the successful
workflow that published the digest. The historical Pi cutover wrapper
uses its own pinned script and pinned digest.
