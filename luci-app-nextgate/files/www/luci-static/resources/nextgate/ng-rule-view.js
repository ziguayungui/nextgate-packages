'use strict';'require baseclass';function ruleSearchText(r,labels)
{var L=labels||{};var groupTxt=(r.group==='all')?'全部组':(r.group===''||r.group===undefined||r.group===null)?'全部组':('组 '+r.group);return[r.app||'',groupTxt,String(r.group===undefined||r.group===null?'':r.group),L[r.action]||r.action||'',r.schedule||'',(r.enabled==='1'?'已启用':'已停用')].join(' ').toLowerCase();}
function filterRules(list,q,labels)
{var needle=(q||'').trim().toLowerCase();var src=list||[];if(!needle)
return src;return src.filter(function(r){return ruleSearchText(r,labels).indexOf(needle)>=0;});}
function paginate(list,page,pageSize)
{var src=list||[];var size=(pageSize>0)?pageSize:10;var pages=Math.max(1,Math.ceil(src.length/size));var p=(typeof page==='number'&&isFinite(page))?Math.floor(page):0;if(p<0)p=0;if(p>pages-1)p=pages-1;var from=p*size;var to=Math.min(src.length,from+size);return{page:p,pages:pages,from:from,to:to,visible:src.slice(from,to)};}
function countSelected(sel)
{var n=0;var keys=Object.keys(sel||{});for(var i=0;i<keys.length;i++)
if(sel[keys[i]])n++;return n;}
function allSelected(pageSids,sel)
{var ids=pageSids||[];if(!ids.length)
return false;for(var i=0;i<ids.length;i++)
if(!sel||!sel[ids[i]])return false;return true;}
function togglePage(sel,pageSids,on)
{var out={};var keys=Object.keys(sel||{});for(var i=0;i<keys.length;i++)
out[keys[i]]=sel[keys[i]];var ids=pageSids||[];for(var j=0;j<ids.length;j++)
out[ids[j]]=!!on;return out;}
function pruneSelection(sel,aliveSids)
{var alive={};var out={};var i;for(i=0;i<(aliveSids||[]).length;i++)
alive[aliveSids[i]]=true;var keys=Object.keys(sel||{});for(i=0;i<keys.length;i++)
if(alive[keys[i]]&&sel[keys[i]])
out[keys[i]]=true;return out;}
function selectedSids(sel,aliveSids)
{var out=[];for(var i=0;i<(aliveSids||[]).length;i++)
if(sel&&sel[aliveSids[i]])out.push(aliveSids[i]);return out;}
var API={ruleSearchText:ruleSearchText,filterRules:filterRules,paginate:paginate,countSelected:countSelected,allSelected:allSelected,togglePage:togglePage,pruneSelection:pruneSelection,selectedSids:selectedSids};if(typeof module==='object'&&module.exports)
module.exports=API;if(typeof baseclass!=='undefined'&&baseclass&&baseclass.extend)
return baseclass.extend(API);return API;