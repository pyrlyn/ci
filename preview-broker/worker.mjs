import {Lifecycle, GuardError} from "./lifecycle.mjs";
import {Provider} from "./provider.mjs";
import {resolveLinkedIssue} from "./issue-number.mjs";
const ISSUER = "https://token.actions.githubusercontent.com";
const AUDIENCE = "https://pyrlyn-preview-broker.listepo.workers.dev";
const guard = (ok, message) => { if (!ok) throw new GuardError(message); };
const dec = (v) => Uint8Array.from(atob(v.replace(/-/g,"+").replace(/_/g,"/")), c=>c.charCodeAt(0));
const jsonPart = (v) => JSON.parse(new TextDecoder().decode(dec(v)));
const encoder = new TextEncoder();

export async function authenticate(token, body, env, fetcher=fetch, now=Math.floor(Date.now()/1000)) {
  guard(typeof token==="string" && token.length<=16000, "Missing OIDC token");
  const parts=token.split(".");
  guard(parts.length===3, "Malformed OIDC token");
  const header=jsonPart(parts[0]), claims=jsonPart(parts[1]);
  guard(header.alg==="RS256" && typeof header.kid==="string", "Unsupported OIDC algorithm");
  const jwks=await fetcher(ISSUER+"/.well-known/jwks",{redirect:"error",signal:AbortSignal.timeout(10000)});
  guard(jwks.ok,"OIDC keys unavailable");
  const keys=(await jwks.json()).keys.filter(k=>k.kid===header.kid && k.kty==="RSA" && (!k.use || k.use==="sig"));
  guard(keys.length===1,"Unknown OIDC key");
  const key=await crypto.subtle.importKey("jwk",keys[0],{name:"RSASSA-PKCS1-v1_5",hash:"SHA-256"},false,["verify"]);
  guard(await crypto.subtle.verify("RSASSA-PKCS1-v1_5",key,dec(parts[2]),encoder.encode(parts[0]+"."+parts[1])),"Invalid OIDC signature");
  guard(claims.iss===ISSUER && claims.aud===AUDIENCE && Number.isInteger(claims.exp) &&
    Number.isInteger(claims.iat) && Number.isInteger(claims.nbf) &&
    claims.exp>now && claims.iat<=now+30 && claims.nbf<=now+30 && claims.exp-claims.iat<=600,
    "Expired or invalid OIDC claims");
  const allowed=JSON.parse(env.ALLOWED_REPOS_JSON||"{}");
  const repo=claims.repository;
  guard(typeof repo==="string" && /^pyrlyn\/[a-z0-9._-]+$/i.test(repo) &&
    Object.hasOwn(allowed,repo) && String(allowed[repo])===claims.repository_id &&
    claims.repository_owner==="pyrlyn" && claims.repository_owner_id===String(env.GITHUB_OWNER_ID) &&
    claims.repository_visibility==="public" && claims.event_name==="pull_request", "OIDC repository not allowed");
  guard(/^[a-f0-9]{40}$/.test(env.CI_WORKFLOW_SHA) && claims.job_workflow_sha===env.CI_WORKFLOW_SHA &&
    claims.job_workflow_ref==="pyrlyn/ci/.github/workflows/website-preview.yml@"+env.CI_WORKFLOW_SHA,
    "OIDC workflow provenance mismatch");
  guard(Number.isSafeInteger(body.pr)&&body.pr>0 && /^[a-f0-9]{40}$/.test(body.head) &&
    typeof claims.head_ref==="string" && claims.head_ref.length>0 &&
    /^[1-9][0-9]*$/.test(claims.run_id) && /^[1-9][0-9]*$/.test(claims.run_attempt), "Invalid PR binding");
  // Merged pull_request closed events can have the base branch ref; only
  // cleanup may use that form, and live GitHub verifies the PR is closed.
  const pullRef="refs/pull/"+body.pr+"/merge";
  guard(claims.ref===pullRef || (body.operation==="cleanup" && claims.ref==="refs/heads/"+claims.base_ref),
    "OIDC pull request ref mismatch");
  return {repo,repoId:Number(claims.repository_id),pr:body.pr,head:body.head,branch:claims.head_ref,
    run:claims.run_id,attempt:claims.run_attempt};
}

async function readBody(request) {
  const limit=2*1024*1024;
  const length=Number(request.headers.get("Content-Length")||0);
  guard(length<=limit,"Request too large");
  const reader=request.body?.getReader();
  guard(reader,"Missing request");
  let total=0, chunks=[];
  while(true){
    const {done,value}=await reader.read(); if(done)break;
    total+=value.length; if(total>limit){await reader.cancel();throw new GuardError("Request too large");}
    chunks.push(value);
  }
  const bytes=new Uint8Array(total);let offset=0;
  for(const chunk of chunks){bytes.set(chunk,offset);offset+=chunk.length;}
  return JSON.parse(new TextDecoder().decode(bytes));
}

const response=(body,status=200)=>new Response(JSON.stringify(body),{status,headers:{"Content-Type":"application/json","Cache-Control":"no-store"}});
const fail=e=>response({error:e instanceof GuardError ? e.message : "Broker request failed"},e instanceof GuardError?409:500);

export default {
  async fetch(request,env) {
    try{
      guard(request.method==="POST"&&new URL(request.url).pathname==="/v1/preview","Unknown broker operation");
      const body=await readBody(request);
      guard(["prepare","finalize","cleanup"].includes(body.operation),"Unknown broker operation");
      const auth=request.headers.get("Authorization")||"";
      guard(auth.startsWith("Bearer "),"Missing OIDC authorization");
      const ctx=await authenticate(auth.slice(7),body,env);
      // The object is internal; only the authenticated front door may call it.
      const stub=env.PREVIEW_LEDGER.get(env.PREVIEW_LEDGER.idFromName("pyrlyn-pages"));
      return await stub.fetch("https://internal/lifecycle",{method:"POST",body:JSON.stringify({ctx,body})});
    }catch(e){return fail(e);}
  }
};

export class PreviewLedger {
  constructor(state,env){
    this.state=state;this.env=env;this.tail=Promise.resolve();
  }
  fetch(request){
    const result=this.tail.then(()=>this.handle(request));
    this.tail=result.catch(()=>{});
    return result;
  }
  async handle(request){
    try{
      const {ctx,body}=await request.json();
      const github={pr:async(repo,pr)=>{
        const headers={"Accept":"application/vnd.github+json","User-Agent":"pyrlyn-preview-broker"};
        if(this.env.GITHUB_READ_TOKEN) headers.Authorization="Bearer "+this.env.GITHUB_READ_TOKEN;
        const r=await fetch("https://api.github.com/repos/"+repo+"/pulls/"+pr,{headers,redirect:"error",signal:AbortSignal.timeout(12000)});
        guard(r.ok,"GitHub PR lookup failed");return r.json();
      },linkedIssue:(ctx,pr)=>resolveLinkedIssue(ctx,pr,this.env.GITHUB_READ_TOKEN)};
      const lifecycle=new Lifecycle(this.state.storage,new Provider(this.env),github);
      let value;
      if(body.operation==="prepare") value=await lifecycle.prepare(ctx);
      else if(body.operation==="finalize")value=await lifecycle.finalize(ctx,body);
      else if(body.operation==="cleanup")value=await lifecycle.cleanup(ctx);
      else throw new GuardError("Unknown broker operation");
      return response(value);
    }catch(e){return fail(e);}
  }
}
