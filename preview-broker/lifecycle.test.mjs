import {test} from "node:test";
import assert from "node:assert/strict";
import {Lifecycle, identity, isPreviewHostname, manifestEntries} from "./lifecycle.mjs";
import {Provider} from "./provider.mjs";
import {closingIssueCandidates, resolveLinkedIssue} from "./issue-number.mjs";
import {authenticate} from "./worker.mjs";
import {generateKeyPairSync, sign} from "node:crypto";

const context={repo:"pyrlyn/test",repoId:42,pr:7,head:"a".repeat(40),branch:"Feature/A",run:"123",attempt:"1"};
const manifest={"/index.html":"a".repeat(32),"/assets/site.js":"b".repeat(32)};
const clone=x=>structuredClone(x);
function fixture(){
  const records=new Map(), projects=new Map(), domains=new Map(), dns=new Map(), deployments=new Map(), operations=[];
  let pr={number:7,title:"Resolve search / bug!",state:"open",head:{sha:context.head,ref:context.branch,repo:{id:42}},
    base:{repo:{id:42,private:false,visibility:"public",full_name:"pyrlyn/test"}}};
  let count=0, pending=false, afterDeleteDns=null, linkedIssue=null, linkedLookups=0;
  const store={get:async k=>clone(records.get(k)),put:async(k,v)=>records.set(k,clone(v)),list:async()=>records};
  const provider={
    getProject:async n=>clone(projects.get(n)??null),
    createProject:async(name,branch)=>{
      operations.push(["create-project",name]); const p={id:"proj"+(++count),name,subdomain:name+".pages.dev",production_branch:branch,source:null,domains:[name+".pages.dev"]};
      projects.set(name,p);return clone(p);
    },
    uploadToken:async()=> "scoped-fixture-token-not-real",
    ensureAssets:async()=>{},
    createDeployment:async(name,_manifest,head)=>{
      operations.push(["deploy",name,head]);
      const d={id:"dep"+(++count),project_name:name,environment:"production",url:"https://abcd1234."+name+".pages.dev",
        deployment_trigger:{metadata:{branch:"preview",commit_hash:head}},
        latest_stage:{name:"deploy",status:pending?"active":"success"}};
      deployments.set(d.id,d); if(!pending)projects.get(name).canonical_deployment={id:d.id}; return clone(d);
    },
    getDeployment:async(_n,id)=>clone(deployments.get(id)),
    getDomain:async(n,h)=>clone(domains.get(n+":"+h)??null),
    createDomain:async(n,h)=>{operations.push(["create-domain",n,h]);const d={id:"dom"+(++count),name:h,status:"active"};domains.set(n+":"+h,d);projects.get(n).domains.push(h);return clone(d);},
    dnsByName:async(h)=>[...dns.values()].filter(d=>d.name===h).map(clone),
    createDns:async(name,content,comment)=>{operations.push(["create-dns",name]);const d={id:"dns"+(++count),name,type:"CNAME",content,comment,proxied:true};dns.set(d.id,d);return clone(d);},
    deleteDns:async id=>{operations.push(["delete-dns",id]);dns.delete(id);if(afterDeleteDns)afterDeleteDns();},
    deleteDomain:async(n,h)=>{operations.push(["delete-domain",n,h]);domains.delete(n+":"+h);projects.get(n).domains=projects.get(n).domains.filter(x=>x!==h);},
    deleteProject:async n=>{operations.push(["delete-project",n]);projects.delete(n);}
  };
  const github={pr:async()=>clone(pr),linkedIssue:async()=>{linkedLookups++;return linkedIssue;}};
  const lifecycle=new Lifecycle(store,provider,github,()=> "fixture-"+(++count));
  const f={lifecycle,records,projects,domains,dns,deployments,operations,provider,pr,store,
    setPending:v=>pending=v,afterDeleteDns:cb=>afterDeleteDns=cb,
    setLinkedIssue:n=>linkedIssue=n,linkedLookups:()=>linkedLookups};
  f.publish=async(ctx=context)=>{const p=await lifecycle.prepare(ctx);return lifecycle.finalize(ctx,{lease:p.lease,manifest});};
  return f;
}

