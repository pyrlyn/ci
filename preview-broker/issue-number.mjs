// Optional display hint only. Authorization and resource ownership never depend on an issue.
const API = "https://api.github.com";
const MAX_LINKS = 10;
const issueNumber = (n, pr) => Number.isSafeInteger(n) && n > 0 && n <= 2147483647 && n !== pr;

export function closingIssueCandidates(pr, repo) {
  if (pr.base?.ref !== pr.base?.repo?.default_branch || typeof pr.base?.ref !== "string" ||
      typeof pr.body !== "string" || pr.body.length > 65536) return [];
  const numbers = new Set();
  let fence = null, comment = false, htmlCode = null;
  for (const line of pr.body.split(/\r?\n/)) {
    // Only unformatted standalone closing references; ignore code and comments, not merely any #number.
    if (fence) {
      if (new RegExp("^[ \\t]{0,3}" + fence[0] + "{" + fence.length + ",}[ \\t]*$").test(line)) fence = null;
      continue;
    }
    if (comment || line.includes("<!--") || line.includes("-->")) {
      // Ambiguous mixed HTML/comment or fence transitions cannot establish a reliable display link.
      if (/<\/?(?:pre|code)(?:\s|>)|`{3,}|~{3,}/i.test(line)) return [];
      comment = line.lastIndexOf("<!--") > line.lastIndexOf("-->") || (comment && !line.includes("-->"));
      continue;
    }
    if (htmlCode) {
      if (new RegExp("</" + htmlCode + "\\s*>", "i").test(line)) htmlCode = null;
      continue;
    }
    const code = /<(pre|code)(?:\s|>)/i.exec(line);
    if (code) {
      if (!new RegExp("</" + code[1] + "\\s*>", "i").test(line)) htmlCode = code[1];
      continue;
    }
    const opening = /^[ \t]{0,3}(`{3,}|~{3,})/.exec(line);
    if (opening) { fence = opening[1]; continue; }
    const match = /^(?:close[sd]?|fix(?:es|ed)?|resolve[sd]?):?[ \t]+(?:([a-z0-9._-]+\/[a-z0-9._-]+))?#([1-9][0-9]*)[ \t]*$/i.exec(line);
    if (!match || (match[1] && match[1].toLowerCase() !== repo.toLowerCase())) continue;
    const n = Number(match[2]);
    if (issueNumber(n, pr.number)) numbers.add(n);
  }
  return [...numbers].sort((a,b)=>a-b).slice(0, MAX_LINKS);
}

export async function resolveLinkedIssue(ctx, pr, token, fetcher=fetch) {
  // ctx.repo already comes from the authenticated, live public same-repo PR. Never follow returned URLs.
  if (typeof ctx.repo !== "string" || !/^pyrlyn\/[a-z0-9._-]+$/i.test(ctx.repo) ||
      ctx.pr !== pr.number || !Number.isSafeInteger(ctx.pr) || ctx.pr <= 0) return null;
  const [owner, name] = ctx.repo.split("/");
  if (name === "." || name === "..") return null;
  const headers = {"Accept":"application/vnd.github+json","User-Agent":"pyrlyn-preview-broker"};
  const request = async (url, init={}) => {
    try {
      const res = await fetcher(url,{...init,redirect:"error",signal:AbortSignal.timeout(5000)});
      return res.ok ? await res.json() : null;
    } catch { return null; } // Optional lookup: never block a valid preview when GitHub is unavailable.
  };
  if (token && ctx.pr <= 2147483647) {
    const result = await request(API+"/graphql",{
      method:"POST",headers:{...headers,Authorization:"Bearer "+token,"Content-Type":"application/json"},
      body:JSON.stringify({
        query:"query($owner:String!,$name:String!,$pr:Int!){repository(owner:$owner,name:$name){nameWithOwner isPrivate pullRequest(number:$pr){number closingIssuesReferences(first:10,excludeUserLinked:false){nodes{__typename number repository{nameWithOwner isPrivate}} pageInfo{hasNextPage}}}}}",
        variables:{owner,name,pr:ctx.pr}
      })
    });
    const repo = result?.data?.repository, link = repo?.pullRequest?.closingIssuesReferences;
    if (result && !result.errors?.length && repo?.nameWithOwner === ctx.repo && repo.isPrivate === false &&
        repo.pullRequest?.number === ctx.pr && Array.isArray(link?.nodes) && link.nodes.length <= MAX_LINKS &&
        link.pageInfo?.hasNextPage === false) {
      // A successful authoritative answer (even empty or foreign-only) takes precedence over body hints.
      const nodes = link.nodes.filter(x=>x?.__typename==="Issue" && x.repository?.nameWithOwner===ctx.repo &&
        x.repository.isPrivate===false && issueNumber(x.number,ctx.pr));
      return nodes.length ? Math.min(...nodes.map(x=>x.number)) : null;
    }
  }
  // No GraphQL credential or authoritative response: validate conservative public closing-keyword candidates.
  const candidates = closingIssueCandidates(pr, ctx.repo);
  const base = API+"/repos/"+ctx.repo;
  const verified = await Promise.all(candidates.map(async n=>{
    const issue = await request(base+"/issues/"+n,{headers});
    return issue?.number === n && issue.repository_url === base && issue.url === base+"/issues/"+n &&
      !Object.hasOwn(issue,"pull_request") ? n : null;
  }));
  return verified.find(n=>n !== null) ?? null;
}
