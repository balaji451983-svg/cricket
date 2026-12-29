/* BATZILO separate detail pages — shared renderer.
   Data: same sample/localStorage state as index.html
   (key "batzilo-super-admin-demo-v1"). No backend is contacted;
   production needs Supabase Auth/DB/RLS. Actions save back to
   localStorage and append an audit entry. Confirmation dialogs
   (native confirm) are used only before state-changing actions. */
(function(){
"use strict";
var LS_KEY="batzilo-super-admin-demo-v1";
var page=document.body.dataset.page||"preview";
var params=new URLSearchParams(location.search);
var id=params.get("id")||"", type=params.get("type")||"";
var state=null;
try{state=JSON.parse(localStorage.getItem(LS_KEY));}catch(e){}
function esc(s){return String(s==null?"":s).replace(/[&<>"']/g,function(c){return{"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c];});}
function fmtD(d){if(!d)return"—";var x=new Date(d);return isNaN(x)?String(d):x.toLocaleDateString("en-IN",{day:"numeric",month:"short",year:"numeric"});}
function fmtDT(d){if(!d)return"—";var x=new Date(d);return isNaN(x)?String(d):x.toLocaleString("en-IN",{day:"numeric",month:"short",year:"numeric",hour:"numeric",minute:"2-digit"});}
function badge(s){var m={Active:"green",Approved:"green",Resolved:"green",Closed:"gray",Suspended:"red",Banned:"red",Rejected:"red",Accepted:"green",Pending:"amber",Open:"blue",Warning:"amber","Not connected":"amber","Not Connected":"amber",Connected:"green",Operational:"green",Unknown:"gray",Healthy:"green" ,"Unable to Verify":"gray","Not checked yet":"gray",Checking:"amber",Error:"red",Failed:"red",Online:"green",Offline:"amber","Under Review":"amber","In Progress":"violet",Expired:"gray",Removed:"gray",Inactive:"gray",High:"red",Medium:"amber",Low:"gray"};
  return '<span class="badge '+(m[s]||"")+'" data-status="'+esc(String(s).toLowerCase().replace(/\s+/g,"-"))+'">'+esc(s)+"</span>";}
function kv(rows){return '<dl class="kv">'+rows.map(function(r){return "<dt>"+esc(r[0])+"</dt><dd>"+r[1]+"</dd>";}).join("")+"</dl>";}
function initials(n){return esc(String(n||"?").split(/\s+/).map(function(w){return w[0];}).join("").slice(0,2).toUpperCase());}
function person(name,sub){return '<div class="person"><span class="avatar">'+initials(name)+'</span><span><b>'+esc(name)+'</b><br><span class="muted small">'+esc(sub||"")+"</span></span></div>";}
function find(coll,x){return state&&state[coll]?state[coll].find(function(r){return r.id===x;}):null;}
function userById(x){return find("users",x);}
function save(){try{localStorage.setItem(LS_KEY,JSON.stringify(state));}catch(e){}}
function audit(action,targetType,targetId,activity){
  state.audit.unshift({id:"AUD-"+Date.now().toString(36).toUpperCase(),admin:"Super Admin",adminId:"ADM-001",role:"Super Admin",
    action:action,targetType:targetType,targetId:targetId,reason:"",at:new Date().toISOString(),result:"Success",activity:activity});
}
function confirmAct(msg,fn){if(window.confirm(msg)){fn();save();render();}}
/* shared sidebar (original design) */
/* Sidebar cleanup: Moderation keeps Overview/Review/Preview/Team/User.
   All system management is centralized under ONE System Health parent
   (internal tabs, reached via the topbar System Health card injected by
   system-health.js — no System Health item in this sidebar, and no
   standalone API/Database/Auth/Audit/Backend entries). */
var NAV=[["Overview",null,"▦"],["Dashboard","../index.html#dashboard","▦"],["Analytics","analytics.html","◔"],["Match Details","match.html","◎"]],
    NAV2=[["Moderation",null,"⚑"],["Moderation Overview","../index.html#reports","⚑"],["Review Page","review.html","✓"],["Preview Page","preview.html","◉"],
          ["Team Moderation","../index.html#teams","♟"],["User Moderation","../index.html#users","☺"],
          ["Appeals","../index.html#appeals","⚖"]],
    NAV3=[["Support",null,"✉"],["Chat Details","chat.html","✉"],["Live Support","../live-support/index.html","☎"]],
    NAV4=[["System",null,"⚙"],["Admins & Roles","../index.html#admins","🛡"],["System Settings","settings.html","⚙"]];
var SYS_PAGES={"system-health":1,database:1,api:1,backend:1,"auth-sessions":1};
function navHtml(){
  return [NAV,NAV2,NAV3,NAV4].map(function(g){return g.map(function(item){
    if(!item[1])return '<div class="nav-label">'+esc(item[0])+"</div>";
    var active=(item[1]===page+".html")?" active":"";
    return '<a class="nav-item'+active+'" href="'+item[1]+'" title="'+esc(item[0])+'" data-tip="'+esc(item[0])+'" aria-label="'+esc(item[0])+'"><span class="nav-ic" aria-hidden="true">'+esc(item[2]||"•")+'</span><span class="lbl">'+esc(item[0])+"</span></a>";
  }).join("");}).join("");
}
var TITLES={team:"Team Details",user:"User Profile",review:"Review",preview:"Preview",settings:"Settings",
  analytics:"Analytics",match:"Match Details",chat:"Chat Details",appeal:"Appeal Review",
  suspension:"Suspension Details",warning:"Warning / Penalty",restriction:"Restriction Details",
  ticket:"Ticket Details",admin:"Admin Activity","system-health":"System Health",database:"Database Management",api:"API Management",backend:"Backend","auth-sessions":"Authentication & Sessions"};
function shell(title,sub,crumb,body){
  document.title=title+" — BATZILO Super Admin";
  document.getElementById("app").innerHTML=
  '<div class="scrim" id="scrim"></div>'+
  '<aside class="sidebar" id="sidebar" aria-label="Admin navigation">'+
    '<a class="brand" href="../index.html"><span class="brand-mark">B</span><span class="brand-text"><b>BAT<span>ZILO</span></b><small>Super Admin</small></span></a>'+
    "<nav>"+navHtml()+'</nav><div class="side-foot"><a class="btn ghost" id="logoutBtn" href="../login.html" style="display:flex">⏻ Logout / Sign Out</a></div></aside>'+
  '<div class="main"><header class="topbar">'+
    '<button class="icon-btn" id="menuBtn" aria-label="Open navigation">☰</button>'+
    '<button class="icon-btn" id="collapseBtn" aria-label="Collapse sidebar">⇤</button>'+
    '<button class="btn ghost sm" id="backBtn">← Back</button>'+
    "<div><h1>"+esc(title)+'</h1><div class="sub">'+esc(sub)+"</div></div></header>"+
  '<main class="content"><p class="breadcrumb"><a href="../index.html">Dashboard</a> / '+esc(crumb)+"</p>"+body+
  '<p class="muted small">Sample data stored only in this browser (localStorage). Production requires Supabase Auth, database and RLS — no real backend is contacted here.</p>'+
  "</main></div>";
  document.getElementById("menuBtn").onclick=function(){document.getElementById("sidebar").classList.add("open");document.getElementById("scrim").classList.add("open");};
  document.getElementById("scrim").onclick=function(){document.getElementById("sidebar").classList.remove("open");document.getElementById("scrim").classList.remove("open");};
  document.getElementById("collapseBtn").onclick=function(){document.body.classList.toggle("sidebar-collapsed");};
  document.getElementById("backBtn").onclick=function(){if(history.length>1)history.back();else location.href="../index.html";};
  var lo=document.getElementById("logoutBtn");if(lo)lo.onclick=function(){try{sessionStorage.removeItem("batzilo-admin-session");localStorage.removeItem("batzilo-demo-session");}catch(e){}};
}
function empty(title,msg,href,label){
  return '<section class="card empty"><h2>'+esc(title)+'</h2><p class="muted">'+esc(msg)+'</p>'+
    '<div class="btn-row" style="justify-content:center"><a class="btn" href="'+href+'">'+esc(label)+"</a></div></section>";
}
function noState(){return empty("No demo data in this browser yet",
  "Open the dashboard once so the sample dataset is created, then detail pages will show records here.",
  "../index.html","Open dashboard");}
function listLinks(coll,pageName,labelFn){
  if(!state[coll]||!state[coll].length)return empty("Nothing here yet","No records in the sample dataset.","../index.html","Back to dashboard");
  return '<section class="card"><h2>Choose a record</h2><div class="btn-row">'+
    state[coll].map(function(r){return '<a class="btn ghost sm" href="'+pageName+'.html?id='+encodeURIComponent(r.id)+'">'+esc(labelFn(r))+"</a>";}).join("")+"</div></section>";
}
/* ---------- page bodies ---------- */

function sysCard(t,s,d){return '<section class="card"><h2><span class="status-dot"></span> '+esc(t)+'</h2><p><b>'+esc(s)+'</b></p><p class="muted">'+esc(d)+'</p></section>';}
function databaseBody(){var T=["profiles","teams","team_private_details","team_availability_windows","team_match_slots","team_cooldowns","match_requests","matches","match_scoreboards","match_score_innings","match_score_events","match_score_snapshots","match_cancellation_requests","match_reschedule_requests","match_reminders","chat_conversations","chat_messages","chat_message_receipts","chat_message_reactions","chat_conversation_reads","chat_devices","chat_call_requests","chat_key_backups","chat_violations","notifications","user_notification_state","player_reports","team_reports","account_moderation","account_suspensions","moderation_warnings","moderation_audit_logs","moderation_email_logs","suspension_appeals","cooldown_settings","policy_documents","policy_acceptances","community_guidelines","faq_categories","faq_questions","app_user_settings","supervisor_emails","muse_admins","admin_users","admin_activity_logs","account_status_history","penalty_records","account_restrictions","support_tickets","support_messages","form_submissions","system_settings"];
 return '<section class="card"><h2>Database Management</h2><p><span class="status-dot warn"></span> <b>Not Connected in this standalone build</b></p><p class="muted">Reason: this ZIP is a static sample/localStorage prototype. No Supabase URL or publishable key is configured in this package, and no secret/service-role key is (or must ever be) embedded in frontend code. To connect production: configure the Supabase project URL + publishable (anon) key in a server-side/env config, enable RLS on every table, expose admin data only through authenticated RPCs, then this page can show live status, response time, storage and last successful check.</p><p class="muted">Last successful connection check: none in this build (never contacted). Storage: not connected. Connection errors: none attempted.</p><div class="btn-row"><a class="btn ghost sm" href="system-health.html?tab=overview">System Overview</a><a class="btn ghost sm" href="system-health.html?tab=backend">Backend</a><a class="btn ghost sm" href="system-health.html?tab=api">API Management</a></div></section>'
 +'<section class="card"><h2>Known schema tables ('+T.length+') — labelled reference, not a live query</h2><p class="muted">Table names from the known BATZILO Supabase schema (43 original public tables + 9 admin/support tables). Relationships are by foreign keys (e.g. match_requests → teams/matches, chat_messages → chat_conversations, support_messages → support_tickets, penalty_records/account_restrictions → users). Live row counts require the connected backend.</p><div class="btn-row">'+T.map(function(x){return '<span class="badge mono">'+esc(x)+'</span>';}).join("")+'</div></section>';}
function apiBody(){return sysCard("API Management","No API keys in this package","Keys are never shown in plain text and never stored in frontend HTML/JS. This build contains no secret, service-role, or provider keys to mask.")
 +'<section class="card"><h2>Secure key rules (production)</h2><ul><li>Masked by default; only a key identifier / last-4 preview may be shown.</li><li>Secrets live server-side (Supabase secrets / server env), accessed only by Edge Functions/RPCs.</li><li>Reveal/rotate/revoke requires authenticated Super Admin + re-authentication on the server — never a frontend-only password popup.</li><li>Log who rotated/revoked and when, never the secret value.</li><li>If a key was ever pasted in chat or committed to a repo, treat it as exposed: revoke it in the provider dashboard and create a new one via secure entry.</li></ul><p class="muted">Publishable/anon keys are public by design but still rely on RLS; secret/service-role keys bypass RLS and must stay server-only.</p></section>';}
function backendBody(){return sysCard("Backend","Not Connected (standalone demo)","No backend service is contacted by this ZIP. Production services: Supabase Auth, Postgres + RLS, Realtime (chat/support), Storage, and Edge Functions (e.g. Lux AI, create-admin).")
 +'<section class="card"><h2>Services</h2>'+kv([["API service","Not connected"],["Database connectivity","Not connected — see Database Management"],["Authentication","Demo login only — not real authentication"],["Storage","Not connected"],["Recent errors","None recorded in this build"],["Last successful health check","Local browser check only — see System Health"]])+'</section>';}
function authBody(){var s=null;try{s=JSON.parse(localStorage.getItem("batzilo-demo-session")||"null");}catch(e){}
 return '<section class="card"><h2>Authentication &amp; Active Sessions</h2><p class="muted">Honest status: this standalone build has no real authentication backend, so it cannot list real logins, devices, IPs, failed attempts, or revoke real sessions. No passwords or tokens are stored or shown.</p>'
 +(s?kv([["Local demo session","Present in this browser"],["Email (demo)",esc(s.email||"—")],["Role","Demo only — not verified"],["Started",esc(s.at||"—")]])+'<div class="btn-row"><button class="btn danger sm" id="revokeDemo">End local demo session</button></div>'
   :'<p><b>No local demo session in this browser.</b></p><div class="btn-row"><a class="btn sm" href="../login.html">Open demo login</a></div>')
 +'</section><section class="card"><h2>Production requirements</h2><ul><li>Supabase Auth sessions recorded server-side; admin session list via authenticated RPC with role checks.</li><li>Show user ID/email/role/login time/last activity/session expiry; device/IP only if legitimately collected.</li><li>Revoke = server-side session invalidation, Super Admin only, audit-logged.</li><li>Never expose passwords, access tokens, or refresh tokens.</li></ul></section>';}

function teamBody(){
  var t=find("teams",id);
  if(!t)return listLinks("teams","team",function(r){return r.name+" ("+r.id+")";});
  var rel=state.reports.filter(function(r){return r.target.indexOf(t.name)>-1||r.reportedId===t.ownerId;});
  var owner=userById(t.ownerId);
  return '<section class="card"><p>'+badge(t.status)+' <span class="tag-sample">Sample record</span></p>'+
    '<div class="person"><span class="avatar" style="width:64px;height:64px;font-size:22px">'+initials(t.name)+'</span><span><h2 style="font-size:26px">'+esc(t.name)+'</h2><span class="muted">Team logo placeholder (initials) · '+esc(t.id)+"</span></span></div>"+
    kv([["Captain / owner",esc(t.owner)+" ("+esc(t.ownerId)+")"],["Area",esc(t.area)],["Created",fmtD(t.created)],
        ["Availability",t.status==="Active"?"Available for matches":esc(t.status)],
        ["Members",String(t.members.length)],["Related reports",String(rel.length)]])+
    (owner?'<div class="btn-row"><a class="btn ghost sm" href="user.html?id='+encodeURIComponent(owner.id)+'">View captain profile</a>'+
      '<a class="btn ghost sm" href="preview.html?type=team&id='+encodeURIComponent(t.id)+'">Preview team</a></div>':"")+"</section>"+
    '<section class="card"><h2>Team members ('+t.members.length+')</h2><div class="grid cols2" style="margin-top:14px">'+
      t.members.map(function(m){return person(m,m===t.owner?"Captain / team owner":"Player");}).join("")+"</div></section>"+
    '<section class="card"><h2>Match history &amp; statistics</h2><p class="muted">No match records exist in this sample dataset, so no match history or statistics are invented here. Connect the production database to populate this section.</p>'+
      '<div class="btn-row"><a class="btn ghost sm" href="match.html">Open Match Details</a><a class="btn ghost sm" href="analytics.html">Open Analytics</a></div></section>'+
    '<section class="card"><h2>Related reports</h2>'+
      (rel.length?'<ul class="timeline">'+rel.map(function(r){return '<li><span class="tic">⚑</span><span><b>'+esc(r.id)+"</b> · "+esc(r.category)+" · "+badge(r.status)+'<br><span class="muted small">'+esc(r.description)+'</span><br><a href="review.html?type=report&id='+encodeURIComponent(r.id)+'">Review report</a></span></li>';}).join("")+"</ul>"
        :'<p class="muted">No reports linked to this team or its owner.</p>')+"</section>"+
    '<section class="card"><h2>Team status actions</h2><div class="btn-row" id="teamActs">'+
      ["Active","Under Review","Suspended"].map(function(s){return '<button class="btn sm '+(s==="Suspended"?"danger":s==="Active"?"green":"amber")+'" data-status="'+s+'" '+(t.status===s?"disabled":"")+">Set "+s+"</button>";}).join("")+
    "</div></section>";
}
function userBody(){
  var u=userById(id);
  if(!u)return listLinks("users","user",function(r){return r.name+" ("+r.id+")";});
  var hist=state.audit.filter(function(a){return a.targetId===id;});
  var team=state.teams.find(function(t){return t.name===u.team;});
  return '<section class="card"><p>'+badge(u.status)+' <span class="tag-sample">Sample record</span></p>'+person(u.name,u.email)+
    kv([["User ID",esc(u.id)],["Team",esc(u.team)],["Joined",fmtD(u.joined)],["Warnings",String(u.warnings)],
      ["Active suspensions",String(state.suspensions.filter(function(s){return s.userId===id&&s.status==="Active";}).length)],
      ["Active restrictions",String(state.restrictions.filter(function(r){return r.userId===id&&r.status==="Active";}).length)]])+
    '<div class="btn-row">'+(team?'<a class="btn ghost sm" href="team.html?id='+encodeURIComponent(team.id)+'">View team</a>':"")+
    '<a class="btn ghost sm" href="preview.html?type=user&id='+encodeURIComponent(u.id)+'">Preview profile</a></div></section>'+
    '<section class="card"><h2>Moderation history</h2>'+
    (hist.length?'<ul class="timeline">'+hist.map(function(a){return '<li><span class="tic">≡</span><span><b>'+esc(a.activity)+'</b><br><span class="muted small">'+fmtDT(a.at)+"</span></span></li>";}).join("")+"</ul>"
      :'<p class="muted">No moderation actions recorded for this user yet.</p>')+"</section>";
}
function reviewBody(){
  var kind=type||(id.indexOf("RPT")===0?"report":id.indexOf("SUB")===0?"submission":"");
  if(kind==="report"){
    var r=find("reports",id);if(!r)return listLinks("reports","review",function(x){return x.id+" · "+x.category;});
    var prev=state.reports.filter(function(x){return x.reportedId===r.reportedId&&x.id!==r.id;});
    return '<section class="card"><p>'+badge(r.status)+' <span class="tag-sample">Sample record</span></p><h2>Report '+esc(r.id)+"</h2>"+
      kv([["Category",esc(r.category)],["Target",esc(r.target)],["Description",esc(r.description)],
        ["Evidence",esc(r.evidence||"None attached")],["Filed",fmtDT(r.created)],
        ["Reviewer",esc(r.reviewer||"Not assigned")],["Review notes",esc(r.notes||"—")]])+
      '<div class="grid cols2"><div><h3>Reporter</h3>'+person(r.reporter,r.reporterId)+
      '<div class="btn-row"><a class="btn ghost sm" href="user.html?id='+encodeURIComponent(r.reporterId)+'">Reporter profile</a></div></div>'+
      "<div><h3>Reported user</h3>"+person(r.reported,r.reportedId)+
      '<div class="btn-row"><a class="btn ghost sm" href="user.html?id='+encodeURIComponent(r.reportedId)+'">Reported user profile</a></div></div></div></section>'+
      '<section class="card"><h2>Review history</h2>'+
      (prev.length?'<ul class="timeline">'+prev.map(function(p){return '<li><span class="tic">⚑</span><span><b>'+esc(p.id)+"</b> · "+esc(p.category)+" · "+badge(p.status)+'<br><span class="muted small">'+esc(p.description)+"</span></span></li>";}).join("")+"</ul>"
        :'<p class="muted">No previous reports about this user.</p>')+
      '<h3 style="margin-top:16px">Review actions</h3><div class="btn-row" id="reviewActs">'+
      ["Under Review","Resolved","Rejected"].map(function(s){return '<button class="btn sm '+(s==="Resolved"?"green":s==="Rejected"?"danger":"soft")+'" data-status="'+s+'">'+s+"</button>";}).join("")+"</div></section>";
  }
  var s=find("submissions",id);
  if(!s)return listLinks("submissions","review",function(x){return x.id+" · "+x.subject;});
  var u=userById(s.userId);
  return '<section class="card"><p>'+badge(s.status)+' <span class="tag-sample">Sample record</span></p><h2>Submission '+esc(s.id)+"</h2>"+
    kv([["Subject",esc(s.subject)],["Type",esc(s.type)],["Message",esc(s.message)],
      ["Attachment",esc(s.attachment||"None")],["Submitted",fmtDT(s.submitted)],["Last updated",fmtDT(s.updated)]])+
    "<h3>Submitting user</h3>"+(u?person(u.name,u.email)+'<div class="btn-row"><a class="btn ghost sm" href="user.html?id='+encodeURIComponent(u.id)+'">User profile</a></div>'
      :'<p class="muted">User record not found.</p>')+"</section>"+
    '<section class="card"><h2>Review history</h2><ul class="timeline">'+
    s.history.map(function(h){return '<li><span class="tic">▤</span><span><b>'+esc(h.action)+"</b> by "+esc(h.by)+'<br><span class="muted small">'+esc(h.note||"")+" · "+fmtDT(h.at)+"</span></span></li>";}).join("")+"</ul>"+
    '<h3 style="margin-top:16px">Review actions</h3><div class="btn-row" id="reviewActs">'+
    ["Approved","Rejected","Changes Requested","Pending"].map(function(v){return '<button class="btn sm '+(v==="Approved"?"green":v==="Rejected"?"danger":v==="Changes Requested"?"amber":"ghost")+'" data-status="'+v+'">'+v+"</button>";}).join("")+"</div></section>";
}
function previewBody(){
  var coll={team:"teams",user:"users",submission:"submissions",report:"reports",ticket:"tickets",appeal:"appeals"}[type];
  if(!coll||!id){
    return '<section class="card"><h2>Preview a record</h2><p class="muted">Choose what to preview. Preview opens here as a full page, never as a popup.</p><div class="btn-row">'+
      state.teams.map(function(t){return '<a class="btn ghost sm" href="preview.html?type=team&id='+encodeURIComponent(t.id)+'">Team: '+esc(t.name)+"</a>";}).join("")+
      state.users.slice(0,4).map(function(u){return '<a class="btn ghost sm" href="preview.html?type=user&id='+encodeURIComponent(u.id)+'">User: '+esc(u.name)+"</a>";}).join("")+
      "</div></section>";
  }
  var r=find(coll,id);
  if(!r)return empty("Record not found","No "+esc(type)+" record with ID "+esc(id)+" in the sample dataset.","preview.html","Choose another preview");
  var rows=Object.keys(r).filter(function(k){return k!=="messages"&&k!=="history";}).map(function(k){
    var v=r[k];return [k,esc(Array.isArray(v)?v.join(", "):v)];});
  var detail={team:"team.html?id=",user:"user.html?id=",ticket:"chat.html?id=",appeal:"appeal.html?id="}[type];
  return '<section class="card"><p><span class="tag-sample">Sample record</span></p><h2>'+esc(type)+" preview — "+esc(id)+"</h2>"+kv(rows)+
    (detail?'<div class="btn-row"><a class="btn" href="'+detail+encodeURIComponent(id)+'">Open full detail page</a></div>':"")+"</section>";
}
function settingsBody(){
  var s=state.settings||{};
  var fields=Object.keys(s).map(function(k){
    var numeric=typeof s[k]==="number";
    return '<div class="field"><label for="set-'+esc(k)+'">'+esc(k)+'</label><input id="set-'+esc(k)+'" data-key="'+esc(k)+'" type="'+(numeric?"number":"text")+'" value="'+esc(s[k])+'"></div>';
  }).join("");
  return '<section class="card"><h2>System settings</h2><p class="muted">Dedicated settings page. Saving updates the sample dataset in this browser and records an audit entry.</p>'+
    '<div class="grid cols2">'+fields+'</div><div class="btn-row"><button class="btn" id="saveSettings">Save settings</button>'+
    '<a class="btn ghost" href="../index.html#settings">Open settings section</a></div></section>'+
    '<section class="card"><h2>Settings history</h2>'+
    ((state.settingsHistory||[]).length?'<ul class="timeline">'+state.settingsHistory.map(function(h){return '<li><span class="tic">⚙</span><span><b>'+esc(h.field)+"</b>: "+esc(h.oldValue)+" → "+esc(h.newValue)+'<br><span class="muted small">by '+esc(h.by)+" · "+fmtDT(h.at)+"</span></span></li>";}).join("")+"</ul>"
      :'<p class="muted">No settings changes recorded.</p>')+"</section>";
}
function analyticsBody(){
  function count(coll,fn){return (state[coll]||[]).filter(fn||function(){return true;}).length;}
  var stats=[["Users",count("users")],["Active users",count("users",function(u){return u.status==="Active";})],
    ["Teams",count("teams")],["Active teams",count("teams",function(t){return t.status==="Active";})],
    ["Pending submissions",count("submissions",function(s){return s.status==="Pending";})],
    ["Open reports",count("reports",function(r){return r.status==="Open"||r.status==="Under Review";})],
    ["Open tickets",count("tickets",function(t){return t.status!=="Closed";})],
    ["Active suspensions",count("suspensions",function(s){return s.status==="Active";})]];
  var pies=null;try{pies=JSON.parse(localStorage.getItem("batzilo_pie_charts"));}catch(e){}
  var pieHtml=pies?Object.keys(pies).map(function(k){var c=pies[k];
      return '<div class="card"><h3>'+esc(c.title||k)+'</h3><div class="tablewrap"><table><tr><th>Category</th><th>Value</th></tr>'+
        (c.rows||[]).map(function(r){return "<tr><td>"+esc(Array.isArray(r)?r[0]:r.label)+"</td><td>"+esc(Array.isArray(r)?r[1]:r.value)+"</td></tr>";}).join("")+"</table></div></div>";}).join("")
    :'<section class="card"><p class="muted">Editable pie-chart data appears here after the dashboard charts are saved. Open the dashboard Analytics section to edit them.</p></section>';
  return '<section class="card"><h2>Analytics overview</h2><p class="muted">Counts below are calculated from the sample dataset in this browser — not real business statistics.</p>'+
    '<div class="grid cols3">'+stats.map(function(s){return '<div class="card" style="margin:0"><div class="stat-num">'+s[1]+'</div><b>'+esc(s[0])+"</b></div>";}).join("")+"</div></section>"+
    '<h2 style="margin:6px 0 14px">Editable chart data</h2><div class="grid cols2">'+pieHtml+"</div>"+
    '<div class="btn-row"><a class="btn" href="../index.html#dashboard">Edit charts on dashboard</a></div>';
}
function matchBody(){
  var relReports=state.reports.filter(function(r){return /match/i.test(r.target+" "+r.description);});
  var relTickets=state.tickets.filter(function(t){return /match/i.test(t.subject+" "+t.category);});
  return '<section class="card"><h2>Match details</h2><p class="muted">This sample dataset contains no match records table, so no fixtures, scores or results are invented. Match-related reports and support tickets that do exist are listed below. Connect the production database to populate full match pages.</p>'+
    '<div class="btn-row"><a class="btn ghost sm" href="analytics.html">Match analytics</a><a class="btn ghost sm" href="../index.html#dashboard">Dashboard</a></div></section>'+
    '<section class="card"><h2>Match-related reports ('+relReports.length+')</h2>'+
    (relReports.length?'<ul class="timeline">'+relReports.map(function(r){return '<li><span class="tic">⚑</span><span><b>'+esc(r.id)+"</b> · "+esc(r.target)+" · "+badge(r.status)+'<br><span class="muted small">'+esc(r.description)+'</span><br><a href="review.html?type=report&id='+encodeURIComponent(r.id)+'">Review</a></span></li>';}).join("")+"</ul>"
      :'<p class="muted">None.</p>')+"</section>"+
    '<section class="card"><h2>Match-related tickets ('+relTickets.length+')</h2>'+
    (relTickets.length?'<ul class="timeline">'+relTickets.map(function(t){return '<li><span class="tic">✉</span><span><b>'+esc(t.id)+"</b> · "+esc(t.subject)+" · "+badge(t.status)+'<br><a href="chat.html?id='+encodeURIComponent(t.id)+'">Open chat</a></span></li>';}).join("")+"</ul>"
      :'<p class="muted">None.</p>')+"</section>";
}
function chatBody(){
  var t=find("tickets",id);
  if(!t)return listLinks("tickets","chat",function(r){return r.id+" · "+r.subject;});
  return '<section class="card"><p>'+badge(t.status)+" "+badge(t.priority)+' <span class="tag-sample">Sample record</span></p><h2>'+esc(t.subject)+"</h2>"+
    kv([["Ticket",esc(t.id)],["User",esc(t.user)+" ("+esc(t.userId)+")"],["Category",esc(t.category)],
      ["Assigned to",esc(t.assignee||"Unassigned")],["Created",fmtDT(t.created)],["Last updated",fmtDT(t.updated)]])+
    '<div class="btn-row"><a class="btn ghost sm" href="user.html?id='+encodeURIComponent(t.userId)+'">User profile</a>'+
    '<a class="btn ghost sm" href="../live-support/live-chat.html">Live Support chat</a></div></section>'+
    '<section class="card"><h2>Conversation</h2><div class="chat" id="chatBox">'+
    t.messages.map(function(m){return '<div class="msg '+esc(m.from)+'"><div class="who">'+
      (m.from==="note"?"Internal note — never shown to the user":esc(m.name)+(m.from==="admin"?" · Support":""))+
      "</div>"+esc(m.text)+'<div class="when">'+fmtDT(m.at)+"</div></div>";}).join("")+"</div>"+
    '<div class="field" style="margin-top:16px"><label for="reply">Reply to '+esc(t.user)+'</label><textarea id="reply" placeholder="Type a reply…"></textarea></div>'+
    '<div class="btn-row"><button class="btn" id="sendReply">Send reply</button>'+
    '<button class="btn amber" id="addNote">Add as internal note</button>'+
    (t.status!=="Closed"?'<button class="btn ghost" id="toggleTicket">Close ticket</button>'
                        :'<button class="btn ghost" id="toggleTicket">Reopen ticket</button>')+"</div>"+
    '<div class="grid cols2"><div class="field"><label for="tStatus">Ticket status</label><select id="tStatus">'+
      ["Open","In Progress","Closed"].map(function(s){return "<option"+(s===t.status?" selected":"")+">"+s+"</option>";}).join("")+'</select></div>'+
    '<div class="field"><label for="tAssignee">Assigned admin</label><select id="tAssignee">'+
      ["Customer Support Agent","Support Manager","Super Admin"].map(function(s){return "<option"+(s===t.assignee?" selected":"")+">"+s+"</option>";}).join("")+
    '</select></div></div><div class="btn-row"><button class="btn soft" id="updateTicket">Update status &amp; assignment</button></div></section>';
}
function genericBody(coll,label,rowsFn,actionsHtml){
  var r=find(coll,id);
  if(!r)return listLinks(coll,page,function(x){return x.id;});
  return '<section class="card"><p>'+badge(r.status||"")+' <span class="tag-sample">Sample record</span></p><h2>'+esc(label)+" "+esc(r.id)+"</h2>"+
    kv(rowsFn(r))+(r.userId?'<div class="btn-row"><a class="btn ghost sm" href="user.html?id='+encodeURIComponent(r.userId)+'">User profile</a></div>':"")+
    (actionsHtml||"")+"</section>";
}
function appealBody(){
  var a=find("appeals",id);
  if(!a)return listLinks("appeals","appeal",function(r){return r.id+" · "+r.user;});
  return genericBody("appeals","Appeal",function(r){return [["User",esc(r.user)+" ("+esc(r.userId)+")"],
    ["Related decision",esc(r.related)],["Previous decision",esc(r.previous)],["Appeal message",esc(r.message)],
    ["Submitted",fmtDT(r.submitted)],["Reviewer",esc(r.reviewer||"Not assigned")]];},
    '<h3>Decision actions</h3><div class="btn-row" id="reviewActs">'+
    ["Approved","Rejected","Info Requested"].map(function(v){return '<button class="btn sm '+(v==="Approved"?"green":v==="Rejected"?"danger":"amber")+'" data-status="'+v+'">'+v+"</button>";}).join("")+"</div>");
}
function adminBody(){
  var a=find("admins",id);
  if(!a)return listLinks("admins","admin",function(r){return r.name+" ("+r.role+")";});
  var hist=state.audit.filter(function(x){return x.adminId===id;});
  return '<section class="card"><p>'+badge(a.status)+' <span class="tag-sample">Sample record</span></p>'+person(a.name,a.email)+
    kv([["Admin ID",esc(a.id)],["Role",esc(a.role)],["Department",esc(a.dept)],["Created",fmtD(a.created)]])+"</section>"+
    '<section class="card"><h2>Activity</h2>'+
    (hist.length?'<ul class="timeline">'+hist.map(function(x){return '<li><span class="tic">≡</span><span><b>'+esc(x.activity)+'</b><br><span class="muted small">'+fmtDT(x.at)+"</span></span></li>";}).join("")+"</ul>"
      :'<p class="muted">No audit activity recorded for this admin.</p>')+"</section>";
}

/* ---------- System Health: ONE parent page, internal tabs ---------- */
var SYS_TABS=[["overview","System Overview"],["api","API Management"],["database","Database Management"],
  ["auth","Authentication"],["audit","Audit Logs"],["backend","Backend Status"],["security","Security Status"],
  ["storage","Storage Status"],["support","Support System"],["connections","Service Connections"]];
function auditTabBody(){
  var list=(state&&state.audit)?state.audit.slice(0,20):[];
  return '<section class="card"><h2>Audit Logs</h2><p class="muted">Append-only activity history from the sample dataset in this browser. '+
    'Production audit rows must be insert-only in the database with role-checked read access.</p>'+
    (list.length?'<ul class="timeline">'+list.map(function(a){return '<li><span class="tic">≡</span><span><b>'+esc(a.activity||a.action)+'</b><br><span class="muted small">'+esc(a.admin||"")+' · '+esc(a.action||"")+' · '+esc(a.targetType||"")+' '+esc(a.targetId||"")+' · '+fmtDT(a.at)+' · '+esc(a.result||"")+"</span></span></li>";}).join("")+"</ul>"
      :'<p class="muted">No audit entries yet in this browser — open the dashboard and take an action, or connect the production backend for real audit records. Nothing is invented here.</p>')+"</section>";
}
function securityTabBody(){
  return '<section class="card"><h2>Security Status</h2><p><span class="status-dot"></span> <b>Warning — demo mode, production security not connected</b></p>'+
    '<ul><li>No secrets in this package: no API keys, service-role keys or passwords in frontend code (verified by scan at build time).</li>'+
    '<li>Demo login is a local session flag only — it is not authentication and must not protect real data.</li>'+
    '<li>Production: Supabase Auth + server-side role checks (exactly one Super Admin), RLS on every table, admin actions only via authenticated RPCs.</li>'+
    '<li>Ordinary Admins must never gain Super Admin through frontend changes — enforce in the database.</li>'+
    '<li>API key reveal/rotate/revoke: authenticated Super Admin + server re-authentication, audit-logged without secret values.</li></ul></section>';
}
function supportTabBody(){
  var open=(state&&state.tickets)?state.tickets.filter(function(t){return t.status!=="Closed";}).length:null;
  var total=(state&&state.tickets)?state.tickets.length:null;
  return '<section class="card"><h2>Support System</h2><p><span class="status-dot warn"></span> <b>Not connected to production realtime support</b></p>'+
    '<p class="muted">Live chat / human support in this ZIP runs on the sample dataset in this browser only. Production requires Supabase Realtime, authenticated agent assignment and RLS.</p>'+
    kv([["Support tickets (sample)",total===null?"No dataset yet — open the dashboard once":String(total)],
        ["Open tickets (sample)",open===null?"—":String(open)],
        ["Realtime connection","Not connected"],["Last successful check","Local browser check only"]])+
    '<div class="btn-row"><a class="btn ghost sm" href="../live-support/index.html">Open Live Support</a>'+
    '<a class="btn ghost sm" href="chat.html">Chat Details</a></div></section>';
}
function connectionsTabBody(){
  var rows=[["Supabase Database","Not connected","No project URL/publishable key configured in this static package"],
    ["Supabase Auth","Not connected","Demo login only; no real sessions"],
    ["API / Edge Functions","Not connected","No API calls made; no keys embedded"],
    ["Storage","Not connected","No bucket is contacted"],
    ["Realtime (chat/support)","Not connected","Sample data in this browser only"],
    ["Local demo storage","Operational (this browser)","localStorage sample dataset"],
    ["Browser connection",navigator.onLine?"Online":"Offline","Browser-reported state only — does not prove backend reachability"]];
  return '<section class="card"><h2>Service Connections</h2><p class="muted">A service is only shown as Connected after a real verified check. '+
    'In this standalone build nothing external is contacted, so external services honestly show Not connected.</p>'+
    '<div class="tablewrap"><table><tr><th>Service</th><th>Status</th><th>Detail</th></tr>'+
    rows.map(function(r){return "<tr><td><b>"+esc(r[0])+"</b></td><td>"+badge(r[1])+"</td><td>"+esc(r[2])+"</td></tr>";}).join("")+
    "</table></div></section>";
}

function storageTabBody(){
  return '<section class="card"><h2>Storage Status</h2><p class="muted">Cloud storage (Supabase Storage) is not configured in this standalone build and no bucket is contacted. '+
    'The only storage that actually runs here is this browser\'s localStorage, which holds the labelled sample dataset and is tested for real on every Refresh.</p>'+
    kv([["Cloud storage","Not connected"],["Local demo storage","Tested on Refresh — see the Storage card on the overview"],
        ["Secrets in storage","None — no API keys, service-role keys or passwords are stored"]])+"</section>";
}
function healthDetailSummary(key){
  var H=window.BZHealth; if(!H)return "";
  var r=H.checks().filter(function(x){return x.key===key;})[0]; if(!r)return "";
  return '<section class="card health-detail"><h2><span class="status-dot '+esc(r.cls)+'"></span> '+esc(r.name)+' — '+esc(r.status)+"</h2>"+
    kv([["Connection / health status",badge(r.status)],
        ["Availability",r.cls==="ok"?"Available (verified by check)":r.cls==="err"?"Unavailable — check failed":
          r.status==="Unknown"?"Unable to Verify — not checked yet":"Not available in this standalone build"],
        ["Last checked",r.checkedAt?esc(H.formatTime(r.checkedAt)):"Not checked yet"],
        ["Response / latency",r.latency==null?"Not available (no endpoint contacted)":r.latency+" ms (local probe)"],
        ["Check result",esc(r.detail)],
        ["Errors",r.error?esc(r.error):"None"]])+"</section>";
}
function healthBody(initialTab){
  var H=window.BZHealth;
  if(!H)return empty("Health checks unavailable","The system-health script did not load.","../index.html","Back to dashboard");
  var tab=params.get("tab")||initialTab||"overview";
  if(!SYS_TABS.some(function(t){return t[0]===tab;}))tab="overview";
  var rows=H.checks();
  var auditCount=(state&&state.audit)?state.audit.length:0;
  var openTickets=(state&&state.tickets)?state.tickets.filter(function(t){return t.status!=="Closed";}).length:0;
  var ov=H.overall();
  var header=
    '<section class="card health-head"><p><span class="tag-sample">Demo / sample mode — live checks, honest status</span></p>'+
    '<h2>System Health</h2><p class="muted">Monitor your application\'s services, connections, and backend health.</p>'+
    '<p><span class="status-dot '+esc(ov.cls)+'"></span> <b>Overall System Status: '+esc(ov.status)+'</b> '+
    '<span class="muted">— '+esc(ov.detail)+"</span></p>"+
    '<div class="btn-row health-refresh-row"><button class="btn" id="healthRefresh" type="button">↻ Refresh</button>'+
    '<span class="muted">Last Checked: <b id="healthLast">'+esc(H.lastChecked())+"</b></span>"+
    '<span class="muted small" id="healthChecking" role="status" aria-live="polite"></span></div>'+
    '<p class="muted small">Refresh runs real local checks (browser storage, sample dataset, online state, secure context, static-file reachability). '+
    'External services have no configuration in this package, so they honestly report <b>Not Connected</b> with the reason — '+
    'nothing is shown Connected without a verified check, and no secrets are exposed.</p></section>';
  var overview=
    '<div class="health-grid monitoring-grid">'+rows.map(function(x){
      return '<section class="card monitoring-card" data-service-card="'+esc(x.key)+'"><div class="health-status">'+
      '<span class="ic" aria-hidden="true">'+esc(x.icon||"●")+'</span><span class="monitoring-main">'+
      '<h3>'+esc(x.name)+'</h3>'+
      '<p style="margin:6px 0"><span class="status-dot '+esc(x.cls)+'" data-service-dot></span> '+
      '<span data-service-badge>'+badge(x.status)+"</span></p>"+
      '<p class="muted small" style="margin:0" data-service-detail>'+esc(x.detail)+"</p>"+
      '<p class="muted small" style="margin:6px 0 0">Last checked: '+(x.checkedAt?esc(H.formatTime(x.checkedAt)):"Not checked yet")+"</p>"+
      '<div class="btn-row"><button class="btn ghost sm" type="button" data-sys-jump="'+esc(x.tab)+'">View Status</button></div>'+
      "</span></div></section>";}).join("")+"</div>"+
    '<section class="card"><h2>Activity summary (sample dataset)</h2>'+
    kv([["Audit Activity",auditCount+" entr"+(auditCount===1?"y":"ies")+" in sample dataset"],
        ["Support System",openTickets+" open ticket(s) in sample dataset · realtime not connected"]])+"</section>"+
    '<section class="card"><h2>Current issues</h2><ul class="timeline">'+
    ["Production backend is not connected: database, authentication, API, storage and realtime need Supabase Auth, tables, RLS and secured RPCs.",
     "Admin login in this prototype is a local demo session only — it is not real authentication and must not protect real data.",
     "Sample data lives only in this browser (localStorage); clearing browser storage resets it.",
     "No secrets are exposed: this project contains no API keys, service-role keys or passwords."]
     .map(function(t){return '<li><span class="tic">!</span><span>'+esc(t)+"</span></li>";}).join("")+
    "</ul></section>";
  var panels={overview:overview,api:healthDetailSummary("api")+apiBody(),database:healthDetailSummary("database")+databaseBody(),auth:healthDetailSummary("auth")+authBody(),audit:auditTabBody(),backend:healthDetailSummary("backend")+backendBody(),security:healthDetailSummary("security")+securityTabBody(),storage:healthDetailSummary("storage")+storageTabBody(),support:supportTabBody(),connections:healthDetailSummary("connections")+connectionsTabBody()};
  return header+'<div class="sys-tabs" role="tablist" aria-label="System Health sections">'+
    SYS_TABS.map(function(t){return '<button type="button" role="tab" class="sys-tab'+(t[0]===tab?" active":"")+
      '" data-sys-tab="'+t[0]+'" aria-selected="'+(t[0]===tab)+'">'+esc(t[1])+"</button>";}).join("")+"</div>"+
    SYS_TABS.map(function(t){return '<div class="sys-panel" data-sys-panel="'+t[0]+'"'+(t[0]===tab?"":" hidden")+">"+panels[t[0]]+"</div>";}).join("");
}
var BODIES={team:teamBody,user:userBody,review:reviewBody,preview:previewBody,settings:settingsBody,
  analytics:analyticsBody,match:matchBody,chat:chatBody,ticket:chatBody,appeal:appealBody,admin:adminBody,
  "system-health":healthBody,database:databaseBody,api:apiBody,backend:backendBody,"auth-sessions":authBody,suspension:function(){return genericBody("suspensions","Suspension",function(r){return [["User",esc(r.user)+" ("+esc(r.userId)+")"],["Reason",esc(r.reason)],["Applied by",esc(r.appliedBy)],["Start",fmtDT(r.start)],["Expiry",fmtDT(r.expiry)],["Related appeal",esc(r.appeal||"None")]];});},
  warning:function(){return genericBody("warnings","Warning / Penalty",function(r){return [["User",esc(r.user)+" ("+esc(r.userId)+")"],["Type",esc(r.type)],["Penalty",esc(r.penalty)],["Reason",esc(r.reason)],["Applied by",esc(r.appliedBy)],["Applied",fmtDT(r.applied)],["Expiry",fmtDT(r.expiry)]];});},
  restriction:function(){return genericBody("restrictions","Restriction",function(r){return [["User",esc(r.user)+" ("+esc(r.userId)+")"],["Restriction",esc(r.type)],["Reason",esc(r.reason)],["Applied by",esc(r.appliedBy)],["Start",fmtDT(r.start)],["Expiry",fmtDT(r.expiry)],["Cooldown",esc(r.cooldown)]];});}};
function wire(){
  function showSysTab(t){
    document.querySelectorAll("[data-sys-tab]").forEach(function(x){
      var on=x.dataset.sysTab===t;x.classList.toggle("active",on);x.setAttribute("aria-selected",on);});
    document.querySelectorAll("[data-sys-panel]").forEach(function(pn){pn.hidden=pn.dataset.sysPanel!==t;});
    try{history.replaceState(null,"","system-health.html?tab="+t);}catch(e){}
  }
  document.querySelectorAll("[data-sys-tab]").forEach(function(b){
    b.onclick=function(){showSysTab(b.dataset.sysTab);};});
  document.querySelectorAll("[data-sys-jump]").forEach(function(b){
    b.onclick=function(){showSysTab(b.dataset.sysJump);
      var tabs=document.querySelector(".sys-tabs");
      if(tabs&&tabs.scrollIntoView)tabs.scrollIntoView({behavior:"smooth",block:"start"});};});
  var rv=document.getElementById("revokeDemo");
  if(rv)rv.onclick=function(){if(window.confirm("End the local demo session in this browser?")){
    try{localStorage.removeItem("batzilo-demo-session");}catch(e){}render();}};
  var hr=document.getElementById("healthRefresh");
  if(hr)hr.onclick=function(){
    if(!window.BZHealth||window.BZHealth.isChecking())return; /* no simultaneous runs */
    hr.disabled=true;hr.textContent="↻ Checking...";
    var note=document.getElementById("healthChecking");
    if(note)note.textContent="Checking services...";
    window.BZHealth.runChecks(function(ev){
      var card=document.querySelector('[data-service-card="'+ev.key+'"]');
      if(!card)return;
      var dot=card.querySelector("[data-service-dot]"),bd=card.querySelector("[data-service-badge]"),
          dt=card.querySelector("[data-service-detail]");
      if(ev.phase==="checking"){
        if(dot)dot.className="status-dot checking";
        if(bd)bd.innerHTML=badge("Checking");
        if(dt)dt.textContent="Checking...";
      }else if(ev.phase==="done"&&ev.result){
        if(dot)dot.className="status-dot "+ev.result.cls;
        if(bd)bd.innerHTML=badge(ev.result.status);
        if(dt)dt.textContent=ev.result.detail;
      }
    }).then(function(){render();}).catch(function(){
      hr.disabled=false;hr.textContent="↻ Refresh";
      if(note)note.textContent="Check failed — please try again.";});
  };
  var teamActs=document.getElementById("teamActs");
  if(teamActs)teamActs.addEventListener("click",function(e){
    var b=e.target.closest("button[data-status]");if(!b)return;var t=find("teams",id);
    confirmAct("Set team "+t.name+" to "+b.dataset.status+"?",function(){
      t.status=b.dataset.status;audit("Team Status","Team",t.id,"Super Admin set Team "+t.id+" to "+t.status+".");});});
  var reviewActs=document.getElementById("reviewActs");
  if(reviewActs)reviewActs.addEventListener("click",function(e){
    var b=e.target.closest("button[data-status]");if(!b)return;
    var coll=page==="appeal"?"appeals":(type==="report"||id.indexOf("RPT")===0?"reports":"submissions");
    var r=find(coll,id);if(!r)return;
    confirmAct("Set "+r.id+" to "+b.dataset.status+"?",function(){
      r.status=b.dataset.status;if(r.updated)r.updated=new Date().toISOString();
      if(r.history)r.history.push({action:b.dataset.status,by:"Super Admin",at:new Date().toISOString(),note:"Updated from separate review page."});
      audit("Review",coll,r.id,"Super Admin set "+r.id+" to "+r.status+".");});});
  var saveBtn=document.getElementById("saveSettings");
  if(saveBtn)saveBtn.onclick=function(){
    confirmAct("Save these settings?",function(){
      document.querySelectorAll("[data-key]").forEach(function(inp){
        var k=inp.dataset.key,old=state.settings[k];
        var v=typeof old==="number"?Number(inp.value):inp.value;
        if(String(old)!==String(v)){state.settingsHistory.unshift({id:"SET-"+Date.now().toString(36).toUpperCase(),
          field:k,oldValue:String(old),newValue:String(v),by:"Super Admin",at:new Date().toISOString()});state.settings[k]=v;}});
      audit("Settings","Settings","system","Super Admin updated system settings from the settings page.");});};
  var t=find("tickets",id);
  function addMsg(from){
    var box=document.getElementById("reply");var text=box.value.trim();
    if(!text){window.alert("Type a message first.");return;}
    confirmAct(from==="note"?"Add this as an internal note?":"Send this reply to "+t.user+"?",function(){
      t.messages.push({from:from,name:"Super Admin",text:text,at:new Date().toISOString()});
      t.updated=new Date().toISOString();
      audit(from==="note"?"Note":"Reply","Ticket",t.id,"Super Admin "+(from==="note"?"added an internal note to":"replied to")+" Ticket "+t.id+".");});
  }
  var sr=document.getElementById("sendReply");if(sr)sr.onclick=function(){addMsg("admin");};
  var an=document.getElementById("addNote");if(an)an.onclick=function(){addMsg("note");};
  var tt=document.getElementById("toggleTicket");
  if(tt)tt.onclick=function(){confirmAct((t.status==="Closed"?"Reopen":"Close")+" ticket "+t.id+"?",function(){
    t.status=t.status==="Closed"?"Open":"Closed";t.updated=new Date().toISOString();
    audit("Ticket","Ticket",t.id,"Super Admin set Ticket "+t.id+" to "+t.status+".");});};
  var ut=document.getElementById("updateTicket");
  if(ut)ut.onclick=function(){confirmAct("Update ticket status and assignment?",function(){
    t.status=document.getElementById("tStatus").value;t.assignee=document.getElementById("tAssignee").value;
    t.updated=new Date().toISOString();audit("Ticket","Ticket",t.id,"Super Admin updated Ticket "+t.id+".");});};
  var chatBox=document.getElementById("chatBox");if(chatBox)chatBox.scrollTop=chatBox.scrollHeight;
}
function render(){
  var SYS_TAB_FOR={database:"database",api:"api",backend:"backend","auth-sessions":"auth"};
  var isSys=page==="system-health"||!!SYS_TAB_FOR[page];
  var title=isSys?"System Health":(TITLES[page]||"Details");
  var body=isSys?healthBody(SYS_TAB_FOR[page]):(!state||!state.users?noState():(BODIES[page]?BODIES[page]():empty("Page not found","Unknown page.","../index.html","Dashboard")));
  shell(title,id?("Record "+id):"Dedicated separate page — no popup",title+(id?" / "+id:""),body);
  wire();
}
render();
})();