test("stable hostname with collision-free repo/PR suffix, sanitized length",()=>{
  const a=identity(42,7,"test","path/A");
  assert.equal(a.hostname,"path-a-test-pr7-r42.preview.pyrlyn.dev");
  assert.equal(a.project,"pyrlyn-pr-r42-p7");
  assert.notEqual(a.hostname,identity(43,7,"test","path/A").hostname);
  assert.notEqual(a.hostname,identity(42,8,"test","path/A").hostname);
  assert.ok(identity(42,7,"test","a".repeat(200)).hostname.split(".")[0].length<=63);
});
test("nested title hostname rejects foreign, first-level and deeper names; truncation retains repo and IDs",()=>{
  const ids=identity(42,7,"test","a".repeat(200));
  assert.match(ids.hostname,/-test-pr7-r42\.preview\.pyrlyn\.dev$/);
  assert.equal(ids.hostname.split(".")[0].length,63);
  assert.equal(identity(42,7,"test","!!!").hostname,"pr-test-pr7-r42.preview.pyrlyn.dev");
  assert.throws(()=>identity(42,7,"test",undefined),/title/);
  assert.equal(isPreviewHostname(ids.hostname,ids.project),true);
  assert.equal(isPreviewHostname(ids.hostname,"pyrlyn-pr-r43-p7"),false);
  for(const bad of ["preview.pyrlyn.dev","x-pr7-r42.pyrlyn.dev","x-pr7-r42.preview.pyrlyn.dev.evil",
    "x.y-pr7-r42.preview.pyrlyn.dev","x-pr7-r42.preview.pyrlyn.dev\n","a".repeat(64)+"-pr7-r42.preview.pyrlyn.dev"])
    assert.equal(isPreviewHostname(bad),false,bad);
});
test("legacy or wrong-id ledger aliases fail closed for lookup, finalize and cleanup",async()=>{
  for(const bad of ["old-test-pr7-r42.pyrlyn.dev","x-pr7-r43.preview.pyrlyn.dev","x.y-pr7-r42.preview.pyrlyn.dev"]){
    const f=fixture(),p=await f.lifecycle.prepare(context),r=f.records.get("preview:42:7");
    r.hostname=bad;f.records.set(r.key,r);
    await assert.rejects(()=>f.lifecycle.prepare(context),/manual reconciliation/);
    await assert.rejects(()=>f.lifecycle.finalize(context,{lease:p.lease,manifest}),/manual reconciliation/);
    f.pr.state="closed";
    await assert.rejects(()=>f.lifecycle.cleanup(context),/manual reconciliation/);
    assert.deepEqual(f.operations.map(x=>x[0]),["create-project"]);
  }
});
test("linked issue displayed at first creation and stable throughout title/issue changes, cleanup and reopen",async()=>{
  const f=fixture();f.setLinkedIssue(123);
  const initial=await f.publish();
  assert.equal(initial.hostname,"resolve-search-bug-test-issue123-pr7-r42.preview.pyrlyn.dev");
  assert.equal(f.records.get("preview:42:7").issueNumber,123);
  assert.equal(f.linkedLookups(),1);
  f.pr.title="New title";f.setLinkedIssue(456);
  const newer={...context,head:"c".repeat(40),run:"124"};f.pr.head.sha=newer.head;
  assert.equal((await f.publish(newer)).hostname,initial.hostname);
  assert.equal(f.linkedLookups(),1);
  f.pr.state="closed";
  assert.equal((await f.lifecycle.cleanup(newer)).status,"deleted");
  assert.deepEqual(f.operations.slice(-3).map(x=>x[0]),["delete-dns","delete-domain","delete-project"]);
  f.pr.state="open";
  assert.equal((await f.publish({...newer,run:"125"})).hostname,initial.hostname);
  assert.equal(f.linkedLookups(),1);
  const long=identity(42,7,"test","a".repeat(200),123);
  assert.match(long.hostname,/-test-issue123-pr7-r42\.preview\.pyrlyn\.dev$/);
  assert.equal(long.hostname.split(".")[0].length,63);
  assert.notEqual(long.hostname,identity(42,8,"test","a".repeat(200),123).hostname);
  assert.notEqual(long.hostname,identity(43,7,"test","a".repeat(200),123).hostname);
  assert.throws(()=>identity(42,7,"test","title",7),/linked issue/);
});
test("stored issue number must match alias before any mutation",async()=>{
  const f=fixture();f.setLinkedIssue(123);const p=await f.lifecycle.prepare(context);
  const r=f.records.get("preview:42:7");r.issueNumber=456;f.records.set(r.key,r);
  await assert.rejects(()=>f.lifecycle.finalize(context,{lease:p.lease,manifest}),/manual reconciliation/);
  f.pr.state="closed";
  await assert.rejects(()=>f.lifecycle.cleanup(context),/manual reconciliation/);
  assert.deepEqual(f.operations.map(x=>x[0]),["create-project"]);
});
const defaultTarget = body=>({number:7,body,base:{ref:"main",repo:{default_branch:"main"}}});
const issueReply = n=>({number:n,repository_url:"https://api.github.com/repos/pyrlyn/test",url:"https://api.github.com/repos/pyrlyn/test/issues/"+n});
const jsonResponse = value=>new Response(JSON.stringify(value));
test("public closing refs only for default target, exact same repo, standalone and outside code/comments",()=>{
  const body=[
    "Fixes #6","Closes: pyrlyn/test#8","Resolves #6","Closed #7","Fixes elsewhere/test#1",
    "text Fixes #1","Fixes `#2`","    Fixes #3","> Closes #4","Fixes #5 trailing text",
    "```md","Fixes #9","```","~~~","Resolves #10","~~~",
    "<!--","Fixes #11","-->","<pre>","Closes #12","</pre>","Fixes #999999999999999999"
  ].join("\n");
  assert.deepEqual(closingIssueCandidates(defaultTarget(body),"pyrlyn/test"),[6,8]);
  assert.deepEqual(closingIssueCandidates(defaultTarget("<!-- hidden --><pre>\nFixes #2\n</pre>\nFixes #6"),"pyrlyn/test"),[]);
  assert.deepEqual(closingIssueCandidates(defaultTarget("<!-- hidden -->```\nFixes #2\n```"),"pyrlyn/test"),[]);
  assert.deepEqual(closingIssueCandidates({...defaultTarget(body),base:{ref:"other",repo:{default_branch:"main"}}},"pyrlyn/test"),[]);
  assert.deepEqual(closingIssueCandidates(defaultTarget(Array.from({length:20},(_,i)=>"Fixes #"+(30-i)).join("\n")),"pyrlyn/test"),[11,12,13,14,15,16,17,18,19,20]);
});
test("public REST validates existing same-repo issue, not PR; bounded, unavailable and self fallback",async()=>{
  const calls=[];
  const fetcher=async(url,init)=>{
    calls.push([url,init]);
    const n=Number(url.split("/").pop());
    if(n===2)return jsonResponse({...issueReply(2),pull_request:{}});
    if(n===3)return jsonResponse({...issueReply(3),repository_url:"https://api.github.com/repos/foreign/test"});
    if(n===4)return new Response("",{status:404});
    if(n===5)return jsonResponse(issueReply(5));
    return new Response("",{status:503});
  };
  assert.equal(await resolveLinkedIssue(context,defaultTarget("Manually linked only"),undefined,fetcher),null);
  assert.equal(calls.length,0);
  const body=["Fixes #9","Fixes #7","Fixes #2","Fixes #3","Fixes #4","Fixes #5","Fixes other/test#1","```","Fixes #1","```"].join("\n");
  assert.equal(await resolveLinkedIssue(context,defaultTarget(body),undefined,fetcher),5);
  assert.equal(calls.length,5);
  assert.ok(calls.every(([url,init])=>url.startsWith("https://api.github.com/repos/pyrlyn/test/issues/") && !init.headers.Authorization));
  calls.length=0;
  assert.equal(await resolveLinkedIssue(context,defaultTarget("Fixes #2"),undefined,fetcher),null);
  assert.equal(await resolveLinkedIssue(context,defaultTarget("Fixes #4"),undefined,fetcher),null);
  calls.length=0;
  assert.equal(await resolveLinkedIssue(context,defaultTarget(Array.from({length:20},(_,i)=>"Fixes #"+(50+i)).join("\n")),undefined,fetcher),null);
  assert.equal(calls.length,10);
  assert.equal(await resolveLinkedIssue({...context,repo:"other/repo"},defaultTarget("Fixes #5"),undefined,fetcher),null);
});
test("existing GraphQL read credential gives genuine manual links, excludes foreign/self, authoritative empty wins",async()=>{
  const calls=[];
  const node=(number,nameWithOwner="pyrlyn/test",isPrivate=false)=>({__typename:"Issue",number,repository:{nameWithOwner,isPrivate}});
  const graph=nodes=>({data:{repository:{nameWithOwner:"pyrlyn/test",isPrivate:false,pullRequest:{number:7,
    closingIssuesReferences:{nodes,pageInfo:{hasNextPage:false}}}}}});
  let result=graph([node(40),node(11),node(2,"other/test"),node(3,"pyrlyn/test",true),node(7)]);
  const fetcher=async(url,init)=>{
    calls.push([url,init]);
    if(url.endsWith("/graphql"))return jsonResponse(result);
    return jsonResponse(issueReply(5));
  };
  const pr=defaultTarget("Fixes #5");
  assert.equal(await resolveLinkedIssue(context,pr,"existing-fixture",fetcher),11);
  assert.equal(calls.length,1);
  assert.equal(calls[0][0],"https://api.github.com/graphql");
  assert.equal(calls[0][1].headers.Authorization,"Bearer existing-fixture");
  assert.match(JSON.parse(calls[0][1].body).query,/excludeUserLinked:false/);
  assert.deepEqual(JSON.parse(calls[0][1].body).variables,{owner:"pyrlyn",name:"test",pr:7});
  result=graph([]);calls.length=0;
  assert.equal(await resolveLinkedIssue(context,pr,"existing-fixture",fetcher),null);
  assert.equal(calls.length,1);
  result={errors:[{message:"denied"}]};calls.length=0;
  assert.equal(await resolveLinkedIssue(context,pr,"existing-fixture",fetcher),5);
  assert.equal(calls.length,2);
  assert.equal(calls[1][1].headers.Authorization,undefined);
});
test("manifest rejects control files, path escape, no index and invalid hash",()=>{
  assert.equal(manifestEntries(manifest).length,2);
  for(const bad of ["/../x","/functions/x","/_worker.js","/_headers","/.env","/hello%2fworld","/a//b","/wrangler.toml"]){
    assert.throws(()=>manifestEntries({...manifest,[bad]:"c".repeat(32)}));
  }
  assert.throws(()=>manifestEntries({"/foo":"a".repeat(32)}));
  assert.throws(()=>manifestEntries({"/index.html":"bad"}));
});
test("create, update same hostname without delete, close exact ownership, replay",async()=>{
  const f=fixture(),first=await f.publish();
  assert.equal(first.status,"active");
  assert.equal(first.hostname,"resolve-search-bug-test-pr7-r42.preview.pyrlyn.dev");
  assert.deepEqual(f.operations.map(x=>x[0]),["create-project","deploy","create-domain","create-dns"]);
  const newer={...context,head:"c".repeat(40),run:"124"};f.pr.head.sha=newer.head;
  f.pr.title="Completely changed title";
  const second=await f.publish(newer);
  assert.equal(second.hostname,first.hostname);
  assert.deepEqual(f.operations.map(x=>x[0]),["create-project","deploy","create-domain","create-dns","deploy"]);
  const replay=await f.lifecycle.prepare(newer);
  assert.equal(replay.status,"active");
  f.pr.state="closed";
  assert.equal((await f.lifecycle.cleanup(newer)).status,"deleted");
  assert.deepEqual(f.operations.slice(-3).map(x=>x[0]),["delete-dns","delete-domain","delete-project"]);
  assert.equal((await f.lifecycle.cleanup(newer)).status,"absent");
  assert.equal(f.projects.size,0);
  f.pr.state="open"; f.pr.title="Another title again";
  assert.equal((await f.publish({...newer,run:"126"})).hostname,first.hostname);
});
test("open PR cannot cleanup; stale and fork cannot prepare",async()=>{
  const f=fixture();await f.publish();
  await assert.rejects(()=>f.lifecycle.cleanup(context),/not current/);
  await assert.rejects(()=>f.lifecycle.prepare({...context,head:"c".repeat(40)}),/not current/);
  f.pr.head.repo.id=43;await assert.rejects(()=>f.lifecycle.prepare(context),/not current/);
  assert.equal(f.operations.length,4);
});
test("foreign project or preexisting DNS is never adopted",async()=>{
  for(const resource of ["project","dns"]){
    const f=fixture(),ids=identity(42,7,"test",f.pr.title);
    if(resource==="project")f.projects.set(ids.project,{id:"foreign"});
    else f.dns.set("foreign",{id:"foreign",name:ids.hostname});
    await assert.rejects(()=>f.lifecycle.prepare(context),/occupied/);
    assert.equal(f.operations.length,0);
  }
});
test("modified DNS record or other attached domain blocks destructive cleanup",async()=>{
  for(const conflict of ["dns","domain","project"]){
    const f=fixture();await f.publish();f.pr.state="closed";
    if(conflict==="dns") [...f.dns.values()][0].comment="foreign";
    else if(conflict==="domain") [...f.projects.values()][0].domains.push("production.pyrlyn.dev");
    else [...f.projects.values()][0].id="replaced";
    await assert.rejects(()=>f.lifecycle.cleanup(context),/mismatch/);
    assert.equal(f.operations.length,4);
  }
});
test("pending replacement never deletes current artifact or adds DNS early",async()=>{
  const f=fixture();f.setPending(true);const p=await f.lifecycle.prepare(context);
  assert.equal((await f.lifecycle.finalize(context,{lease:p.lease,manifest})).status,"pending");
  assert.equal(f.dns.size,0);assert.equal(f.domains.size,0);
  const newer={...context,head:"c".repeat(40),run:"124"};f.pr.head.sha=newer.head;
  await assert.rejects(()=>f.lifecycle.prepare(newer),/not terminal/);
  assert.deepEqual(f.operations.map(x=>x[0]),["create-project","deploy"]);
});
test("reopen during cleanup stops later deletion and restores same preview",async()=>{
  const f=fixture();const initial=await f.publish();f.pr.state="closed";
  f.afterDeleteDns(()=>{f.pr.state="open";});
  await assert.rejects(()=>f.lifecycle.cleanup(context),/not current/);
  assert.equal(f.projects.size,1);assert.equal(f.domains.size,1);assert.equal(f.dns.size,0);
  const reopened={...context,run:"125"};
  const result=await f.publish(reopened);
  assert.equal(result.hostname,initial.hostname);
  assert.equal(f.dns.size,1);
});
test("ambiguous create leaves ledger, never adopts or deletes a possible foreign resource",async()=>{
  const f=fixture();
  f.provider.createProject=async(name,branch)=>{f.projects.set(name,{id:"unknown",name,production_branch:branch});throw Error("network lost");};
  await assert.rejects(()=>f.lifecycle.prepare(context),/network lost/);
  await assert.rejects(()=>f.lifecycle.prepare(context),/reconciliation/);
  f.pr.state="closed";
  await assert.rejects(()=>f.lifecycle.cleanup(context),/reconciliation/);
  assert.equal(f.projects.size,1);
});
test("provider multipart only checked static manifest, technical branch and noindex",async()=>{
  const calls=[];
  const p=new Provider({CF_ACCOUNT_ID:"a".repeat(32),CF_ZONE_ID:"b".repeat(32),CF_PAGES_TOKEN:"pages-fixture",CF_DNS_TOKEN:"dns-fixture"},
    async(url,init)=>{calls.push([url,init]);return new Response(JSON.stringify({success:true,result:{id:"fixture"}}));});
  await p.createDeployment("pyrlyn-pr-r42-p7",manifest,context.head);
  const [url,init]=calls[0];assert.match(url,/pyrlyn-pr-r42-p7\/deployments$/);
  assert.equal(init.headers.Authorization,"Bearer pages-fixture");
  assert.equal(init.body.get("manifest"),JSON.stringify(manifest));assert.equal(init.body.get("branch"),"preview");
  assert.match(await init.body.get("_headers").text(),/noindex/);
  assert.throws(()=>p.deleteProject("real-production"));
});
test("provider accepts only exact nested CNAME and matching Pages project domain",async()=>{
  const calls=[];
  const p=new Provider({CF_ACCOUNT_ID:"a".repeat(32),CF_ZONE_ID:"b".repeat(32),CF_PAGES_TOKEN:"pages-fixture",CF_DNS_TOKEN:"dns-fixture"},
    async(url,init)=>{calls.push([url,init]);return new Response(JSON.stringify({success:true,result:{id:"fixture"}}));});
  const name="test-pr7-r42.preview.pyrlyn.dev",project="pyrlyn-pr-r42-p7",target=project+".pages.dev";
  await p.createDns(name,target,"pyrlyn-preview:fixture");
  assert.deepEqual(JSON.parse(calls[0][1].body),{type:"CNAME",name,content:target,comment:"pyrlyn-preview:fixture",proxied:true,ttl:1});
  assert.equal(calls[0][1].headers.Authorization,"Bearer dns-fixture");
  await p.createDomain(project,name);
  assert.deepEqual(JSON.parse(calls[1][1].body),{name});
  assert.equal(calls[1][1].headers.Authorization,"Bearer pages-fixture");
  for(const bad of ["test-pr7-r42.pyrlyn.dev","preview.pyrlyn.dev","x.y-pr7-r42.preview.pyrlyn.dev","test-pr7-r43.preview.pyrlyn.dev"]){
    assert.throws(()=>p.createDns(bad,target,"pyrlyn-preview:fixture"));
    assert.throws(()=>p.createDomain(project,bad));
    assert.throws(()=>p.deleteDomain(project,bad));
  }
  assert.throws(()=>p.dnsByName("production.pyrlyn.dev"));
  assert.throws(()=>p.createDns(name,"pyrlyn-pr-r43-p7.pages.dev","pyrlyn-preview:fixture"));
  assert.equal(calls.length,2);
});
test("OIDC signature, exact audience, provenance, repository visibility, ref and expiry",async()=>{
  const {privateKey,publicKey}=generateKeyPairSync("rsa",{modulusLength:2048});
  const jwk={...publicKey.export({format:"jwk"}),kid:"fixture",use:"sig"};
  const workflow="d".repeat(40),now=2000000000;
  const env={CI_WORKFLOW_SHA:workflow,ALLOWED_REPOS_JSON:'{"pyrlyn/test":42}',GITHUB_OWNER_ID:"123"};
  const claims={iss:"https://token.actions.githubusercontent.com",aud:"https://pyrlyn-preview-broker.listepo.workers.dev",
    exp:now+300,iat:now,nbf:now,repository:"pyrlyn/test",repository_id:"42",repository_owner:"pyrlyn",
    repository_owner_id:"123",repository_visibility:"public",event_name:"pull_request",job_workflow_sha:workflow,
    job_workflow_ref:"pyrlyn/ci/.github/workflows/website-preview.yml@"+workflow,head_ref:"Feature/A",base_ref:"main",
    run_id:"123",run_attempt:"1",ref:"refs/pull/7/merge"};
  const jwt=(changes={})=>{
    const unsigned=Buffer.from(JSON.stringify({alg:"RS256",kid:"fixture"})).toString("base64url")+"."+
      Buffer.from(JSON.stringify({...claims,...changes})).toString("base64url");
    return unsigned+"."+sign("RSA-SHA256",Buffer.from(unsigned),privateKey).toString("base64url");
  };
  const fetcher=async url=>{assert.equal(url,"https://token.actions.githubusercontent.com/.well-known/jwks");return new Response(JSON.stringify({keys:[jwk]}));};
  const body={operation:"prepare",pr:7,head:"a".repeat(40)};
  assert.equal((await authenticate(jwt(),body,env,fetcher,now)).repoId,42);
  for(const c of [{aud:"wrong"},{job_workflow_sha:"x"},{repository_visibility:"private"},{repository_id:"43"},{ref:"refs/pull/8/merge"},{exp:now-1}])
    await assert.rejects(()=>authenticate(jwt(c),body,env,fetcher,now));
  await assert.rejects(()=>authenticate(jwt().split(".").slice(0,2).join(".")+".aaaa",body,env,fetcher,now));
  assert.equal((await authenticate(jwt({ref:"refs/heads/main"}),{...body,operation:"cleanup"},env,fetcher,now)).pr,7);
});
