import {GuardError, isPreviewHostname} from "./lifecycle.mjs";
const API = "https://api.cloudflare.com/client/v4";
const guard = (ok, msg) => { if (!ok) throw new GuardError(msg); };
const encode = encodeURIComponent;
export class Provider {
  constructor(env, fetcher = fetch) {
    guard(/^[a-f0-9]{32}$/.test(env.CF_ACCOUNT_ID) && /^[a-f0-9]{32}$/.test(env.CF_ZONE_ID), "Invalid broker configuration");
    guard(env.CF_PAGES_TOKEN && env.CF_DNS_TOKEN, "Broker credentials unavailable");
    this.pages = "/accounts/" + env.CF_ACCOUNT_ID + "/pages/projects";
    this.dns = "/zones/" + env.CF_ZONE_ID + "/dns_records";
    this.pagesToken = env.CF_PAGES_TOKEN; this.dnsToken = env.CF_DNS_TOKEN; this.fetcher = fetcher;
  }
  async request(path, token, method="GET", body, allowMissing=false) {
    const headers = {Authorization:"Bearer "+token};
    if (body !== undefined && !(body instanceof FormData)) { headers["Content-Type"]="application/json"; body=JSON.stringify(body); }
    const response = await this.fetcher(API+path, {method,headers,body,redirect:"error",signal:AbortSignal.timeout(15000)});
    if (allowMissing && response.status===404) return null;
    const data = await response.json();
    guard(response.ok && data.success===true, `Provider request failed (HTTP ${response.status})`);
    return data.result;
  }
  p(name, suffix="", method="GET", body, missing=false) {
    guard(/^pyrlyn-pr-r[1-9][0-9]*-p[1-9][0-9]*$/.test(name), "Unowned project namespace");
    return this.request(this.pages+"/"+encode(name)+suffix,this.pagesToken,method,body,missing);
  }
  getProject(n){return this.p(n,"","GET",undefined,true);}
  createProject(name, branch){guard(branch==="preview"&&/^pyrlyn-pr-r[1-9][0-9]*-p[1-9][0-9]*$/.test(name),"Invalid preview project");return this.request(this.pages,this.pagesToken,"POST",{name,production_branch:branch});}
  async uploadToken(n){return (await this.p(n,"/upload-token")).jwt;}
  async ensureAssets(token, hashes){
    for(let i=0;i<hashes.length;i+=500) {
      const missing=await this.request("/pages/assets/check-missing",token,"POST",{hashes:hashes.slice(i,i+500)});
      guard(Array.isArray(missing)&&missing.length===0,"Manifest references missing assets");
    }
  }
  createDeployment(n,manifest,head){
    const form=new FormData(); form.set("manifest",JSON.stringify(manifest)); form.set("branch","preview");
    form.set("_headers",new Blob(["/*\n  X-Robots-Tag: noindex, nofollow\n"],{type:"text/plain"}),"_headers");
    form.set("commit_hash",head);form.set("commit_message","PR preview");form.set("commit_dirty","false");
    return this.p(n,"/deployments","POST",form);
  }
  getDeployment(n,id){return this.p(n,"/deployments/"+encode(id));}
  getDomain(n,d){guard(isPreviewHostname(d,n),"Invalid preview domain");return this.p(n,"/domains/"+encode(d),"GET",undefined,true);}
  createDomain(n,d){guard(isPreviewHostname(d,n),"Invalid preview domain");return this.p(n,"/domains","POST",{name:d});}
  deleteDomain(n,d){guard(isPreviewHostname(d,n),"Invalid preview domain");return this.p(n,"/domains/"+encode(d),"DELETE",undefined,true);}
  deleteProject(n){return this.p(n,"","DELETE",undefined,true);}
  dnsByName(name){guard(isPreviewHostname(name),"Invalid preview hostname");return this.request(this.dns+"?name="+encode(name)+"&per_page=100",this.dnsToken);}
  createDns(name,content,comment){guard(typeof content==="string"&&content.endsWith(".pages.dev")&&isPreviewHostname(name,content.slice(0,-".pages.dev".length))&&comment.startsWith("pyrlyn-preview:"),"Invalid preview DNS identity");return this.request(this.dns,this.dnsToken,"POST",{type:"CNAME",name,content,comment,proxied:true,ttl:1});}
  deleteDns(id){return this.request(this.dns+"/"+encode(id),this.dnsToken,"DELETE",undefined,true);}
}
