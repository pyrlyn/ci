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
static directory as `static-site-${{ github.sha }}` for legacy callers (same workflow run).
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

## Astro landing proof (opt in)

New Astro landings use the reviewed [landing-kit](https://github.com/pyrlyn/landing-kit)
commit for both the actual build checks and the deployment-side verifier. Build the
final static directory once, run the functional browser and committed visual-baseline
tests against those exact bytes, then create the proof outside the static directory:

```sh
landing-kit manifest --dir ./dist --out ./build/landing-proof.json --commit "$GITHUB_SHA"
```

Only after all checks pass, upload two separate immutable artifacts in the same
workflow run and attempt. Include hidden static files where needed; the proof
artifact contains only the regular file `landing-proof.json`. Use these exact names:

- Static directory: `static-site-${{ github.sha }}-${{ github.run_id }}-${{ github.run_attempt }}`
- Proof file: `landing-proof-${{ github.sha }}-${{ github.run_id }}-${{ github.run_attempt }}`

Expose the two upload steps' `artifact-id` outputs as build-job outputs and pass
them to the reusable deploy job. The deploy job must depend on that successful
build (not upload an untested rebuild). In addition to the existing inputs, pass:

```yaml
require_landing_proof: true
static_artifact_id: ${{ needs.build.outputs.static_artifact_id }}
proof_artifact_id: ${{ needs.build.outputs.proof_artifact_id }}
```

Proof mode checks the distinct immutable IDs, repository, run, attempt, commit,
branch, timestamps, names and artifact digests, then downloads exactly those IDs.
It checks every static file against the manifest using only the separately checked
out, commit-and-tree-pinned public landing-kit verifier fetched anonymously, with
credential helpers and prompts disabled; it never executes caller or
artifact code. The verifier establishes artifact integrity, not that browser tests
were run: the caller's successful build and test gate remains mandatory.

If either ID is missing or invalid, the attempt is stale, or any byte or file set
differs, deployment fails before the provider token is exposed. Rerun the whole
checked build for a new attempt; rerunning only deployment with old IDs is rejected.
Existing callers can keep proof mode false with both IDs omitted. Nonempty IDs in
legacy mode, a partial pair, and proof mode with missing IDs are all rejected;
no silent downgrade to the legacy name lookup is permitted.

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
