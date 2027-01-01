// Broker-owned resources only. Cloudflare credentials never leave this service.
const SHA = /^[a-f0-9]{40}$/;
const HASH = /^[a-f0-9]{32}$/;
const RESERVED = new Set(["_worker.js", "_routes.json", "_headers", "_redirects",
  "functions", "wrangler.toml", "wrangler.json", "wrangler.jsonc"]);
const PROJECT_BRANCH = "preview";
const slug = (s, fallback) => s.toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-|-$/g, "") || fallback;
export class GuardError extends Error {}
const guard = (ok, message) => { if (!ok) throw new GuardError(message); };

function resourceIdentity(repoId, pr) {
  guard(Number.isSafeInteger(repoId) && repoId > 0 && Number.isSafeInteger(pr) && pr > 0, "Invalid PR identity");
  return {key: `preview:${repoId}:${pr}`, project: `pyrlyn-pr-r${repoId}-p${pr}`};
}

// Only a single DNS label in the fixed preview namespace; IDs must match the owned Pages project.
export function isPreviewHostname(name, project) {
  if (typeof name !== "string") return false;
  const match = /^([a-z0-9][a-z0-9-]*-pr([1-9][0-9]*)-r([1-9][0-9]*))\.preview\.pyrlyn\.dev$/.exec(name);
  return Boolean(match && match[0] === name && match[1].length <= 63 &&
    (project === undefined || project === `pyrlyn-pr-r${match[3]}-p${match[2]}`));
}

export function identity(repoId, pr, repo, title, issueNumber = null) {
  const ids = resourceIdentity(repoId, pr);
  guard(typeof title === "string" && title.length > 0 && title.length <= 1024 &&
    typeof repo === "string" && /^[a-z0-9._-]+$/i.test(repo), "Invalid repository or PR title");
  guard(issueNumber === null || (Number.isSafeInteger(issueNumber) && issueNumber > 0 && issueNumber <= 2147483647 && issueNumber !== pr), "Invalid linked issue");
  const suffix = `${issueNumber === null ? "" : "-issue" + issueNumber}-pr${pr}-r${repoId}`;
  const budget = 63 - suffix.length;
  const repoLabel = slug(repo, "project").slice(0, Math.min(18, Math.floor(budget / 3))).replace(/-+$/, "");
  const titleLabel = slug(title, "pr").slice(0, budget - repoLabel.length - 1).replace(/-+$/, "");
  const hostname = `${titleLabel}-${repoLabel}${suffix}.preview.pyrlyn.dev`;
  guard(isPreviewHostname(hostname, ids.project), "Invalid hostname");
  return {...ids, hostname, issueNumber};
}

function guardLedger(r, ids) {
  const issue = r.issueNumber ?? null, pr = Number(ids.key.split(":")[2]), repoId = Number(ids.key.split(":")[1]);
  guard(r.key === ids.key && r.project === ids.project && isPreviewHostname(r.hostname, ids.project) &&
    (issue === null || (Number.isSafeInteger(issue) && issue > 0 && issue <= 2147483647 && issue !== pr &&
      r.hostname.endsWith(`-issue${issue}-pr${pr}-r${repoId}.preview.pyrlyn.dev`))),
    "Legacy or invalid preview identity; manual reconciliation required");
}

