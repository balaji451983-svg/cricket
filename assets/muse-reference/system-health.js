/* System Health — genuine local monitoring for this standalone build.
   No backend is contacted and no status is faked: external services
   (Supabase DB/Auth/API/Storage/Realtime) have no configuration in this
   package, so a real check honestly reports "Not Connected" with the
   exact reason. Checks that CAN run locally actually run: browser
   storage read/write, sample-dataset parse/counts, browser online
   state, secure-context, demo-session presence, and (over http/https)
   a same-origin static-file reachability probe with measured latency.
   "Connected"/green is only ever shown after a verified check passes.
   Last Checked is stored only after a check run completes; before the
   first run it reads "Not checked yet". No secrets are read or shown. */
(function(){"use strict";
var LS="batzilo-super-admin-demo-v1", HK="batzilo-health-last-checked", RK="batzilo-health-results-v1";
var checking=false, checkingPromise=null;

var SERVICES=[
  {key:"database",   name:"Database Connection", tab:"database",    icon:"▦"},
  {key:"api",        name:"API Status",          tab:"api",         icon:"⇄"},
  {key:"auth",       name:"Authentication Status",tab:"auth",       icon:"⚿"},
  {key:"backend",    name:"Backend Status",      tab:"backend",     icon:"⚙"},
  {key:"storage",    name:"Storage Status",      tab:"storage",     icon:"▤"},
  {key:"connections",name:"Service Connections", tab:"connections", icon:"●"},
  {key:"security",   name:"Security Status",     tab:"security",    icon:"🛡"}
];

function healthHref(){
  if(/\/pages\//.test(location.pathname))return "system-health.html";
  if(/\/live-support\//.test(location.pathname))return "../pages/system-health.html";
  return "pages/system-health.html";
}

/* "29 Dec 2026, 08:30 PM" in the user's local timezone. */
function formatTime(v){
  if(!v)return "Not checked yet";
  var d=new Date(v); if(isNaN(d))return "Not checked yet";
  var months=["Jan","Feb","Mar","Apr","May","Jun","Jul","Aug","Sep","Oct","Nov","Dec"];
  var h=d.getHours(), ap=h>=12?"PM":"AM", h12=h%12; if(h12===0)h12=12;
  function p(n){return (n<10?"0":"")+n;}
  return d.getDate()+" "+months[d.getMonth()]+" "+d.getFullYear()+", "+p(h12)+":"+p(d.getMinutes())+" "+ap;
}
function lastCheckedRaw(){try{return localStorage.getItem(HK);}catch(e){return null;}}
function lastChecked(){var v=lastCheckedRaw();return v?formatTime(v):"Not checked yet";}

function storedResults(){
  try{var r=JSON.parse(localStorage.getItem(RK)||"null");
    if(r&&r.at&&Array.isArray(r.results))return r;}catch(e){}
  return null;
}
/* Current display state: last completed run, or Unknown before any run. */
function checks(){
  var stored=storedResults();
  if(stored)return stored.results;
  return SERVICES.map(function(s){
    return {key:s.key,name:s.name,tab:s.tab,icon:s.icon,status:"Unknown",cls:"unknown",
      detail:"Not checked yet — press Refresh to run a real check.",
      error:"",latency:null,checkedAt:null};
  });
}
function overall(){
  var rows=checks();
  if(!lastCheckedRaw())return {status:"Unknown",cls:"unknown",
    detail:"No health check has been run in this browser yet."};
  var bad=rows.filter(function(r){return r.cls==="err";}).length;
  var warn=rows.filter(function(r){return r.cls==="warn"||r.cls==="unknown";}).length;
  if(bad)return {status:"Error",cls:"err",detail:bad+" service check(s) failed."};
  if(warn)return {status:"Warning",cls:"warn",
    detail:"Demo/sample mode — external backend services are not connected in this standalone build."};
  return {status:"Healthy",cls:"ok",detail:"All checked services passed."};
}

/* ---------- real local probes ---------- */
function probeStorage(){
  var t0=Date.now();
  try{
    var k="__bz_health_"+t0;
    localStorage.setItem(k,"1");
    var ok=localStorage.getItem(k)==="1";
    localStorage.removeItem(k);
    return {ok:ok,latency:Date.now()-t0,error:ok?"":"Storage read-back mismatch"};
  }catch(e){return {ok:false,latency:Date.now()-t0,error:String(e&&e.message||e)};}
}
function probeDataset(){
  try{
    var raw=localStorage.getItem(LS);
    if(!raw)return {present:false,detail:"Sample dataset not created yet — open the dashboard once."};
    var s=JSON.parse(raw);
    if(!s||!s.users)return {present:false,detail:"Stored data exists but has no sample dataset."};
    return {present:true,detail:"Sample dataset present: "+s.users.length+" users · "+
      (s.teams||[]).length+" teams · "+(s.tickets||[]).length+" tickets (sample, this browser only)."};
  }catch(e){return {present:false,detail:"Sample dataset could not be parsed: "+String(e&&e.message||e)};}
}
function probeStaticSite(){
  /* Same-origin reachability of this static package only. This proves
     the files are being served; it does NOT prove any backend works. */
  if(!/^https?:$/.test(location.protocol)||typeof fetch!=="function")
    return Promise.resolve({attempted:false,latency:null,
      detail:"Opened as a local file — no server to probe."});
  var t0=Date.now();
  return fetch(location.pathname,{method:"HEAD",cache:"no-store"}).then(function(r){
    return {attempted:true,ok:r.ok,code:r.status,latency:Date.now()-t0,
      detail:"Static files reachable (HTTP "+r.status+"). This does not prove a backend is connected."};
  }).catch(function(e){
    return {attempted:true,ok:false,latency:Date.now()-t0,
      detail:"Static file probe failed: "+String(e&&e.message||e)};
  });
}
function wait(ms){return new Promise(function(res){setTimeout(res,ms);});}

function runChecks(onProgress){
  if(checking&&checkingPromise)return checkingPromise; /* no simultaneous runs */
  checking=true;
  checkingPromise=(async function(){
    var results=[];
    function emit(svc,result){
      result.key=svc.key;result.name=svc.name;result.tab=svc.tab;result.icon=svc.icon;
      result.checkedAt=new Date().toISOString();
      results.push(result);
      if(onProgress)onProgress({phase:"done",key:svc.key,result:result});
    }
    function start(svc){if(onProgress)onProgress({phase:"checking",key:svc.key});}
    var storage=probeStorage(), dataset=probeDataset();
    var demoSession=false;
    try{demoSession=!!localStorage.getItem("batzilo-demo-session");}catch(e){}

    for(var i=0;i<SERVICES.length;i++){
      var svc=SERVICES[i]; start(svc);
      await wait(160); /* let the Checking state paint between probes */
      if(svc.key==="database"){
        emit(svc,{status:"Not Connected",cls:"warn",latency:null,
          detail:"No Supabase project URL or publishable key is configured in this static package, so no database connection was attempted.",
          error:"Not configured: production needs Supabase URL + publishable key in server/env config, RLS on every table, admin data via authenticated RPCs."});
      }else if(svc.key==="api"){
        emit(svc,{status:"Not Connected",cls:"warn",latency:null,
          detail:"No API endpoint is configured and no API keys are embedded, so no endpoint health check could be sent.",
          error:"Not configured: add a server-side health endpoint / Edge Function and check it with an authenticated request."});
      }else if(svc.key==="auth"){
        emit(svc,{status:"Not Connected",cls:"warn",latency:null,
          detail:demoSession
            ?"A local demo session flag exists in this browser, but that is not real authentication and no auth service was contacted."
            :"No auth service is configured and no local demo session exists in this browser.",
          error:"Production requires Supabase Auth with server-side role checks (exactly one Super Admin)."});
      }else if(svc.key==="backend"){
        var site=await probeStaticSite();
        emit(svc,{status:"Not Connected",cls:"warn",latency:site.latency,
          detail:"No backend service is contacted by this ZIP. "+site.detail+" "+dataset.detail,
          error:"Backend not configured: Supabase Auth/Postgres+RLS/Realtime/Storage/Edge Functions must be wired in production."});
      }else if(svc.key==="storage"){
        emit(svc,{status:"Not Connected",cls:"warn",latency:storage.latency,
          detail:"Cloud storage (Supabase Storage) is not configured and no bucket was contacted. "+
            (storage.ok?"Local browser storage read/write test passed in "+storage.latency+" ms (demo data only)."
                       :"Local browser storage test FAILED."),
          error:storage.ok?"Cloud storage not configured.":("Local storage error: "+storage.error)});
      }else if(svc.key==="connections"){
        var online=navigator.onLine;
        emit(svc,{status:online?"Warning":"Error",cls:online?"warn":"err",latency:null,
          detail:"Browser reports "+(online?"online":"OFFLINE")+
            "; local demo storage "+(storage.ok?"working":"unavailable")+
            ". External services (Database, Auth, API, Storage, Realtime) are not connected in this build.",
          error:online?"External services not configured — see each service card."
                      :"Browser is offline; no service can be reached."});
      }else if(svc.key==="security"){
        var secure=!!window.isSecureContext;
        emit(svc,{status:"Warning",cls:"warn",latency:null,
          detail:"Demo mode: no secrets are embedded in this package and no production security is connected. "+
            "Secure context: "+(secure?"yes":"no")+" ("+location.protocol+"). "+
            "Demo login is a local flag only and must not protect real data.",
          error:"Production security (Supabase Auth, RLS, role-checked RPCs, server-side secrets) is not connected."});
      }
    }
    var at=new Date().toISOString();
    try{
      localStorage.setItem(RK,JSON.stringify({at:at,results:results}));
      localStorage.setItem(HK,at); /* timestamp only after a completed run */
    }catch(e){}
    checking=false; checkingPromise=null;
    return {at:at,results:results};
  })();
  return checkingPromise;
}

window.BZHealth={
  services:SERVICES,checks:checks,overall:overall,
  formatTime:formatTime,lastChecked:lastChecked,lastCheckedRaw:lastCheckedRaw,
  runChecks:runChecks,isChecking:function(){return checking;},
  /* legacy: start a real run; returns current label until it completes */
  refresh:function(){runChecks();return lastChecked();}
};

/* System Health lives in the navigation bar/topbar as a compact card
   (status dot + View Status link to the System Health page/tabs) —
   there is intentionally NO System Health item in the sidebar. Any
   legacy sidebar entry is removed defensively. */
function removeSidebarHealth(){
  document.querySelectorAll('.sidebar .health-nav,.sidebar [data-page-link="system-health"],.sidebar a[href$="system-health.html"]')
    .forEach(function(el){el.remove();});
}
function injectTopbarCard(){
  removeSidebarHealth();
  var bar=document.querySelector(".topbar");if(!bar)return;
  var o=overall();
  var card=bar.querySelector(".health-topbar-card");
  if(!card){
    card=document.createElement("div");
    card.className="health-topbar-card";
    card.setAttribute("role","group");
    card.setAttribute("aria-label","System Health status");
    card.innerHTML='<span class="health-topbar-ic" aria-hidden="true">\u2665</span>'+
      '<span class="health-topbar-text"><b>System Health</b>'+
      '<span class="health-topbar-status"><span class="health-topbar-dot" aria-hidden="true"></span>'+
      '<span class="health-topbar-label"></span></span></span>'+
      '<a class="health-topbar-link" href="'+healthHref()+'">View Status \u2192</a>';
    bar.appendChild(card);
  }
  /* keep dot/label in sync with the last completed check (or Unknown) */
  var dot=card.querySelector(".health-topbar-dot"),lbl=card.querySelector(".health-topbar-label");
  var cls="health-topbar-dot "+o.cls;
  if(dot.className!==cls)dot.className=cls;
  if(lbl.textContent!==o.status)lbl.textContent=o.status;
  var tip="System Health: "+o.status+" — "+o.detail+" Last checked: "+lastChecked()+".";
  if(card.title!==tip)card.title=tip;
}
function startTopbarCard(){
  injectTopbarCard();
  if(window.MutationObserver&&document.body){
    var queued=false;
    new MutationObserver(function(){
      if(queued)return;queued=true;
      requestAnimationFrame(function(){queued=false;injectTopbarCard();});
    }).observe(document.body,{childList:true,subtree:true});
  }
}
if(document.readyState==="loading")document.addEventListener("DOMContentLoaded",startTopbarCard);
else startTopbarCard();
})();
