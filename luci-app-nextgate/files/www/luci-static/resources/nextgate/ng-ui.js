'use strict';'require baseclass';'require ui';var T={card:'background:#fff;border:1px solid #e5e7eb;border-radius:8px;padding:16px',cardGap:'margin-bottom:14px',title:'font-size:105%;font-weight:600;margin:0 0 10px 0',muted:'color:#6b7280;font-size:88%',hint:'color:#9ca3af;font-size:82%',row:'display:flex;justify-content:space-between;align-items:center',grid:'display:grid;grid-template-columns:repeat(auto-fit,minmax(180px,1fr));gap:12px',btnRow:'display:flex;gap:8px;flex-wrap:wrap;margin-top:12px',okColor:'#10b981',warnColor:'#f59e0b',errColor:'#ef4444',infoColor:'#3b82f6'};function loading(text){return E('div',{'style':'padding:40px;text-align:center;color:#9ca3af'},[E('div',{'style':'display:inline-block;width:28px;height:28px;'+'border:3px solid #e5e7eb;border-top-color:#3b82f6;'+'border-radius:50%;animation:ngspin 0.8s linear infinite'}),E('style',{},'@keyframes ngspin{to{transform:rotate(360deg)}}'),E('div',{'style':'margin-top:12px;font-size:90%'},text||_('加载中…'))]);}
function errorBox(msg,retryFn){var children=[E('div',{'style':'font-weight:600;color:'+T.errColor},_('加载失败')),E('div',{'style':'margin-top:6px;color:#374151;font-size:90%'},msg||_('未知错误'))];if(retryFn){children.push(E('div',{'style':'margin-top:12px'},E('button',{'class':'btn cbi-button cbi-button-action','click':function(ev){ev.preventDefault();retryFn();}},_('重试'))));}
return E('div',{'style':'padding:16px;background:#fef2f2;border:1px solid #fecaca;'+'border-radius:8px'},children);}
function card(title,body,actions){var children=[];if(title){children.push(E('div',{'style':T.row},[E('div',{'style':T.title},title),actions?E('div',{},actions):'']));}
else if(actions){children.push(E('div',{'style':'text-align:right;margin-bottom:8px'},actions));}
if(Array.isArray(body))
children=children.concat(body);else if(body!==undefined&&body!==null)
children.push(body);return E('div',{'style':T.card+';'+T.cardGap},children);}
function advanced(title,body,open){return E('details',{'style':'margin-top:12px','open':open?'open':null},[E('summary',{'style':'cursor:pointer;font-weight:600;padding:8px 0;color:#374151'},title),E('div',{'style':'padding:6px 0 2px'},body)]);}
function statCard(title,value,hint){return E('div',{'style':T.card+';flex:1 1 28%;min-width:220px;margin:6px'},[E('div',{'style':T.muted},title),E('div',{'style':'font-size:26px;font-weight:600;margin:6px 0;color:#111827'},value),hint?E('div',{'style':T.hint},hint):'']);}
function tile(title,desc,child){var body=Array.isArray(child)?child:(child!==undefined&&child!==null&&child!==''?[child]:[]);return E('div',{'style':T.card+';flex:1 1 30%;min-width:230px;margin:6px'},[E('div',{'style':'font-weight:600;font-size:15px'},title)].concat(desc?[E('div',{'style':T.muted+';margin:6px 0 10px'},desc)]:[],body));}
function statusBadge(stateName){var M={ACTIVE:['ok','正常'],DEGRADED:['warn','降级'],PROBING:['info','探测中'],DEAD:['err','故障']};var m=M[stateName]||['off',stateName||'未知'];return badge(m[0],m[1]);}
function emptyState(icon,title,desc,action){return E('div',{'style':'padding:32px 16px;text-align:center'},[E('div',{'style':'font-size:220%;opacity:0.4'},icon||'📭'),E('div',{'style':'margin-top:10px;font-weight:600;color:#374151'},title||_('暂无数据')),desc?E('div',{'style':'margin-top:6px;'+T.muted},desc):'',action?E('div',{'style':'margin-top:14px'},action):'']);}
function badge(level,text){var colors={ok:T.okColor,warn:T.warnColor,err:T.errColor,info:T.infoColor,off:'#9ca3af'};return E('span',{'style':'display:inline-block;padding:2px 8px;border-radius:10px;'+'font-size:82%;color:#fff;background:'+
(colors[level]||colors.off)},text);}
function kv(k,v){return E('div',{'style':'display:flex;padding:6px 0;border-bottom:1px solid #f3f4f6'},[E('div',{'style':'width:120px;flex-shrink:0;'+T.muted},k),E('div',{'style':'flex:1'},v)]);}
function field(label,control,hint){return E('div',{'style':'margin-bottom:14px'},[E('div',{'style':'font-weight:600;font-size:92%;margin-bottom:6px'},label),control,hint?E('div',{'style':'margin-top:4px;'+T.hint},hint):'']);}
function confirmDanger(title,consequence,onConfirm){return ui.showModal(title,[E('p',{},consequence),E('div',{'class':'right','style':'margin-top:16px'},[E('button',{'class':'btn','click':ui.hideModal},_('取消')),' ',E('button',{'class':'btn cbi-button cbi-button-negative','click':function(){ui.hideModal();onConfirm();}},_('确认'))])]);}
function safeCall(promise){return promise.catch(function(e){if(window.console)
console.warn('[ng-ui] RPC failed:',e&&e.message);return null;});}
function kpi(title,value,hint,opts){opts=opts||{};var head=[E('span',{'style':T.muted},title)];if(opts.tag)
head.push(badge(opts.tag[0],opts.tag[1]));var body=[E('div',{'style':T.row},head),E('div',{'style':'font-size:17px;font-weight:600;margin:8px 0 0;'+'color:#111827;line-height:1.35'},value)];if(hint)
body.push(E('div',{'style':T.hint+';margin-top:6px'},hint));if(opts.action)
body.push(E('div',{'style':'margin-top:10px'},opts.action));return E('div',{'style':T.card+';flex:1 1 22%;min-width:230px;margin:6px'},body);}
function banner(level,title,body,actions){var C={warn:['#fffaeb','#fedf89','#93370d'],info:['#eff8ff','#b2ddff','#175cd3'],err:['#fef3f2','#fecdca','#b42318'],ok:['#ecfdf3','#abefc6','#027a48']};var c=C[level]||C.info;var kids=[];if(title)
kids.push(E('div',{'style':'font-weight:600'},title));if(body)
kids.push(E('div',{'style':'margin-top:'+(title?'4px':'0')},body));if(actions&&actions.length)
kids.push(E('div',{'style':'margin-top:8px;display:flex;gap:8px;flex-wrap:wrap'},actions));return E('div',{'style':'background:'+c[0]+';border:1px solid '+c[1]+';color:'+c[2]+';border-radius:8px;padding:11px 14px;margin-bottom:10px;font-size:92%'},kids);}
function barRow(label,pct,valueText,color){pct=Math.max(0,Math.min(100,Number(pct)||0));return E('div',{'style':'margin-bottom:11px'},[E('div',{'style':T.row},[E('span',{},label),E('span',{'style':T.hint},valueText!=null?valueText:pct+'%')]),E('div',{'style':'height:7px;border-radius:99px;background:#eaecf0;overflow:hidden;margin-top:5px'},E('i',{'style':'display:block;height:100%;border-radius:99px;width:'+pct+'%;'+'background:'+(color||T.infoColor)}))]);}
function shell(active,title,subtitle,content){ensureCss();var NAV=[['home','概览','admin/network/nextgate/home'],['setup','设置','admin/network/nextgate/wizard'],['wan','线路','admin/network/nextgate/network'],['policy','分流','admin/network/nextgate/policy'],['control','管控','admin/network/nextgate/app_control'],['qos','带宽','admin/network/nextgate/qos'],['insight','识别','admin/network/nextgate/insight']];return E('div',{'class':'ng-shell ng-page'},[E('div',{'class':'ng-shell-head'},[E('div',{'class':'ng-shell-title'},[title]),subtitle?E('div',{'class':'ng-shell-sub'},[subtitle]):'']),E('nav',{'class':'ng-nav'},NAV.map(function(item){return E('a',{'class':'ng-nav-item'+(item[0]===active?' is-active':''),'href':L.url(item[2])},[item[1]]);})),E('div',{'class':'ng-shell-body'},content)]);}
function ensureCss(){if(document.getElementById('ng-css'))
return;var href=(typeof L!=='undefined'&&L.resource)?L.resource('nextgate/ng.css'):'/luci-static/resources/nextgate/ng.css';document.head.appendChild(E('link',{'id':'ng-css','rel':'stylesheet','type':'text/css','href':href}));}
function classifyFlow(f){if(f.app_id)
return{label:null,hint:''};if(isPrivateIP(f.daddr))
return{label:'内网',hint:'局域网内通信（互访/管理界面），没有互联网域名'};var up=Number(f.up_pkts)||0,down=Number(f.down_pkts)||0;if(up+down<=1&&down===0)
return{label:'探测',hint:'单包无回包：对端未响应（打洞/NAT 探测/被墙）'};if(Number(f.proto)===17&&!isPrivateIP(f.daddr))
return{label:'私有协议',hint:'UDP 私有协议（P2P/游戏/语音），协议本身无域名'};if(up+down<=4)
return{label:'短连接',hint:'≤4 个包就结束，来不及完成握手/取到域名'};return{label:'未识别',hint:'有实质性流量但未匹配到应用 —— 这类才值得补库'};}
function isPrivateIP(ip){if(!ip)
return false;var p=String(ip).split('.');if(p.length===4){var a=parseInt(p[0],10),b=parseInt(p[1],10);if(isNaN(a)||isNaN(b))
return false;return a===10||a===127||(a===172&&b>=16&&b<=31)||(a===192&&b===168)||(a===169&&b===254);}
var s6=String(ip).toLowerCase();return s6==='::1'||s6.indexOf('fc')===0||s6.indexOf('fd')===0||s6.indexOf('fe80')===0;}
function freshness(ts,ttlSec){var ttl=(typeof ttlSec==='number'&&ttlSec>0)?ttlSec:60;var t0=(typeof ts==='number'&&ts>0)?ts:Date.now();function ageText(){var age=Math.max(0,Math.round((Date.now()-t0)/1000));var txt;if(age<60)txt=age+' 秒前';else if(age<3600)txt=Math.floor(age/60)+' 分前';else txt=Math.floor(age/3600)+' 小时前';return{age:age,txt:txt};}
var el=E('span',{'class':'ng-freshness','style':'font-size:12px;color:#9ca3af'},'');function paint(){var a=ageText();var stale=a.age>ttl;el.textContent='数据更新于 '+a.txt+(stale?' · 可能已过期':'');el.style.color=stale?T.warnColor:'#9ca3af';}
paint();try{setInterval(paint,5000);}catch(e){}
return el;}
return baseclass.extend({theme:T,loading:loading,errorBox:errorBox,card:card,emptyState:emptyState,badge:badge,advanced:advanced,statCard:statCard,tile:tile,statusBadge:statusBadge,kv:kv,field:field,ensureCss:ensureCss,shell:shell,kpi:kpi,banner:banner,barRow:barRow,confirmDanger:confirmDanger,safeCall:safeCall,isPrivateIP:isPrivateIP,freshness:freshness,classifyFlow:classifyFlow});