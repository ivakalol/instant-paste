# InstantPaste image deployment

The ARM64 candidate branch builds and smoke-tests a single Linux ARM64 image on
GitHub-hosted runners and publishes the tested image to GHCR. Its Pi job runs
only from main with the repository variable INSTANTPASTE_IMAGE_MODE=true. The
existing PM2 workflow remains active while that variable is unset.

## Candidate and cutover

1. Review the successful candidate run and record the full
   ghcr.io/ivakalol/instant-paste@sha256:… reference from the publish summary.
2. Keep the candidate branch separate from main until cutover approval. The
   candidate never runs the self-hosted deployment job. For a Pi canary, pull
   the digest for linux/arm64 and publish it to a spare loopback port using
   synthetic settings. Keep the live Cloudflare upstream on port 3000.
3. Before cutover, check the existing PM2 runtime settings are present in its
   private dotenv file. In particular, preserve ALLOWED_ORIGINS, TRUST_PROXY,
   HEALTH_PASSWORD, file authorization settings and any runtime limits. The
   default on-Pi dotenv path is /home/ivko/GitHub/instant-paste/.env. Set
   INSTANTPASTE_ENV_FILE if the approved existing file is elsewhere. The
   deployment mounts it read-only and the application parses it with dotenv.
4. Add the instantpaste-production label to the existing Pi runner and set the
   production environment to allow only main. Configure required reviewers if
   supported. Grant this repository Actions access to the GHCR package. Image
   publication uses package-write permission and the Pi job uses package-read.
5. After approval, quiesce the legacy workflow and drain active WebSocket rooms
   and transfers. They are in-memory. Use the reviewed deployment checkout
   outside the existing PM2 checkout, run as the same Pi user, and execute
   bash scripts/deploy-production.sh cutover followed by the full verified
   digest as its argument. Use a Docker registry login with read access if the
   package is private. This retains the PM2 app definition and checkout, then
   binds the healthy container to the same host port used by Cloudflare.
6. Verify public HTTP and WebSocket traffic. Then enable
   INSTANTPASTE_IMAGE_MODE=true and merge the reviewed workflow when approved.
   The variable gates the legacy branch-sync job and enables digest-based
   deployments for subsequent main pushes. The image deploy refuses a first
   cutover unless the manual cutover already recorded a healthy release.

## Recovery

Run bash scripts/deploy-production.sh rollback from the reviewed checkout.
The script serializes operations and restores the previous locally cached
digest. At first cutover, its fallback is the retained PM2 application.
An interrupted replacement records a pending checkpoint that rollback uses.
Keep the current and previous digest locally. Avoid pruning shared Docker
storage as part of this deployment.

The container checks authenticated /health and the built frontend. CI checks
HTTP, health authentication, WebSocket origin enforcement, independent rooms,
clipboard relay, ordered file chunks, binary file relay and room departure.
