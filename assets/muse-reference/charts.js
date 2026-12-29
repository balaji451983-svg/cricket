/* BATZILO editable pie charts — self-contained, no CDN. Sample data labelled. */
(function(){
"use strict";
var DEFAULTS={
 users:{title:"User Analytics",rows:[["Active users",68,"#2563eb"],["Inactive users",24,"#93c5fd"],["New this week",8,"#059669"]]},
 teams:{title:"Team Analytics",rows:[["Available teams",42,"#2563eb"],["Active teams",35,"#7c3aed"],["Unavailable",23,"#f59e0b"]]},
 matches:{title:"Match Analytics",rows:[["Completed",54,"#059669"],["Upcoming",31,"#2563eb"],["Cancelled",15,"#dc2626"]]},
 support:{title:"Support Analytics",rows:[["Open tickets",18,"#f59e0b"],["Pending tickets",12,"#2563eb"],["Resolved tickets",47,"#059669"]]},
 moderation:{title:"Moderation Analytics",rows:[["Warnings",26,"#f59e0b"],["Suspensions",9,"#dc2626"],["Appeals",7,"#7c3aed"],["Reports",31,"#2563eb"]]}
};
var KEYS=["users","teams","matches","support","moderation"];
function load(){try{var v=JSON.parse(localStorage.getItem("batzilo_pie_charts"));if(v&&v.users&&v.teams&&v.matches){KEYS.forEach(function(k){if(!v[k]||!v[k].rows)v[k]=JSON.parse(JSON.stringify(DEFAULTS[k]));});return v;}}catch(e){}return JSON.parse(JSON.stringify(DEFAULTS));}
var data=load();
function save(){localStorage.setItem("batzilo_pie_charts",JSON.stringify(data));}
function esc(s){return String(s).replace(/[&<>"']/g,function(c){return{"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c];});}
function draw(cv,rows){
 var ctx=cv.getContext("2d"),W=cv.width,H=cv.height,cx=W/2,cy=H/2,r=Math.min(W,H)/2-8;
 ctx.clearRect(0,0,W,H);
 var total=rows.reduce(function(a,r){return a+Math.max(0,+r[1]||0);},0)||1,start=-Math.PI/2;
 rows.forEach(function(row){var v=Math.max(0,+row[1]||0),ang=v/total*Math.PI*2;
  ctx.beginPath();ctx.moveTo(cx,cy);ctx.arc(cx,cy,r,start,start+ang);ctx.closePath();
  ctx.fillStyle=row[2]||"#2563eb";ctx.fill();ctx.strokeStyle="#fff";ctx.lineWidth=2;ctx.stroke();start+=ang;});
 var dark=document.documentElement.getAttribute("data-theme")==="dark";
 ctx.beginPath();ctx.arc(cx,cy,r*0.52,0,Math.PI*2);ctx.fillStyle=dark?"#121c33":"#fff";ctx.fill();
 ctx.fillStyle=dark?"#f2f6ff":"#0f2040";ctx.font="bold 20px Inter,system-ui,sans-serif";ctx.textAlign="center";ctx.fillText(total,cx,cy+2);
 ctx.font="11px Inter,system-ui,sans-serif";ctx.fillStyle=dark?"#b9c8e4":"#5b6b82";ctx.fillText("total",cx,cy+18);
}
function card(key){
 var c=data[key],total=c.rows.reduce(function(a,r){return a+(+r[1]||0);},0)||1;
 return '<section class="pie-card" data-chart="'+key+'"><div class="pie-head"><h3>'+esc(c.title)+'</h3>'+
 '<button type="button" class="pie-btn" data-edit="'+key+'">Edit</button></div>'+
 '<canvas width="220" height="220" aria-label="'+esc(c.title)+' pie chart"></canvas><ul class="pie-legend">'+
 c.rows.map(function(r){return '<li><span class="dot" style="background:'+esc(r[2])+'"></span>'+esc(r[0])+
 ' <b>'+esc(r[1])+'</b> ('+Math.round((+r[1]||0)/total*100)+'%)</li>';}).join("")+
 '</ul><div class="pie-editor" hidden></div></section>';
}
function renderCharts(host){
 host.innerHTML='<div class="pie-wrap"><div class="pie-title"><h2>Analytics</h2>'+
 '<span class="pie-sample">Sample data — edit to replace with real values. Saved in this browser only; connect backend for live data.</span>'+
 '<button type="button" class="pie-btn ghost" id="pieReset">Reset charts</button></div>'+
 '<div class="pie-grid">'+KEYS.map(card).join("")+'</div></div>';
 KEYS.forEach(function(k){draw(host.querySelector('[data-chart="'+k+'"] canvas'),data[k].rows);});
 host.querySelector("#pieReset").onclick=function(){data=JSON.parse(JSON.stringify(DEFAULTS));save();renderCharts(host);};
 host.querySelectorAll("[data-edit]").forEach(function(b){b.onclick=function(){openEditor(host,b.dataset.edit);};});
}
function openEditor(host,key){
 var ed=host.querySelector('[data-chart="'+key+'"] .pie-editor');ed.hidden=false;
 ed.innerHTML='<label>Chart title<input data-f="title" value="'+esc(data[key].title)+'"></label>'+
 data[key].rows.map(function(r,i){return '<div class="pie-row" data-i="'+i+'"><input data-f="label" value="'+esc(r[0])+'" aria-label="Category label">'+
 '<input data-f="value" type="number" min="0" value="'+esc(r[1])+'" aria-label="Value">'+
 '<input data-f="color" type="color" value="'+esc(r[2])+'" aria-label="Color">'+
 '<button type="button" data-del="'+i+'" aria-label="Remove category">×</button></div>';}).join("")+
 '<div class="pie-actions"><button type="button" data-add>Add category</button>'+
 '<button type="button" data-save class="primary">Save</button><button type="button" data-cancel>Cancel</button></div>';
 function collect(){var rows=[];ed.querySelectorAll(".pie-row").forEach(function(row){
   rows.push([row.querySelector('[data-f=label]').value||"Category",
   Math.max(0,+row.querySelector('[data-f=value]').value||0),
   row.querySelector('[data-f=color]').value]);});
  return{title:ed.querySelector('[data-f=title]').value||data[key].title,rows:rows.length?rows:data[key].rows};}
 ed.querySelector("[data-add]").onclick=function(){data[key]=collect();data[key].rows.push(["New category",1,"#64748b"]);renderCharts(host);openEditor(host,key);};
 ed.querySelectorAll("[data-del]").forEach(function(b){b.onclick=function(){data[key]=collect();data[key].rows.splice(+b.dataset.del,1);renderCharts(host);openEditor(host,key);};});
 ed.querySelector("[data-save]").onclick=function(){data[key]=collect();save();renderCharts(host);};
 ed.querySelector("[data-cancel]").onclick=function(){renderCharts(host);};
 /* live preview */
 var raf=0;ed.addEventListener("input",function(){if(raf)return;raf=requestAnimationFrame(function(){raf=0;var tmp=collect();draw(host.querySelector('[data-chart="'+key+'"] canvas'),tmp.rows);});});
}
function inject(){
 var content=document.getElementById("content"),title=document.getElementById("pageTitle");
 if(!content||!title)return;
 if(title.textContent.trim()==="Dashboard"&&!document.getElementById("pieCharts")){
  var host=document.createElement("div");host.id="pieCharts";content.appendChild(host);renderCharts(host);
 }
 /* Live Support links in sidebar */
 var nav=document.getElementById("nav");
 if(nav&&!document.getElementById("liveSupportLinks")){
  var d=document.createElement("div");d.id="liveSupportLinks";d.className="pie-navlinks";
  d.innerHTML='<p>Live Support</p><a href="live-support/user-support.html">User Support</a>'+
  '<a href="live-support/agent-dashboard.html">Agent Dashboard</a>'+
  '<a href="live-support/live-chat.html">Live Chat</a>'+
  '<a href="live-support/ticket-detail.html">Ticket Detail</a>';
  nav.appendChild(d);
 }
}
window.addEventListener("batzilo-theme",function(){var h=document.getElementById("pieCharts");if(h)renderCharts(h);});
document.addEventListener("DOMContentLoaded",function(){
 inject();
 var content=document.getElementById("content");
 if(content){var q=false;new MutationObserver(function(){if(q)return;q=true;requestAnimationFrame(function(){q=false;inject();});}).observe(content,{childList:true});}
});
})();
