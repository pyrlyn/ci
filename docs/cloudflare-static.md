---
title: Cloudflare static deployment
tags:
  - ci
  - deployment
---

# Cloudflare static deployment

For temporary static hosting, the separate reusable workflow
`.github/workflows/cloudflare-static.yml` publishes build artifacts to Cloudflare
Workers Static Assets. Existing GitHub Pages workflows are unchanged. Static
requests do not invoke Worker code; no JavaScript Worker is deployed.

## Configure a caller

Keep the normal build and route/link checks. A separate manual workflow on
`main` runs those checks with no Cloudflare secret, then uploads the checked
static directory as `static-site-${{ github.sha }}` (same workflow run).
Pin the reusable workflow by its reviewed full commit SHA. The deploy job
depends on the successful build, declares only `actions: read`, and passes:

- `worker_name: ${{ vars.CLOUDFLARE_WORKER_NAME }}`
- `account_id: ${{ vars.CLOUDFLARE_ACCOUNT_ID }}`
- `mode: ${{ inputs.mode }}`, either `preview` or `production`
- Explicit secret `cloudflare_api_token: ${{ secrets.CLOUDFLARE_STATIC_API_TOKEN }}`

Set the public repository variables and a dedicated, account-scoped Workers
Scripts: Edit API token. Do not give the token DNS or zone-edit permissions.
The repository's production access should be restricted to the protected main
branch and trusted maintainers. Serialize the caller's deploy runs without
canceling an in-flight deployment.

The reusable workflow permits manual dispatch from main only. It downloads the
same-run checked artifact without checking out or executing caller code, checks
the static limits (20,000 files on free plan, 25 MiB per file), writes an isolated
assets-only Wrangler config and pins Wrangler. No source credentials are needed
in the deployment job, and the Cloudflare token is exposed only to the final
deployment step. The artifact must contain an index.html; use static
directory routes and a 404.html page when needed. No SPA fallback.

## Preview, production and DNS cutover

1. Provision a new dedicated assets-only Worker and enable version URLs at the
   account/Worker level. Do not bind custom domains yet; leave the current
   origin and DNS intact. The reusable workflow does not manage routes or DNS.
2. Dispatch the caller with `preview`, inspect the version URL printed by Wrangler
   and record the exact commit and version ID. Test representative routes,
   assets, missing routes, redirects and canonical links.
3. Promote the reviewed version via the Cloudflare dashboard or
   `wrangler versions deploy VERSION_ID@100% --yes`. Alternatively, rerun the
   checked current main with `production` to upload and immediately promote the
   version from that exact run. Do not change DNS until the candidate is verified.
4. Attach custom domains to the already verified Worker only after checking
   current web DNS and existing origin, TLS, redirects and non-web record
   conflicts. Preserve MX/TXT and unrelated DNS records. Record the old web
   configuration for reversal, then confirm each custom domain over HTTPS.
5. To roll back a deployment, use Cloudflare version history to promote the
   previously verified version. To roll back hosting, remove only the newly
   assigned custom domains and restore the saved web DNS/origin; the static build
   remains suitable for any normal web server or the eventual Pyrlyn infra.

Limits and routing:
[Cloudflare static assets](https://developers.cloudflare.com/workers/static-assets/),
[static asset routing](https://developers.cloudflare.com/workers/static-assets/routing/static-site-generation/),
[free static assets and quotas](https://developers.cloudflare.com/workers/static-assets/billing-and-limitations/),
[version URLs](https://developers.cloudflare.com/workers/versions-and-deployments/version-urls/),
[custom domains](https://developers.cloudflare.com/workers/configuration/routing/custom-domains/).