export function manifestEntries(manifest) {
  guard(manifest && typeof manifest === "object" && !Array.isArray(manifest), "Invalid manifest");
  const entries = Object.entries(manifest);
  guard(entries.length > 0 && entries.length <= 10000 && Object.hasOwn(manifest, "/index.html"), "Invalid manifest size/index");
  for (const [path, hash] of entries) {
    const parts = path.slice(1).split("/");
    guard(path.startsWith("/") && path.length <= 512 && !/[\\%?#\x00-\x1f\x7f]/.test(path) &&
      parts.every(p => p && p !== "." && p !== ".." && !RESERVED.has(p.toLowerCase()) &&
        (!p.startsWith(".") || [".well-known", ".nojekyll"].includes(p))) &&
      typeof hash === "string" && HASH.test(hash), "Invalid static manifest entry");
  }
  return entries.sort(([a], [b]) => a.localeCompare(b));
}

export class Lifecycle {
  constructor(store, provider, github, random = () => crypto.randomUUID()) {
    Object.assign(this, {store, provider, github, random});
  }
  async live(ctx, closed = false) {
    const pr = await this.github.pr(ctx.repo, ctx.pr);
    guard(pr.number === ctx.pr && pr.base.repo.id === ctx.repoId && pr.head.repo?.id === ctx.repoId &&
      pr.base.repo.private === false && pr.base.repo.visibility === "public" &&
      pr.base.repo.full_name === ctx.repo && pr.head.ref === ctx.branch &&
      pr.head.sha === ctx.head && (closed ? pr.state === "closed" : pr.state === "open"), "PR is not current or eligible");
    return pr;
  }
  async save(r) { await this.store.put(r.key, r); }
  async project(r, missing = false) {
    const p = await this.provider.getProject(r.project);
    if (!p && missing) return null;
    guard(p && p.id === r.projectId && p.name === r.project &&
      p.subdomain === r.project + ".pages.dev" && p.production_branch === PROJECT_BRANCH && !p.source &&
      Array.isArray(p.domains) && p.domains.every(x => x === p.subdomain || x === r.hostname),
      "Project identity or domain ownership mismatch");
    return p;
  }
  async dns(r) {
    const records = await this.provider.dnsByName(r.hostname);
    if (r.dnsId == null) { guard(records.length === 0, "Unexpected existing DNS record"); return null; }
    if (records.length === 0) return null;
    guard(records.length === 1, "DNS record conflict");
    const d = records[0];
    guard(d.id === r.dnsId && d.name === r.hostname && d.type === "CNAME" &&
      d.content === r.project + ".pages.dev" && d.comment === r.marker && d.proxied === true,
      "DNS ownership mismatch");
    return d;
  }
  async domain(r) {
    const d = await this.provider.getDomain(r.project, r.hostname);
    if (d) guard(r.domainId && d.id === r.domainId && d.name === r.hostname, "Domain ownership mismatch");
    return d;
  }
  async prepare(ctx) {
    const pr = await this.live(ctx);
    const ids = resourceIdentity(ctx.repoId, ctx.pr);
    let r = await this.store.get(ids.key);
    if (r) guardLedger(r, ids);
    if (r?.state === "deleting") {
      // A reopen interrupted cleanup. Reconcile only the ledger-owned resources;
      // never adopt a replacement or remove anything while the PR is open.
      const p = await this.project(r, true);
      const dns = await this.dns(r);
      if (!p) {
        guard(!dns, "Reopened PR has dangling DNS; reconcile explicitly");
        r.state = "deleted"; await this.save(r);
      } else {
        const domain = await this.domain(r);
        if (!dns) r.dnsId = null;
        if (!domain) r.domainId = null;
        r.state = "ready"; await this.save(r);
      }
    }
    if (!r || r.state === "deleted") {
      const existing = await this.store.list({prefix: "preview:"});
      guard([...existing.values()].filter(x => x.state !== "deleted").length < 10, "Preview project cap reached");
      // Never adopt a pre-existing resource, even if its deterministic name matches.
      const named = r ? {hostname:r.hostname, issueNumber:r.issueNumber ?? null} :
        identity(ctx.repoId, ctx.pr, ctx.repo.split("/")[1], pr.title,
          await this.github.linkedIssue?.(ctx, pr) ?? null);
      const {hostname, issueNumber} = named;
      guard(!(await this.provider.getProject(ids.project)) && (await this.provider.dnsByName(hostname)).length === 0,
        "Preview name already occupied; manual review required");
      r = {...ids, hostname, issueNumber, marker: "pyrlyn-preview:" + this.random(), state: "creating"};
      await this.save(r); // ambiguous create is a manual reconciliation, not a retry/adoption
      await this.live(ctx);
      const created = await this.provider.createProject(r.project, PROJECT_BRANCH);
      guard(created?.id && created.name === r.project && created.subdomain === r.project + ".pages.dev" &&
        created.production_branch === PROJECT_BRANCH && !created.source, "Unexpected created project");
      r.projectId = created.id; r.state = "ready"; await this.save(r);
    }
    guard(r.state === "ready" || r.state === "active", "Lifecycle requires reconciliation");
    await this.project(r);
    await this.dns(r);
    await this.domain(r);
    if (r.state === "active" && r.activeHead === ctx.head && r.pending) {
      const current = await this.project(r);
      const domain = await this.domain(r);
      const dns = await this.dns(r);
      const d = await this.provider.getDeployment(r.project, r.pending.id);
      guard(current.canonical_deployment?.id === d.id && domain?.status === "active" && dns &&
        d.deployment_trigger?.metadata?.commit_hash === ctx.head && d.latest_stage?.status === "success",
        "Existing preview readiness changed");
      return {status:"active", hostname:r.hostname, url:d.url, head:ctx.head};
    }
    if (r.lease && r.head === ctx.head && r.run === ctx.run && r.attempt === ctx.attempt) {
      return {project:r.project, hostname:r.hostname, lease:r.lease, uploadToken:await this.provider.uploadToken(r.project)};
    }
    if (r.pending) {
      const prior = await this.provider.getDeployment(r.project, r.pending.id);
      guard(prior?.id === r.pending.id &&
        ["success", "failure"].includes(prior.latest_stage?.status), "Previous deployment not terminal");
    }
    // Caller serializes runs. New run cannot reuse earlier lease; old good site remains.
    r.lease = this.random(); r.head = ctx.head; r.run = ctx.run; r.attempt = ctx.attempt;
    r.pending = null;
    await this.save(r);
    const uploadToken = await this.provider.uploadToken(r.project);
    guard(typeof uploadToken === "string" && uploadToken.length > 20, "Missing scoped upload token");
    return {project: r.project, hostname: r.hostname, lease: r.lease, uploadToken};
  }
  async finalize(ctx, input) {
    await this.live(ctx);
    const ids = resourceIdentity(ctx.repoId, ctx.pr);
    const r = await this.store.get(ids.key);
    if (r) guardLedger(r, ids);
    guard(r && r.lease === input.lease && r.head === ctx.head && r.run === ctx.run && r.attempt === ctx.attempt,
      "Stale or invalid preview lease");
    const entries = manifestEntries(input.manifest);
    const digest = Array.from(new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(JSON.stringify(entries)))), x => x.toString(16).padStart(2,"0")).join("");
    guard(r.state === "ready" || r.state === "active", "Lifecycle requires reconciliation");
    await this.project(r); await this.dns(r); await this.domain(r);
    if (!r.pending) {
      const token = await this.provider.uploadToken(r.project);
      await this.provider.ensureAssets(token, [...new Set(entries.map(([, h]) => h))]);
      await this.live(ctx);
      r.state = "creating-deployment"; await this.save(r);
      const d = await this.provider.createDeployment(r.project, Object.fromEntries(entries), ctx.head);
      guard(d?.id && d.project_name === r.project && d.environment === "production" &&
        d.deployment_trigger?.metadata?.branch === PROJECT_BRANCH &&
        d.deployment_trigger?.metadata?.commit_hash === ctx.head, "Unexpected created deployment");
      r.pending = {id: d.id, digest}; r.state = "ready"; await this.save(r);
    }
    guard(r.pending.digest === digest, "Manifest changed for this lease");
    const d = await this.provider.getDeployment(r.project, r.pending.id);
    guard(d?.id === r.pending.id && d.project_name === r.project && d.environment === "production" &&
      d.deployment_trigger?.metadata?.commit_hash === ctx.head &&
      d.deployment_trigger?.metadata?.branch === PROJECT_BRANCH, "Deployment identity mismatch");
    if (d.latest_stage?.status === "failure") throw new GuardError("Preview deployment failed");
    if (d.latest_stage?.name !== "deploy" || d.latest_stage?.status !== "success") return {status:"pending"};
    const project = await this.project(r);
    // Only attach new DNS after the successful deployment is the project's current site.
    if (project.canonical_deployment?.id !== d.id) return {status:"pending"};
    await this.live(ctx);
    if (!r.domainId) {
      r.state = "creating-domain"; await this.save(r);
      const domain = await this.provider.createDomain(r.project, r.hostname);
      guard(domain?.id && domain.name === r.hostname, "Unexpected created domain");
      r.domainId = domain.id; r.state = "ready"; await this.save(r);
    }
    if (!r.dnsId) {
      await this.live(ctx); await this.project(r); await this.domain(r); await this.dns(r);
      r.state = "creating-dns"; await this.save(r);
      const dns = await this.provider.createDns(r.hostname, r.project + ".pages.dev", r.marker);
      guard(dns?.id && dns.name === r.hostname && dns.type === "CNAME" && dns.content === r.project + ".pages.dev" &&
        dns.comment === r.marker && dns.proxied === true, "Unexpected created DNS record");
      r.dnsId = dns.id; r.state = "ready"; await this.save(r);
    }
    const domain = await this.domain(r); const dns = await this.dns(r);
    guard(domain && dns, "Preview domain or DNS disappeared");
    if (domain.status !== "active") return {status:"pending", hostname:r.hostname};
    await this.live(ctx);
    r.state = "active"; r.activeHead = ctx.head; await this.save(r);
    const url = d.url;
    guard(typeof url === "string" && url.startsWith("https://") &&
      new URL(url).hostname.endsWith("." + r.project + ".pages.dev"), "Unexpected immutable deployment URL");
    return {status:"active", url, hostname:r.hostname, head:ctx.head};
  }
  async cleanup(ctx) {
    await this.live(ctx, true);
    const ids = resourceIdentity(ctx.repoId, ctx.pr);
    const r = await this.store.get(ids.key);
    if (r) guardLedger(r, ids);
    if (!r || r.state === "deleted") return {status:"absent"};
    // Ambiguous create must be reconciled without guessing ownership.
    guard(["ready", "active", "deleting", "creating-deployment"].includes(r.state) && r.projectId, "Lifecycle requires reconciliation");
    const project = await this.project(r, true);
    const dns = await this.dns(r);
    const domain = project ? await this.domain(r) : null;
    if (!project) guard(!dns, "Project missing while DNS still points to it");
    r.state = "deleting"; await this.save(r);
    if (dns) { await this.live(ctx, true); await this.provider.deleteDns(dns.id); }
    // Verify absence and never remove a replacement record with a different ID.
    guard(!(await this.dns(r)), "DNS deletion not confirmed");
    if (domain) { await this.live(ctx, true); await this.project(r); await this.provider.deleteDomain(r.project, r.hostname); }
    if (project) {
      await this.live(ctx, true);
      const p = await this.project(r);
      guard(p.domains.every(x => x === p.subdomain) && !(await this.domain(r)), "Domain deletion not confirmed");
      await this.provider.deleteProject(r.project);
    }
    guard(!(await this.provider.getProject(r.project)), "Project deletion not confirmed");
    r.state = "deleted"; r.lease = null; r.pending = null; await this.save(r);
    return {status:"deleted", hostname:r.hostname};
  }
}
