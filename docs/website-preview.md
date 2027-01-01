---
title: Public website pull request previews
tags:
  - ci
  - deployment
---

# Public website pull request previews

The opt-in reusable `.github/workflows/website-preview.yml` builds a public
same-repository PR head and publishes a custom hostname under `preview.pyrlyn.dev`.
Updates retain the same URL. Close or merge removes that PR's temporary
Pages project, domain and DNS record. The existing production website and
manual [[cloudflare-static]] Worker workflows remain unchanged.

## Architecture

The temporary Pages project is named `pyrlyn-pr-r<repo-id>-p<pr-number>`.
Its technical production branch is `preview`, **not a product's production**.
A stable hostname combines the sanitized title from the live GitHub PR and
repository slug with `-pr<number>-r<repo-id>.preview.pyrlyn.dev` (one DNS label,
at most 63 characters; numeric suffix retained). For a linked same-repository
issue, include the lowest verified issue number before the immutable PR/repo
suffix, e.g. `fix-login-rtok-issue123-pr456-r789.preview.pyrlyn.dev`; otherwise
the PR number is the primary number. This is only a display hint, never an
authorization or ownership key. If the already optional read-only
`GITHUB_READ_TOKEN` is configured, GraphQL closing issue references include manual
links. No new GitHub credential is required: without a usable GraphQL response,
the broker checks up to ten standalone same-repository closing-keyword references
in the live default-target PR description against public REST issues (not PRs,
plain mentions, code, or comments; ambiguous mixed code/comment syntax uses
the PR fallback). Manual-only links may be unavailable without
GraphQL, in which case the PR number is used. The original hostname is retained
in a persistent ledger even after a title/issue link edit or reopen. Old
first-level preview ledger records require explicit reconciliation; this
version will not adopt or delete them. The nested CNAME lives in the existing
`pyrlyn.dev` zone, not an Enterprise-only separately delegated child zone.
Pages must issue a certificate for the exact nested hostname; do not claim
HTTPS until the live pilot verifies the TLS connection and expected content. A new
commit updates the same isolated project's site; it never deletes the good
deployment before a replacement is ready. The isolated project can be deleted
on close: Pages does not allow deletion of the latest deployment of a shared
branch even with force.

