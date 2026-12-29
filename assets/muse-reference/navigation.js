/* BATZILO v5 — separate page navigation.
   Important detail/info views open as dedicated pages (pages/*.html),
   not popups. The modal in index.html remains only for small
   confirmation / create / edit forms. */
(function(){
"use strict";
function goPage(page,params){
  try{if(typeof save==="function")save();}catch(e){}
  var q=params?("?"+new URLSearchParams(params).toString()):"";
  location.href="pages/"+page+".html"+q;
}
window.BZGoPage=goPage;
/* Convert every detail dialog into a separate page */
var routes={
  submissionDetail:function(id){goPage("review",{type:"submission",id:id});},
  reportDetail:function(id){goPage("review",{type:"report",id:id});},
  appealDetail:function(id){goPage("appeal",{id:id});},
  teamDetail:function(id){goPage("team",{id:id});},
  userDetail:function(id){goPage("user",{id:id});},
  suspensionDetail:function(id){goPage("suspension",{id:id});},
  warningDetail:function(id){goPage("warning",{id:id});},
  restrictionDetail:function(id){goPage("restriction",{id:id});},
  ticketDetail:function(id){goPage("chat",{id:id});},
  adminActivity:function(id){goPage("admin",{id:id});}
};
Object.keys(routes).forEach(function(k){try{window[k]=routes[k];}catch(e){}});
/* Notification clicks navigate straight to the detail page */
try{
  if(typeof DETAIL!=="undefined"){
    DETAIL.submissions=routes.submissionDetail;DETAIL.reports=routes.reportDetail;
    DETAIL.teams=routes.teamDetail;DETAIL.users=routes.userDetail;
    DETAIL.appeals=routes.appealDetail;DETAIL.suspensions=routes.suspensionDetail;
    DETAIL.support=routes.ticketDetail;
  }
}catch(e){}
/* Sidebar: collapse toggle + separate-page links.
   renderNav() rewrites #nav, so re-append page links after each render. */
var topbar=document.querySelector(".topbar");
if(topbar&&!document.getElementById("collapseBtn")){
  var cb=document.createElement("button");cb.id="collapseBtn";cb.className="icon-btn";
  cb.setAttribute("aria-label","Collapse sidebar");cb.textContent="⇤";
  cb.addEventListener("click",function(){document.body.classList.toggle("sidebar-collapsed");});
  topbar.insertBefore(cb,topbar.children[1]||null);
}
/* Sidebar cleanup (hide duplicates, do not delete pages):
   - Moderation page links go under the existing Moderation group.
   - Analytics/Match Details under Overview; Chat Details under Support.
   - Admins & Roles + System Settings stay under System (rendered by index).
   - Audit Logs / Security & Backend hidden here: centralized in System Health tabs.
   - "Moderation Overview" (=Reports) and "Settings" (=System Settings) duplicates hidden;
     their pages remain accessible via Reports / System Settings / direct URL.
   - System Health: NOT in the sidebar — compact card in the topbar
     (injected by assets/system-health.js) links to its page/tabs. */
var PAGE_LINKS=[
  ["Analytics","analytics","Overview"],["Match Details","match","Overview"],
  ["Review Page","review","Moderation"],["Preview Page","preview","Moderation"],
  ["Team Moderation","team","Moderation"],["User Moderation","user","Moderation"],
  ["Chat Details","chat","Support"]];
function cleanSidebar(nav){
  nav.querySelectorAll('[data-id="audit"],[data-id="security"]').forEach(function(el){el.remove();});
  document.querySelectorAll(".health-nav").forEach(function(el){el.remove();}); /* legacy sidebar health item: now a topbar card (system-health.js) */
  nav.querySelectorAll(".nav-item").forEach(function(el){
    var lbl=el.querySelector("span:not(.nav-badge)");
    var name=(lbl?lbl.textContent:"").trim();
    if(name&&!el.title){el.title=name;el.setAttribute("data-tip",name);el.setAttribute("aria-label",name);}
    if(lbl&&!lbl.classList.contains("lbl"))lbl.classList.add("lbl");
  });
}
function groupEnd(nav,group){
  var labels=nav.querySelectorAll(".nav-label"),start=null;
  labels.forEach(function(l){if(l.textContent.trim()===group)start=l;});
  if(!start)return null;
  var el=start.nextElementSibling,last=start;
  while(el&&!el.classList.contains("nav-label")){last=el;el=el.nextElementSibling;}
  return last;
}
function addPageLinks(){
  var nav=document.getElementById("nav");if(!nav)return;
  cleanSidebar(nav);
  if(nav.querySelector("[data-page-link]"))return;
  PAGE_LINKS.forEach(function(item){
    var a=document.createElement("a");a.className="nav-item";a.href="pages/"+item[1]+".html";
    a.setAttribute("data-page-link",item[1]);
    a.title=item[0];a.setAttribute("data-tip",item[0]);a.setAttribute("aria-label",item[0]);
    a.innerHTML="<span class='nav-ic' aria-hidden='true'>"+"↗"+"</span><span class='lbl'>"+item[0]+"</span>";
    var anchor=groupEnd(nav,item[2]);
    if(anchor&&anchor.nextSibling)nav.insertBefore(a,anchor.nextSibling);
    else if(anchor)nav.appendChild(a);
    else nav.appendChild(a);
  });
}
addPageLinks();
var navEl=document.getElementById("nav");
if(navEl&&window.MutationObserver){var _q=false;new MutationObserver(function(){if(_q)return;_q=true;requestAnimationFrame(function(){_q=false;addPageLinks();});}).observe(navEl,{childList:true});}
/* Refresh-safe section routing via hash + browser back/forward */
try{
  var origGo=window.go;
  if(typeof origGo==="function"){
    window.go=function(section){origGo(section);
      try{history.replaceState(null,"","#"+section);}catch(e){}};
    var fromHash=function(){var h=location.hash.replace("#","");
      if(h&&typeof SECTIONS!=="undefined"&&SECTIONS.some(function(s){return s.id===h;}))origGo(h);};
    window.addEventListener("hashchange",fromHash);fromHash();
  }
}catch(e){}
})();
