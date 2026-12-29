/* BATZILO enhancement v13 — theme toggle (persisted), badge tagging.
   Loaded in <head> so the saved theme applies before first paint. */
(function(){"use strict";
var KEY="batzilo-theme";
function saved(){try{return localStorage.getItem(KEY);}catch(e){return null;}}
function apply(t){
  document.documentElement.setAttribute("data-theme",t==="dark"?"dark":"light");
  var m=document.querySelector('meta[name="color-scheme"]');
  if(m)m.setAttribute("content",t==="dark"?"dark":"light");
  var b=document.getElementById("themeToggle");
  if(b){b.textContent=t==="dark"?"☀":"☾";
    b.setAttribute("aria-label",t==="dark"?"Switch to light mode":"Switch to dark mode");
    b.title=t==="dark"?"Light mode":"Dark mode";b.setAttribute("aria-pressed",t==="dark");}
}
apply(saved()==="dark"?"dark":"light");
window.BZTheme={get:function(){return document.documentElement.getAttribute("data-theme");},
  set:function(t){try{localStorage.setItem(KEY,t);}catch(e){}apply(t);
    try{window.dispatchEvent(new CustomEvent("batzilo-theme",{detail:t}));}catch(e){}},
  toggle:function(){this.set(this.get()==="dark"?"light":"dark");}};
function injectToggle(){
  if(document.getElementById("themeToggle"))return;
  var host=document.querySelector(".topbar")||document.querySelector("header");
  var b=document.createElement("button");
  b.id="themeToggle";b.type="button";b.className="icon-btn";
  b.addEventListener("click",function(){window.BZTheme.toggle();});
  if(host){host.appendChild(b);}
  else if(document.body){b.style.cssText="position:fixed;top:14px;right:14px;z-index:90";document.body.appendChild(b);}
  else return;
  apply(window.BZTheme.get());
}
/* Tag plain .badge elements (live-support etc.) with data-status from text */
var KNOWN=["under review","in progress","resolved","accepted","approved","pending","rejected",
  "suspended","suspension","banned","warning","open","active","closed","expired","inactive",
  "not connected","connected","operational","unknown","checking","error","failed","online","offline","unread"];
function tagBadges(root){
  (root||document).querySelectorAll(".badge:not([data-status])").forEach(function(el){
    var t=(el.textContent||"").trim().toLowerCase();
    if(KNOWN.indexOf(t)>-1)el.setAttribute("data-status",t.replace(/\s+/g,"-"));
  });
}
/* v14: stronger floating bubble layer (pink/blue/white, behind content) */
function injectBubbles(){
  if(!document.body||document.querySelector(".bz-bubbles"))return;
  if(window.matchMedia&&window.matchMedia("(prefers-reduced-motion: reduce)").matches)return;
  var layer=document.createElement("div");
  layer.className="bz-bubbles";layer.setAttribute("aria-hidden","true");
  var kinds=["pink","blue","white","pink","blue"],seed=20261229;
  var cores=navigator.hardwareConcurrency||4,mem=navigator.deviceMemory||4;
  var count=(window.innerWidth<680||cores<=4||mem<=2)?10:(cores>=8&&mem>=4?22:16);
  function rnd(){seed=(seed*1103515245+12345)%2147483648;return seed/2147483648;}
  for(var i=0;i<count;i++){
    var b=document.createElement("span");
    var size=Math.round(10+rnd()*76); /* 10–86px */
    b.className="bz-bubble "+kinds[i%kinds.length];
    b.style.setProperty("--s",size+"px");
    b.style.setProperty("--x",(1+rnd()*96).toFixed(1)+"%");
    b.style.setProperty("--d",(11+rnd()*15).toFixed(1)+"s"); /* 11–26s rise */
    b.style.setProperty("--delay",(-rnd()*26).toFixed(1)+"s"); /* already mid-flight */
    b.style.setProperty("--drift",Math.round(10+rnd()*26)+"px");
    b.style.setProperty("--o",(0.55+rnd()*0.4).toFixed(2));
    layer.appendChild(b);
  }
  document.body.insertBefore(layer,document.body.firstChild);
}
/* 120fps guard: sample real frame rate, degrade bubbles if device lags */
function fpsGuard(){
  if(!window.requestAnimationFrame)return;
  var frames=0,start=0,last=0,longFrames=0;
  function tick(ts){
    if(!start){start=ts;last=ts;}
    if(ts-last>34)longFrames++; /* missed 2+ frames at 60Hz */
    last=ts;frames++;
    if(ts-start<2500){requestAnimationFrame(tick);return;}
    var fps=frames/((ts-start)/1000),root=document.documentElement;
    root.setAttribute("data-fps",String(Math.round(fps)));
    if(fps<32||longFrames>frames*0.35)root.classList.add("bz-min-fps");
    else if(fps<52||longFrames>frames*0.18)root.classList.add("bz-low-fps");
  }
  requestAnimationFrame(tick);
}
function init(){
  injectBubbles();injectToggle();tagBadges(document);fpsGuard();
  document.addEventListener("visibilitychange",function(){
    document.documentElement.classList.toggle("bz-paused",document.hidden);});
  if(window.MutationObserver&&document.body){
    var queued=false,pending=[];
    new MutationObserver(function(muts){
      muts.forEach(function(m){m.addedNodes.forEach(function(n){
        if(n.nodeType===1&&!(n.classList&&n.classList.contains("bz-bubbles")))pending.push(n);});});
      if(queued)return;queued=true;
      requestAnimationFrame(function(){queued=false;injectToggle();
        var nodes=pending;pending=[];
        nodes.forEach(function(n){if(n.isConnected)tagBadges(n);});});
    }).observe(document.body,{childList:true,subtree:true});
  }
}
if(document.readyState==="loading")document.addEventListener("DOMContentLoaded",init);else init();
})();