The trusted broker is implemented under `preview-broker/` as a Cloudflare Worker
with a serialized durable ownership ledger. Its **fixed** HTTPS endpoint is
`https://pyrlyn-preview-broker.listepo.workers.dev/v1/preview` (the existing
account's workers.dev subdomain; broker not yet provisioned). It validates
GitHub OIDC issuer, exact audience, RS256 signature against GitHub JWKS,
expiry, repository owner/ID/public visibility, exact allowed repo, event and
reviewed immutable reusable workflow SHA/ref. It then reads the live PR to
confirm matching same-repository head, branch and open/closed status.
No arbitrary URL, project, DNS name, Cloudflare request or token relay is
accepted. Only the explicitly allowlisted public pilot may use the broker.

A cheap change detection job is followed by an unprivileged build with no OIDC
or Cloudflare credentials; a separate exact-artifact deploy job only receives
a short-lived **project asset upload JWT**, not account or DNS tokens. The client
uploads static assets to the documented Pages asset API and passes their
manifest to the broker. The broker confirms the manifest is static and every
hash exists, creates the deployment with its own Pages token, verifies the
exact commit and ready canonical deployment, and only then attaches a custom
domain and creates a proxied CNAME. The API does not automatically create
DNS records. The broker adds noindex headers to these technical production
sites; no Workers/Functions or arbitrary routing control files are accepted.
The workflow additionally fetches the custom HTTPS home page and compares
its bytes to the checked artifact before posting a bot-authored stable link,
immutable deployment URL and exact commit.

## Before enabling the pilot

A maintainer must review the central PR, the broker and the credential scope.
Do not deploy or create resources during source review.

- Use the existing account, with broker-only secrets `CF_PAGES_TOKEN`
  (account Pages Edit) and `CF_DNS_TOKEN` (DNS Edit only for the `pyrlyn.dev`
  zone), never a global key. Page and DNS permissions are broader than one
  project/record, which is why they remain in one trusted, owner-managed
  broker, never distributed to repository CI or build code.
- Configure broker `CF_ACCOUNT_ID`, `CF_ZONE_ID`, `GITHUB_OWNER_ID`,
  `CI_WORKFLOW_SHA` (the reviewed merged full SHA), and `ALLOWED_REPOS_JSON`
  (explicit mapping such as `{"pyrlyn/control-lima":123}`; use the actual
  verified repository ID). Optional `GITHUB_READ_TOKEN` is read-only for
  GitHub API rate limits; no write permission is needed. Do not commit any
  credential or set an unreviewed dynamic OIDC allowlist.
- Confirm the fixed broker Worker name is unused, the free Pages project quota
  has headroom, and the durable ledger is provisioned with the approved
  free-plan limits. The broker caps owned active/pending projects at ten;
  it does not change plan/billing or automatically delete other projects.
- Permit trusted same-repository write collaborators only, with normal review.
  Public previews under the organization domain must not receive parent-domain
  session cookies or private data; verify cookie isolation and DNS security.
  The host may serve arbitrary public PR-authored HTML/JS, not trusted
  production content. Forks and private repos never get previews or cleanup.
- Keep production callers unchanged; do not configure legacy Cloudflare
  preview credentials for a pilot, which would duplicate deployments.

## Caller

Copy [the CUE caller template](../templates/website-preview.cue.example) into
`ci/cue/website-preview.cue`. Replace the placeholder by the reviewed central
merge SHA and regenerate using the project's documented `ci/cue/gen.sh`.
The caller triggers on opened, synchronize, reopened, ready-for-review,
and closed PR events; it uses only `pull_request`, not privileged fork events.
Keep its per-PR concurrency with `cancel-in-progress: false`, so updates and
cleanup serialize without interrupting an upload. Pending superseded runs
are allowed to disappear; the broker rechecks current GitHub state before
each state-changing operation. The caller needs no Cloudflare secrets.

The reusable workflow compares the entire PR diff (merge base to head, both
sides of renames and removals). Relevant inputs include:

- `website/**`, including build wrapper and generator pin;
- root README, consumed Markdown and supported image assets under `docs/`
  (ignored generator directories excluded), presence of an Obsidian vault;
- standard logo assets and logo paths in either side's config;
- website workflow/build configuration;
- explicit additional build dependencies in `extra_paths`, a JSON array of
  literal repository-relative paths/prefixes, e.g. `["scripts/install.sh","brand/"]`.
  List these before enabling a custom site builder.

No build/artifact/OIDC or deployment runs when no website input changed.
A closed event always attempts idempotent cleanup without checking out code;
if a preview was never created, it reports absent.

## Ownership and cleanup

The durable ledger records the deterministic PR identity, exact created Pages
project ID, custom domain ID, exact DNS record ID/name/type/target/proxy and a
random ownership comment. It records lease/head/run/attempt, pending deployment
identity and the verified active commit. Existing provider resources without
ledger ownership are never adopted. Conflicting names, changed ownership,
unexpected domains, ambiguous create responses or partial unknown states fail
closed for human reconciliation; the workflow never guesses or force-deletes.

On closed/merged the broker verifies the live GitHub state, then checks
ownership before deleting DNS **by record ID**, verifying absence, removing
the attached domain, verifying no other domains, and deleting the exact
temporary project. It checks PR state again before every destructive step.
Already absent resources are safe on replay; a reopen stops remaining deletion
and the next eligible build reconciles only known ownership. No automatic
deletion of product sites/records, no wildcard DNS, no TTL or broad purge.
Retain the ledger tombstone to preserve hostname and audit ownership. Avoid concurrent manual provider changes during broker operations. A Pages
or DNS timeout is reported, not blindly retried. If a pending deployment or
certificate does not become ready within the workflow budget, no live custom
link is asserted; inspect the exact ledger/provider state before retrying.

## Pilot acceptance

Use Control Lima, an existing v1.4 public generated site with a CUE workflow
and no competing owner PR at assessment time. Only after source/credentials
are reviewed and broker provisioned, exercise one docs-only PR and new commit,
verify stable custom HTTPS URL, changed immutable deployment and exact
content/search, then close and confirm only that project's DNS/domain/site
are gone while production remains unchanged. Test merge, reopen, code-only
skip, fork/private skip and collision cases. Do not roll out broadly before
a live pilot.

Offline validation: `mise run check` generates/checks CUE and executes Python
workflow and Node broker fixtures. A live Cloudflare API/TLS/Actions OIDC
integration is intentionally **not** claimed by fixture tests. The uploader
uses the specified 32-hex asset ID format (SHA-256 truncated to 128 bits with
extension); this differs from Wrangler's recommended BLAKE3 cross-tool dedupe,
so a real pilot must confirm provider acceptance and served bytes. Limits:
10,000 assets, 25 MiB per asset, 200 MiB total, 2 MiB manifest/request.

Official references:
[Pages Direct Upload API](https://developers.cloudflare.com/pages/configuration/api/),
[Pages limits](https://developers.cloudflare.com/pages/platform/limits/),
[Pages custom domains](https://developers.cloudflare.com/pages/configuration/custom-domains/),
[GitHub OIDC](https://docs.github.com/en/actions/reference/security/oidc),
[reusable workflow OIDC](https://docs.github.com/en/actions/how-tos/secure-your-work/security-harden-deployments/oidc-with-reusable-workflows).
