// OpenIPTV, an open-source, ad-free IPTV player.
// Copyright (C) 2026 Hunter-Clipper and OpenIPTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// Source: https://github.com/Hunter-Clipper/OpenIPTV

/// The phone page for "Organise from your phone" (issue #165).
///
/// One self-contained page: no outside scripts, fonts, images or links except
/// the GitHub address of the open-source code. Everything that comes from the
/// TV (channel names, playlist names) is put on the page as plain text, never
/// as HTML.
String organizerPage({required String accent, required String onAccent}) =>
    _page.replaceAll('%%ACCENT%%', accent).replaceAll('%%ONACCENT%%', onAccent);

const _page = r'''<!doctype html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="referrer" content="no-referrer">
<title>Organise your channels</title>
<style>
:root{--a:%%ACCENT%%;--on:%%ONACCENT%%;--bg:#0a0a12;--card:#141726;--line:#2a2e45;--mut:#a9adc2}
*{box-sizing:border-box}
body{margin:0;background:var(--bg);color:#fff;font:16px/1.4 system-ui,sans-serif;padding-bottom:90px}
header{padding:18px 16px 8px;max-width:760px;margin:0 auto}
h1{font-size:23px;margin:0 0 6px;border-left:6px solid var(--a);padding-left:12px}
.priv{background:var(--card);border:1px solid var(--line);border-radius:12px;padding:12px 14px;font-size:14px;color:var(--mut)}
.priv b{color:#fff}.priv a{color:var(--a)}
main{max-width:760px;margin:0 auto;padding:0 16px}
nav{display:flex;gap:6px;margin:14px 0;position:sticky;top:0;background:var(--bg);padding:8px 0;z-index:5}
nav button{flex:1;padding:12px 6px;border-radius:10px;border:1px solid var(--line);background:var(--card);color:#fff;font-size:15px;font-weight:600}
nav button.on{background:var(--a);color:var(--on);border-color:var(--a)}
.tools{display:flex;gap:8px;flex-wrap:wrap;margin:6px 0 12px}
input[type=search],input[type=text],select{width:100%;padding:12px;font-size:16px;border-radius:10px;border:1px solid var(--line);background:var(--card);color:#fff}
input:focus,select:focus{outline:2px solid var(--a)}
.btn{padding:11px 14px;border-radius:10px;border:1px solid var(--line);background:var(--card);color:#fff;font-size:15px}
.btn.pri{background:var(--a);color:var(--on);border-color:var(--a);font-weight:700}
.btn:disabled{opacity:.4}
.hint{color:var(--mut);font-size:14px;margin:6px 0 12px}
ul{list-style:none;margin:0;padding:0}
li.row{display:flex;align-items:center;gap:8px;background:var(--card);border:1px solid var(--line);border-radius:12px;margin-bottom:6px;padding:6px 8px;content-visibility:auto;contain-intrinsic-size:auto 52px}
li.row.hid{opacity:.5}li.row.drag{outline:2px solid var(--a);background:#1d2140}
.grip{touch-action:none;width:40px;height:40px;display:flex;align-items:center;justify-content:center;color:var(--mut);font-size:22px;cursor:grab;flex:none}
.num{color:var(--mut);font-size:13px;width:34px;text-align:right;flex:none}
.nm{flex:1;min-width:0;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;padding:8px 2px}
.nm small{display:block;color:var(--mut);font-size:12px;overflow:hidden;text-overflow:ellipsis}
.ic{width:42px;height:42px;border-radius:10px;border:1px solid var(--line);background:transparent;color:#fff;font-size:18px;flex:none}
.bar{position:fixed;left:0;right:0;bottom:0;background:#0f1120;border-top:1px solid var(--line);padding:10px 16px;display:flex;gap:8px;align-items:center;z-index:9}
.bar .st{flex:1;font-size:14px;color:var(--mut)}
.banner{position:sticky;top:0;z-index:20;padding:12px 16px;font-weight:600;text-align:center}
.banner.bad{background:#7a1f2b}.banner.warn{background:#7a5a1f}
.ok{color:#7be0a0}.hide{display:none}
.toast{position:fixed;left:12px;right:12px;bottom:76px;max-width:520px;margin:0 auto;background:#1b2038;border:1px solid var(--a);border-radius:14px;padding:12px 14px;font-size:14px;z-index:15;box-shadow:0 6px 24px #0008}
.toast b{display:block;font-size:15px;margin-bottom:2px}.toast small{display:block;color:var(--mut);margin-top:4px}
.toast .pb{height:4px;background:#2a2e45;border-radius:2px;margin-top:8px;overflow:hidden}.toast .pb i{display:block;height:100%;width:0;background:var(--a);transition:width .2s}
</style></head><body>
<div id="banner" class="banner hide"></div>
<header><h1>Organise your channels</h1>
<div class="priv"><b>Private to your home.</b> This page comes from your TV and talks only to your TV over your home Wi-Fi. Nothing you do here is ever sent outside your home network, and no outside service is used. The code is open for anyone to check on <a href="https://github.com/Hunter-Clipper/OpenIPTV" target="_blank" rel="noopener noreferrer">GitHub</a>. Changes only reach your TV when you press <b>Save</b>.</div></header>
<main>
<nav id="tabs"></nav>
<section id="view"></section>
</main>
<div class="toast" id="toast"><b>Loading your data from the TV, please wait…</b><span id="tmsg">Starting…</span><div class="pb"><i id="tbar"></i></div><small>Reminder while you wait: none of this data ever leaves your home network.</small></div>
<div class="bar"><div class="st" id="status">Loading…</div><button class="btn" id="discard" disabled>Discard</button><button class="btn pri" id="save" disabled>Save to TV</button></div>
<script>
"use strict";
var T=new URLSearchParams(location.search).get("t")||"",S="",ended=false;
function $(i){return document.getElementById(i)}
function h(tag,attrs,kids){var e=document.createElement(tag);for(var k in (attrs||{})){var v=attrs[k];if(k==="class")e.className=v;else if(k.slice(0,2)==="on")e.addEventListener(k.slice(2),v);else if(v!==false&&v!=null)e.setAttribute(k,v===true?"":v)}
 (kids||[]).forEach(function(c){e.appendChild(typeof c==="string"?document.createTextNode(c):c)});return e}
function api(method,path,body){
 var o={method:method,headers:{"X-T":T,"X-S":S}};
 if(body!==undefined){o.headers["Content-Type"]="application/json";o.body=JSON.stringify(body)}
 return fetch(path,o).then(function(r){return r.json().catch(function(){return{}}).then(function(j){return{ok:r.ok,status:r.status,j:j}})})
}
function banner(kind,text){var b=$("banner");b.className="banner "+kind;b.textContent=text}
function endSession(text){ended=true;if(typeof toast==="function")toast(false);banner("bad",text||"Session ended. Scan the code on your TV again.");$("save").disabled=true;document.body.classList.add("ended")}
var rev="",ov=null,tab="playlists";
// ---- draft state -------------------------------------------------------
var orig={},cur={};   // playlists:[ids]; cats:[{name,label,hidden}]
// Every channel, loaded once in the background and kept. Switching lists and
// searching work on this copy, so the TV is never asked again.
var shown=500;var ch={all:[],byId:{},total:0,loading:false,done:false,order:[],sort:"provider"};
var chan={cat:"",q:"",hide:{},names:{},arranged:new Map()};
function clone(x){return JSON.parse(JSON.stringify(x))}
function changes(){
 var n=0;
 if(JSON.stringify(cur.playlists)!==JSON.stringify(orig.playlists))n++;
 cur.cats.forEach(function(c,i){var o=orig.cats[i];if(!o||o.name!==c.name)n++;});
 cur.cats.forEach(function(c){var o=orig.catMap[c.name];if(o.label!==c.label||o.hidden!==c.hidden)n++});
 n+=Object.keys(chan.hide).length+Object.keys(chan.names).length+chan.arranged.size;
 return n}
var saved=false;
function refreshBar(){var n=changes();if(n)saved=false;var st=$("status");st.className=saved&&!n?"st ok":"st";st.textContent=ended?"Session ended":(n?n+" unsaved change"+(n>1?"s":""):(saved?"Saved to your TV ✓":"No changes yet"));
 $("save").disabled=ended||!n;$("discard").disabled=ended||!n}
// ---- drag to reorder ---------------------------------------------------
function makeSortable(ul,onMove){
 ul.addEventListener("pointerdown",function(ev){
  var g=ev.target.closest(".grip");if(!g||ended)return;
  var row=g.parentNode;ev.preventDefault();row.classList.add("drag");
  function move(e){var el=document.elementFromPoint(ul.getBoundingClientRect().left+20,e.clientY);if(!el)return;
   var over=el.closest("li.row");if(over&&over!==row&&over.parentNode===ul){
    var r=over.getBoundingClientRect();if(e.clientY<r.top+r.height/2)ul.insertBefore(row,over);else ul.insertBefore(row,over.nextSibling)}
   if(e.clientY<80)window.scrollBy(0,-14);else if(e.clientY>innerHeight-140)window.scrollBy(0,14)}
  function up(){removeEventListener("pointermove",move);removeEventListener("pointerup",up);removeEventListener("pointercancel",up);row.classList.remove("drag");
   onMove([].map.call(ul.children,function(li){return li.dataset.id}))}
  addEventListener("pointermove",move);addEventListener("pointerup",up);addEventListener("pointercancel",up)})}
function mover(list,id,d){var i=list.indexOf(id),j=Math.max(0,Math.min(list.length-1,i+d));if(i<0||i===j)return list;list.splice(j,0,list.splice(i,1)[0]);return list}
function ask(title,cur0){var v=prompt(title,cur0);return v===null?null:v.trim()}
// ---- tabs --------------------------------------------------------------
function drawTabs(){var t=$("tabs");t.textContent="";[["playlists","Playlists"],["categories","Categories"],["channels","Channels"]].forEach(function(p){
 t.appendChild(h("button",{class:tab===p[0]?"on":"",onclick:function(){tab=p[0];draw()}},[p[1]]))})}
function draw(){drawTabs();var v=$("view");v.textContent="";({playlists:drawPlaylists,categories:drawCats,channels:drawChannels})[tab](v);refreshBar()}
// ---- playlists ---------------------------------------------------------
function drawPlaylists(v){
 var names={};ov.playlists.forEach(function(p){names[p.id]=p.name});
 v.appendChild(h("p",{class:"hint"},["Drag the handle to put your playlists in order, or use the arrows."]));
 v.appendChild(h("div",{class:"tools"},[h("button",{class:"btn",onclick:function(){cur.playlists.sort(function(a,b){return names[a].toLowerCase()<names[b].toLowerCase()?-1:1});draw()}},["Sort A–Z"])]));
 var ul=h("ul");cur.playlists.forEach(function(id){ul.appendChild(h("li",{class:"row","data-id":id},[
  h("div",{class:"grip"},["≡"]),h("div",{class:"nm"},[names[id]||id]),
  h("button",{class:"ic",onclick:function(){mover(cur.playlists,id,-1);draw()}},["▲"]),
  h("button",{class:"ic",onclick:function(){mover(cur.playlists,id,1);draw()}},["▼"])]))});
 makeSortable(ul,function(o){cur.playlists=o;refreshBar()});v.appendChild(ul)}
// ---- categories --------------------------------------------------------
var catQ="";
function drawCats(v){
 v.appendChild(h("p",{class:"hint"},["Drag to reorder. Tap a name to rename it. The eye hides or shows a category."]));
 var s=h("input",{type:"search",placeholder:"Find a category",value:catQ,"aria-label":"Find a category"});
 s.addEventListener("input",function(){catQ=s.value;fill()});v.appendChild(s);
 v.appendChild(h("div",{class:"tools",style:"margin-top:8px"},[
  h("button",{class:"btn",onclick:function(){cur.cats.sort(function(a,b){return a.label.toLowerCase()<b.label.toLowerCase()?-1:1});draw()}},["Sort A–Z"]),
  h("button",{class:"btn",onclick:function(){cur.cats.forEach(function(c){c.hidden=false});draw()}},["Show all"])]));
 var ul=h("ul");v.appendChild(ul);
 function fill(){ul.textContent="";var q=catQ.toLowerCase();cur.cats.forEach(function(c){
  if(q&&c.label.toLowerCase().indexOf(q)<0&&c.name.toLowerCase().indexOf(q)<0)return;
  var nm=h("div",{class:"nm",onclick:function(){var r=ask("Name for this category (empty = back to the usual name)",c.label);if(r===null)return;c.label=r||c.def;draw()}},[c.label]);
  if(c.label!==c.name)nm.appendChild(h("small",{},[c.name]));
  ul.appendChild(h("li",{class:"row"+(c.hidden?" hid":""),"data-id":c.name},[h("div",{class:"grip"},["≡"]),nm,
   h("button",{class:"ic","aria-label":c.hidden?"Show":"Hide",onclick:function(){c.hidden=!c.hidden;draw()}},[c.hidden?"🙈":"👁"]),
   h("button",{class:"ic",onclick:function(){var i=cur.cats.indexOf(c),j=i-1;if(j<0)return;cur.cats.splice(j,0,cur.cats.splice(i,1)[0]);draw()}},["▲"]),
   h("button",{class:"ic",onclick:function(){var i=cur.cats.indexOf(c),j=i+1;if(j>=cur.cats.length)return;cur.cats.splice(j,0,cur.cats.splice(i,1)[0]);draw()}},["▼"])]))})}
 fill();
 makeSortable(ul,function(o){if(catQ){draw();return}var m={};cur.cats.forEach(function(c){m[c.name]=c});cur.cats=o.map(function(n){return m[n]});refreshBar()})}
// ---- channels ----------------------------------------------------------
function toast(show,msg,frac){var t=$("toast");t.className=show?"toast":"toast hide";if(msg!=null)$("tmsg").textContent=msg;if(frac!=null)$("tbar").style.width=Math.round(frac*100)+"%"}
function fill(c){c.default=c.default||c.name;c.original=c.original||c.default;c.hidden=!!c.hidden;c.fav=!!c.fav;return c}
function loadAll(){
 if(ch.loading||ch.done)return;ch.loading=true;toast(true,"Loading channels…",0);
 (function more(off){return api("GET","/api/channels?offset="+off+"&limit=1000").then(function(r){
  if(!r.ok){ch.loading=false;toast(true,"Could not load the channels. Check your TV.");return}
  r.j.channels.forEach(function(c){ch.all.push(fill(c));ch.byId[c.id]=c});ch.total=r.j.total;
  toast(true,ch.all.length.toLocaleString()+" of "+ch.total.toLocaleString()+" channels",ch.total?ch.all.length/ch.total:1);
  if(tab==="channels"&&ch.all.length<ch.total)draw();
  if(ch.all.length<ch.total&&r.j.channels.length)return more(off+1000);
  ch.done=true;ch.loading=false;toast(false);if(tab==="channels")draw()})})(0)}
// Same rules as the app: arranged channels first, in order; the rest follow.
function applyOrder(list,order){if(!order.length)return list;var rank={};order.forEach(function(id,i){rank[id]=i});
 var a=[],r=[];list.forEach(function(c){(c.id in rank?a:r).push(c)});a.sort(function(x,y){return rank[x.id]-rank[y.id]});return a.concat(r)}
function arrangeInto(order,arranged){var want={};arranged.forEach(function(i){want[i]=1});var slots=[];order.forEach(function(id,i){if(want[id])slots.push(i)});
 var next=order.slice(),used=0;slots.forEach(function(sl){next[sl]=arranged[used++]});for(;used<arranged.length;used++)next.push(arranged[used]);
 var seen={};return next.filter(function(id){if(seen[id])return false;seen[id]=1;return true})}
function draftOrder(){var o=ch.order.slice();chan.arranged.forEach(function(ids){o=arrangeInto(o,ids)});return o}
function viewItems(){
 var cat=chan.cat,q=chan.q.toLowerCase(),list=ch.all;
 if(cat==="Favorites")list=list.filter(function(c){return c.fav});else if(cat)list=list.filter(function(c){return c.cats.indexOf(cat)>=0});
 var order=draftOrder();
 if(ch.sort==="az"&&!order.length)list=list.slice().sort(function(a,b){return a.default.toLowerCase()<b.default.toLowerCase()?-1:1});
 list=applyOrder(list,order);
 if(q)list=list.filter(function(c){var n=((c.id in chan.names&&chan.names[c.id]!=="")?chan.names[c.id]:c.name).toLowerCase();return n.indexOf(q)>=0||c.default.toLowerCase().indexOf(q)>=0||c.original.toLowerCase().indexOf(q)>=0});
 return list}
function drawChannels(v){
 var sel=h("select",{"aria-label":"List"},[h("option",{value:""},["All channels"]),h("option",{value:"Favorites"},["Favorites"])]);
 cur.cats.forEach(function(c){var o=h("option",{value:c.name},[c.label]);if(c.name===chan.cat)o.selected=true;sel.appendChild(o)});
 if(chan.cat==="Favorites")sel.selectedIndex=1;
 sel.addEventListener("change",function(){chan.cat=sel.value;shown=500;draw()});
 v.appendChild(sel);
 var s=h("input",{type:"search",placeholder:"Search these channels",value:chan.q,style:"margin-top:8px","aria-label":"Search channels"});
 var t;s.addEventListener("input",function(){clearTimeout(t);t=setTimeout(function(){chan.q=s.value.trim();shown=500;draw();var i=document.querySelector("input[type=search]");if(i){i.focus();i.setSelectionRange(i.value.length,i.value.length)}},250)});v.appendChild(s);
 if(!ch.done){v.appendChild(h("p",{class:"hint"},["Still loading your channels from the TV ("+ch.all.length.toLocaleString()+(ch.total?" of "+ch.total.toLocaleString():"")+"). You can keep using the other tabs."]));if(!ch.all.length)return}
 var items=viewItems();
 v.appendChild(h("p",{class:"hint"},[(chan.q?"Clear the search to move channels. You can still rename and hide.":"Drag to reorder. Tap a name to rename it. The eye hides or shows a channel.")+" "+items.length.toLocaleString()+" channel"+(items.length===1?"":"s")+"."]));
 var ul=h("ul");v.appendChild(ul);
 var total=items.length,more=total>shown;if(more)items=items.slice(0,shown);
 items.forEach(function(c,i){
  var hidden=(c.id in chan.hide)?chan.hide[c.id]:c.hidden,name=(c.id in chan.names)?(chan.names[c.id]===""?c.default:chan.names[c.id]):c.name;
  var nm=h("div",{class:"nm",onclick:function(){var r=ask("Name for this channel (empty = back to the usual name)",name);if(r===null)return;
    if(r==="")chan.names[c.id]="";else if(r===c.name)delete chan.names[c.id];else chan.names[c.id]=r;draw()}},[name]);
  if(name!==c.original)nm.appendChild(h("small",{},[c.original]));
  ul.appendChild(h("li",{class:"row"+(hidden?" hid":""),"data-id":c.id},[
   h("div",{class:"grip"+(chan.q?" hide":"")},["≡"]),h("div",{class:"num"},[String(i+1)]),nm,
   h("button",{class:"ic","aria-label":hidden?"Show":"Hide",onclick:function(){chan.hide[c.id]=!hidden;if(chan.hide[c.id]===c.hidden)delete chan.hide[c.id];draw()}},[hidden?"🙈":"👁"])]))});
 if(more)v.appendChild(h("button",{class:"btn",style:"width:100%;margin-top:8px",onclick:function(){shown+=500;draw()}},["Show more ("+(total-shown).toLocaleString()+" left)"]));
 if(!chan.q)makeSortable(ul,function(o){chan.arranged.set(chan.cat,o);draw()})}
// ---- save --------------------------------------------------------------
function buildDraft(){
 var d={},changed=false;
 if(JSON.stringify(cur.playlists)!==JSON.stringify(orig.playlists)){d.playlists={order:cur.playlists}}
 var catChanged=cur.cats.some(function(c,i){var o=orig.catMap[c.name];return !orig.cats[i]||orig.cats[i].name!==c.name||o.label!==c.label||o.hidden!==c.hidden});
 if(catChanged){var names={};cur.cats.forEach(function(c){if(c.label!==c.def)names[c.name]=c.label});
  d.categories={order:cur.cats.map(function(c){return c.name}),hidden:cur.cats.filter(function(c){return c.hidden}).map(function(c){return c.name}),names:names}}
 var hide=[],unhide=[],rename={};
 Object.keys(chan.hide).forEach(function(id){(chan.hide[id]?hide:unhide).push(id)});
 Object.keys(chan.names).forEach(function(id){rename[id]=chan.names[id]});
 var arrange=Array.from(chan.arranged.values());
 if(hide.length||unhide.length||Object.keys(rename).length||arrange.length){d.channels={hide:hide,unhide:unhide,rename:rename,arrange:arrange};if(arrange.length)d.sort="custom"}
 return d}
function resetDraft(){chan.hide={};chan.names={};chan.arranged=new Map()}
// keep=true: the channels already loaded stay; only the small overview is fetched.
function reload(keep){return api("GET","/api/overview").then(function(r){if(!r.ok){endSession();return}
 ov=r.j;rev=ov.revision;orig={playlists:ov.playlists.map(function(p){return p.id}),cats:ov.categories.map(function(c){return{name:c.name,label:c.label,def:c.default,hidden:c.hidden}}),catMap:{}};
 orig.cats.forEach(function(c){orig.catMap[c.name]=c});cur={playlists:orig.playlists.slice(),cats:clone(orig.cats)};
 ch.order=(ov.order||[]).slice();ch.sort=ov.sort;resetDraft();
 if(!keep){ch.all=[];ch.byId={};ch.total=0;ch.done=false;ch.loading=false}
 draw();loadAll()})}
// What Save changed, applied to the copy we already hold (no reload of channels).
function applyLocally(){
 Object.keys(chan.hide).forEach(function(id){var c=ch.byId[id];if(c)c.hidden=chan.hide[id]});
 Object.keys(chan.names).forEach(function(id){var c=ch.byId[id];if(c)c.name=chan.names[id]===""?c.default:chan.names[id]});
 ch.order=draftOrder();if(chan.arranged.size)ch.sort="custom"}
$("save").onclick=function(){
 if(ended)return;$("save").disabled=true;$("status").textContent="Saving…";
 api("POST","/api/save",{base:rev,draft:buildDraft()}).then(function(r){
  if(r.status===409&&r.j.error==="changed"){banner("warn","Your TV's settings changed since this page opened. Press Reload to continue (unsaved edits will be lost).");
   var b=h("button",{class:"btn",style:"margin-left:10px",onclick:function(){banner("hide","");$("banner").className="banner hide";reload(false)}},["Reload"]);$("banner").appendChild(b);refreshBar();return}
  if(r.status===409){endSession("Another phone took over. Scan the code again to edit from this one.");return}
  if(!r.ok){banner("bad","That did not save. Check your TV and try again.");refreshBar();return}
  banner("hide","");$("banner").className="banner hide";applyLocally();saved=true;return reload(true)
 }).catch(function(){endSession()})};
$("discard").onclick=function(){if(ended)return;if(confirm("Throw away your unsaved changes?"))reload(true)};
// Leaving with unsaved edits asks first.
addEventListener("beforeunload",function(e){if(!ended&&changes()){e.preventDefault();e.returnValue=""}});
// Heartbeat: if the TV stops answering, say so but keep what is on screen.
setInterval(function(){if(ended)return;api("GET","/api/ping").then(function(r){
 if(r.status===409)endSession("Another phone took over. Scan the code again to edit from this one.");else if(r.status===410)endSession()}).catch(function(){endSession()})},3000);
// Start.
api("POST","/api/hello").then(function(r){if(!r.ok){endSession();return}S=r.j.session;return reload(false)}).catch(function(){endSession()});
</script></body></html>''';
