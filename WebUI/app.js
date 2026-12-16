'use strict';
const $ = id => document.getElementById(id);
const paths = {
  search:'M20 20l-5-5 M17 10.5a6.5 6.5 0 1 1-13 0 6.5 6.5 0 1 1 13 0',
  settings:'M4 7h6m5 0h5M4 17h10m5 0h1M15 7a2.5 2.5 0 1 1-5 0 2.5 2.5 0 1 1 5 0 M19 17a2.5 2.5 0 1 1-5 0 2.5 2.5 0 1 1 5 0',
  down:'M12 3v17m-7-7 7 7 7-7', up:'M12 21V4m-7 7 7-7 7 7',
  sort:'M8 20V4L4 8m12-4v16l4-4', filter:'M3 5h18M6 12h12M9 19h6',
  grid:'M3 3h7v7H3zM14 3h7v7h-7zM3 14h7v7H3zM14 14h7v7h-7z',
  list:'M3 5h1m4 0h13M3 12h1m4 0h13M3 19h1m4 0h13',
  plus:'M12 4v16M4 12h16',close:'M6 6l12 12M6 18 18 6',
  pause:'M8 5v14M16 5v14',resume:'M6 4v16l13-8Z',
  stack:'M2 7l10-5 10 5-10 5ZM2 12l10 5 10-5M2 17l10 5 10-5',
  torrent:'M21 12a9 9 0 1 1-18 0 9 9 0 1 1 18 0M3 12h18M12 3c-5 5-5 13 0 18 5-5 5-13 0-18',
  usenet:'M6 19a5 5 0 0 1-.4-10A7 7 0 0 1 19 10a4.6 4.6 0 0 1-1 9Z',
  tv:'M3 4h18v14H3zM8 21h8',movie:'M3 4h18v16H3ZM7 4v16M17 4v16M3 9h4m10 0h4M3 15h4m10 0h4',
  other:'M5 2h9l5 5v15H5zM14 2v6h5',tray:'M3 14l3-9h12l3 9v6H3ZM3 14h5l2 3h4l2-3h5',
  chevron:'M9 5l7 7-7 7'
};
const icon = name => '<svg class="symbol glyph-'+name+'" aria-hidden="true" viewBox="0 0 24 24"><path d="'+paths[name]+'"/></svg>';
document.querySelectorAll('[data-icon]').forEach(el=>el.innerHTML=icon(el.dataset.icon));
const escape = s => String(s ?? '').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const storage = {
  get(k) { try { return localStorage.getItem('st.'+k) } catch {} },
  set(k,v) { try { if(v) localStorage.setItem('st.'+k,v); else localStorage.removeItem('st.'+k) } catch {} }
};
let key = location.hash.slice(1) || storage.get('key') || '';
if (location.hash) history.replaceState(null,'',location.pathname);
let revision=0;
let state, timer, loading=false, busy=false, current, question, toastTimer, previous='';
const filter={tab:'All',kind:'',source:'',search:'',sort:storage.get('sort') || 'activity'};
let view=storage.get('view')==='list'?'list':'grid';
const reduced = () => matchMedia('(prefers-reduced-motion: reduce)').matches || $('reduce').checked;
const ease='cubic-bezier(.16,1,.3,1)';
for (const [id,cls] of [['reduce','reduced'],['compact','compact']]) {
  const box=$(id);
  box.checked=storage.get(id)==='yes';
  const apply=()=>document.documentElement.classList.toggle(cls,box.checked);
  box.onchange=()=>{storage.set(id,box.checked?'yes':'');apply()};
  apply();
}
function toast(message) {
  const el=$('toast');
  el.textContent=message;
  if(el.showPopover) el.showPopover(); else el.style.display='block';
  clearTimeout(toastTimer);
  toastTimer=setTimeout(()=>{if(el.hidePopover) el.hidePopover();else el.style.display='none'},3900);
}
function openDialog(id){
  const el=$(id);
  if(!el.open) el.showModal();
}
document.querySelectorAll('dialog').forEach(el=>{
  el.onclick=e=>{
    if(e.target.closest('.close')) el.close();
    if(e.target!==el) return;
    const box=el.getBoundingClientRect();
    if(e.clientX<box.left||e.clientX>box.right||e.clientY<box.top||e.clientY>box.bottom) el.close();
  };
});
function particles(target,px,py) {
  if(reduced()) return;
  for(let i=0;i<12;i++){
    const dot=document.createElement('span');
    dot.className='spark';
    dot.style.left=px+Math.random()*24-12+'px';
    dot.style.top=py+Math.random()*12+'px';
    dot.style.animationDelay=(i*28)+'ms';
    dot.style.setProperty('--dx',20+Math.random()*115+'px');
    dot.style.setProperty('--dy',-15-Math.random()*75+'px');
    dot.onanimationend=dot.onanimationcancel=()=>dot.remove();
    target.append(dot);
  }
}
function glimmer(){
  const chart=$('history');
  if(chart.offsetWidth) particles($('bursts'),chart.offsetLeft+chart.offsetWidth-100,chart.offsetTop+chart.offsetHeight/2);
}
function transition(fn) {
  if(reduced()) {fn();return}
  const old=new Map([...cards].map(([id,el])=>[id,el.getBoundingClientRect()]));
  fn();
  const visible=[...cards].map(([id,el])=>[el,old.get(id),el.getBoundingClientRect()]);
  let index=0;
  for(const [el,from,to] of visible){
    if(to.top>innerHeight||to.bottom<0) continue;
    const start=from?{transform:'translate('+(from.left-to.left)+'px,'+(from.top-to.top)+'px)'}:{opacity:0,transform:'translateY(14px) scale(.97)'};
    if(from && Math.abs(from.top-to.top)+Math.abs(from.left-to.left)<1) continue;
    el.animate([start,{opacity:1,transform:'none'}],{duration:340,delay:Math.min(80,index++*16),easing:ease,fill:'backwards'});
  }
}
function bytes(n) {
  if(!Number.isFinite(n)||n<0) return '–';
  const units=['B','KB','MB','GB','TB','PB'];
  const power=Math.min(5,Math.max(0,Math.floor(Math.log10(n||1)/3)));
  return Number((n/1000**power).toFixed(power>0?1:0))+' '+units[power];
}
function duration(r) {
  if(r.status===6 || r.paused) return '';
  if(r.timeLeft && r.timeLeft!=='0:00:00') return r.timeLeft;
  const n=r.eta;
  if(!(n>0)) return '';
  return n>=3600?Math.floor(n/3600)+'h '+Math.floor(n/60%60)+'m':n>=60?Math.floor(n/60)+'m':n+'s';
}
const pct = p => (p>=1?100:Math.floor(p*100))+'%';
function activity(r) {
  return r.error?'Errors':(['Paused','Queued','Checking','Queued','Downloading','Queued','Seeding'][r.status]||'Queued');
}
const order=['Errors','Downloading','Checking','Queued','Seeding','Paused'];
const tabs=['All','Downloading','Seeding','Queued','Paused','Errors'];
const kindNames={movie:'Movies',tv:'TV shows',other:'Other'};
function group(rows){
  const byID=new Map();
  for(const r of rows){
    const id=r.series||r.id;
    if(!byID.has(id)) byID.set(id,[]);
    byID.get(id).push(r);
  }
  const result=[];
  for(const [id,items] of byID){
    const first=items.reduce((a,b)=>order.indexOf(activity(a))<=order.indexOf(activity(b))?a:b);
    const sum=k=>items.reduce((v,r)=>v+r[k],0);
    const size=sum('size'), down=sum('down'),up=sum('up');
    const progress=size?items.reduce((v,r)=>v+r.size*r.progress,0)/size:sum('progress')/items.length;
    const stateName=first.error?'Needs attention':first.state;
    const speed=down||up;
    const subtitle=[items.length>1?items.length+' transfers':first.label || first.year || (size?bytes(size):''),view==='list'&&innerWidth>720?(size?bytes(size):''):speed?bytes(speed)+'/s':duration(first)|| (size?bytes(size):'')];
    result.push({...first,groupID:id,items,progress,size,down,up,stateName,poster:items.find(r=>r.poster)?.poster,
      subtitle:[...new Set(subtitle.filter(Boolean))].join(' · '),added:Math.max(...items.map(r=>r.added))});
  }
  const compare=(a,b)=>{
    switch(filter.sort){
      case 'newest':return b.added-a.added;
      case 'name':return a.title.localeCompare(b.title,undefined,{numeric:true});
      case 'size':return b.size-a.size;
      case 'speed':return (b.up+b.down)-(a.up+a.down);
      case 'progress':return b.progress-a.progress;
      default:return order.indexOf(activity(a))-order.indexOf(activity(b))||b.priority-a.priority;
    }
  };
  return result.sort(compare);
}
const cards=new Map(), groups=new Map(), posters=new Map();
const observer=new IntersectionObserver(entries=>{
  for(const {target,isIntersecting} of entries) if(isIntersecting){
    observer.unobserve(target);
    loadPoster(target);
  }
},{rootMargin:'220px'});
async function loadPoster(el){
  const id=el.dataset.poster;
  let task=posters.get(id);
  if(!task){
    task=fetch('api/poster/'+encodeURIComponent(id), {headers:{Authorization:'Bearer '+key}})
      .then(r=>r.ok?r.blob():null).then(blob=>blob?URL.createObjectURL(blob):null).catch(()=>null);
    posters.set(id,task);
  }
  const src=await task;
  if(!src && posters.get(id)===task) {
    setTimeout(()=>{
      if(posters.get(id)!==task)return;
      posters.delete(id);
      for(const element of document.querySelectorAll('[data-poster]')){
        if(element.dataset.poster===id)observer.observe(element);
      }
    },300000);
  }
  if(!src||!el.isConnected||el.dataset.poster!==id) return;
  const img=new Image();
  img.alt='';
  img.onload=()=>{
    if(!reduced()) img.animate([{opacity:0},{opacity:1}],{duration:260,easing:ease});
  };
  img.src=src;
  el.querySelector('img')?.remove();
  el.append(img);
}
function prunePosters(rows){
  const keep=new Set(rows.map(r=>r.poster));
  for(const [id,task] of posters) if(!keep.has(id)){
    posters.delete(id);
    task.then(url=>{if(url) URL.revokeObjectURL(url)});
  }
}
function watch(root) {
  root.querySelectorAll('[data-poster]').forEach(el=>observer.observe(el));
}
function source(r){return r.usenet?'usenet':'torrent'}
function cover(g) {
  const suffix=g.name.split('.').pop();
  const format=g.kind==='other'&&/^[a-z0-9]{2,5}$/i.test(suffix)?suffix+' file':({tv:'TV show',movie:'Movie',other:'File'})[g.kind];
  return '<span class="cover '+escape(g.kind)+'" '+(g.poster?'data-poster="'+escape(g.poster)+'"':'')+'>'+
    '<span class="fallback">'+icon(g.kind)+'<small>'+escape(format)+'</small><span>'+escape(g.title)+'</span></span>'+
    (g.items.length>1?'<span class="stack">'+icon('stack')+g.items.length+'</span>':'')+
    '<span class="coverStatus"><span></span><span></span></span><span class="progress"></span></span>';
}
function rowFor(g){
  let el=cards.get(g.groupID);
  if(!el){
    el=document.createElement('article');
    cards.set(g.groupID,el);
    el.dataset.group=g.groupID;
  }
  const sources=[...new Set(g.items.map(source))];
  const signature=JSON.stringify([g.title,g.poster,g.kind,sources,g.items.length]);
  if(el.signature!==signature){
    el.signature=signature;
    unwatch(el);
    el.innerHTML='<button class="open">'+cover(g)+'<span class="caption"><span class="line"><span class="title">'+escape(g.title)+'</span>'+
      sources.map(s=>'<span title="'+s+'">'+icon(s)+'</span>').join('')+'</span><span class="subtitle"></span></span>'+
      '<span class="details"><span><span class="state"></span><span class="progress"></span></span><span class="speed"></span><span class="eta"></span></span></button>'+
      '<button class="control"></button>';
    watch(el);
  }
  const status=activity(g);
  el.className='row '+(g.error?'error':status==='Seeding'?'seed':status==='Downloading'?'active':'wait');
  el.style.setProperty('--progress',Math.max(0,Math.min(1,g.progress)));
  const value=(selector,v)=>{const node=el.querySelector(selector);if(node.textContent!==v)node.textContent=v};
  value('.coverStatus span:first-child',g.stateName);
  value('.coverStatus span:last-child',pct(g.progress));
  value('.subtitle',g.subtitle);
  value('.state',g.stateName+' · '+pct(g.progress));
  value('.speed',g.down||g.up?bytes(g.down||g.up)+'/s':'–');
  value('.eta',duration(g)||bytes(g.size));
  el.querySelector('.open').setAttribute('aria-label',[g.title,g.subtitle,sources.join(' and '),g.stateName,pct(g.progress)].join(', '));
  const button=el.querySelector('.control');
  const op=g.items.length>1?'chevron':g.paused?'resume':'pause';
  if(button.dataset.op!==op){
    button.innerHTML=icon(op);
    button.dataset.op=op;
    button.title=(op==='chevron'?'Show episodes':op==='resume'?'Resume':'Pause')+' · '+g.title;
    button.setAttribute('aria-label',button.title);
  }
  button.disabled=op!=='chevron' && blocked(g);
  return el;
}
function unwatch(el){ el.querySelectorAll('[data-poster]').forEach(c=>observer.unobserve(c)) }
function blocked(r){return busy || (r.usenet? state.sabOffline||state.queuePaused:!state.online)}
function rail(){
  const active=$('tabs').querySelector('[aria-pressed=true]');
  if(!active)return;
  $('rail').style.width=active.offsetWidth+'px';
  $('rail').style.transform='translateX('+active.offsetLeft+'px)';
}
$('tabs').innerHTML=tabs.map(name=>'<button data-tab="'+name+'">'+name+' <small></small></button>').join('')+'<span id="rail"></span>';
window.addEventListener('resize',rail);
function render(){
  if(!state) return;
  const queue=$('queue');
  queue.className=view==='grid'?'gallery':'list';
  for(const id of ['grid','list']) $(id).setAttribute('aria-pressed',view===id);
  const rows=state.rows.filter(r=>(!filter.source||filter.source.toLowerCase()===source(r))&&(!filter.kind||filter.kind===r.kind)&&
    (!filter.search||[r.title,r.name,r.label,r.episode,source(r)].join(' ').toLowerCase().includes(filter.search)));
  const matches=(r,t)=>t==='All'||activity(r)===t||(t==='Queued'&&activity(r)==='Checking');
  for(const b of $('tabs').querySelectorAll('button')){
    const tab=b.dataset.tab;
    const n=rows.filter(r=>matches(r,tab)).length;
    b.setAttribute('aria-pressed',tab===filter.tab);
    b.hidden=tab==='Errors'&&!n&&filter.tab!==tab;
    b.querySelector('small').textContent=n;
  }
  rail();
  const filtered=rows.filter(r=>matches(r,filter.tab)), sorted=group(filtered);
  $('count').textContent=filtered.length;
  groups.clear();
  for(const g of sorted) groups.set(g.groupID,g);
  for(const [id,el] of cards) if(!groups.has(id)){
    unwatch(el);el.remove();cards.delete(id);
  }
  sorted.forEach((g,i)=>{
    const el=rowFor(g);
    if(queue.children[i]!==el) queue.insertBefore(el,queue.children[i]||null);
  });
  const label=[filter.source,kindNames[filter.kind]].filter(Boolean).join(' · ');
  $('filters').classList.toggle('active',!!label);
  $('selection').hidden=!label;
  $('selection').querySelector('span').textContent=label;
  $('empty').hidden=!!sorted.length;
  const all=!state.rows.length;
  $('empty').querySelector('h2').textContent=all?'Your queue is empty':'No matching transfers';
  $('empty').querySelector('p').textContent=all?'Drop a file here or paste a magnet link to start a download.':'Try another search or clear the filters.';
  $('empty').querySelector('button').textContent=all?'Add transfer':'Clear filters';
  $('empty').querySelector('button').onclick=()=>all?showAdd():reset();
  if($('detail').open) showGroup(current);
}
function redraw(fn){transition(()=>{fn();render()})}
function reset(){
  redraw(()=>{Object.assign(filter,{tab:'All',source:'',kind:'',search:''});$('search').value=''});
}
$('clear').onclick=reset;
$('search').oninput=e=>{filter.search=e.target.value.trim().toLowerCase();render()};
$('tabs').onclick=e=>{
  const b=e.target.closest('button');
  if(b){redraw(()=>filter.tab=b.dataset.tab);b.scrollIntoView({block:'nearest',inline:'nearest'})}
};
for(const id of ['grid','list']) $(id).onclick=()=>redraw(()=>{view=id;storage.set('view',id)});
function setOrder(){
  filter.sort=$('sort').value;
  $('order').textContent=$('sort').selectedOptions[0].textContent;
  storage.set('sort',filter.sort);
}
$('sort').value=filter.sort;
if(!$('sort').value) $('sort').value='activity';
setOrder();
$('sort').onchange=()=>redraw(setOrder);
$('filters').onclick=()=>{
  for(const name of ['source','kind']) $('filterForm').elements[name].value=filter[name];
  openDialog('filterPanel');
};
$('filterForm').onsubmit=e=>{
  e.preventDefault();
  redraw(()=>Object.assign(filter,Object.fromEntries(new FormData(e.target))));
  $('filterPanel').close();
};
$('options').onclick=()=>openDialog('settings');
document.onkeydown=e=>{
  if(document.querySelector('dialog[open]')||!state||e.metaKey||e.ctrlKey||e.altKey||e.target.tagName==='INPUT')return;
  if(e.key==='/'){e.preventDefault();$('search').focus()}
};

function inspectSample(index){
  const history=state.history.slice(-30);
  const i=Math.min(history.length-1,Math.max(0,index-(30-history.length)));
  const entry=history[i];
  if(!entry)return;
  const text='↓ '+bytes(entry[0])+'/s   ↑ '+bytes(entry[1])+'/s';
  $('history').style.setProperty('--x',(i+30-history.length)*100/29+'%');
  $('scrub').setAttribute('aria-valuetext',text);
  $('sample').textContent=text;
  $('sample').hidden=$('cursor').hidden=false;
}
function hideSample(){
  $('sample').hidden=$('cursor').hidden=true;
  $('scrub').value=29;
  $('scrub').removeAttribute('aria-valuetext');
}
$('scrub').oninput=e=>inspectSample(+e.target.value);
$('scrub').onpointermove=e=>{
  const input=e.currentTarget;
  input.value=Math.round(29*e.offsetX/input.clientWidth);
  inspectSample(+input.value);
};
$('scrub').onpointerleave=$('scrub').onblur=hideSample;
$('scrub').onfocus=e=>inspectSample(+e.target.value);
function chart(history){
  const values=history.slice(-30);
  const last=values.at(-1)||[0,0];
  for(const [i,id] of ['down','up'].entries()){
    const [amount,unit]=bytes(last[i]).split(' ');
    if($(id).dataset.amount!==String(last[i])){
      $(id).dataset.amount=last[i];
      $(id).innerHTML=amount+' <small>'+unit+'/s</small>';
      if(!reduced()) $(id).animate([{opacity:.68,transform:'translateY(2px)'},{opacity:1,transform:'none'}],{duration:250,easing:ease});
    }
  }
  const scale=Math.max(...values.flat(),1);
  while(values.length<30) values.unshift([0,0]);
  for(const [i,id] of ['in','out'].entries()){
    const y=n=>62-values[n][i]*58/scale;
    const step=330/29;
    let d='M0 '+y(0);
    for(let k=1;k<30;k++) {
      const x=(k-.5)*step;
      d+=' C'+x+' '+y(k-1)+' '+x+' '+y(k)+' '+k*step+' '+y(k);
    }
    $(i?'outgoing':'incoming').style.setProperty('--y',y(29)/64*100+'%');
    const old=$(id).getAttribute('d');
    $(id).setAttribute('d',d);
    const tail=' L330 64 H0Z';
    if(!i)$('area').setAttribute('d',d+tail);
    if(old&&old!==d&&!reduced()&&CSS.supports('d','path("M0 0")')){
      if(!i) $('area').animate([{d:'path("'+old+tail+'")'},{d:'path("'+d+tail+'")'}],{duration:650,easing:ease});
      $(id).animate([{d:'path("'+old+'")'},{d:'path("'+d+'")'}],{duration:650,easing:ease});
    }
  }
}
function update(snapshot){
  const first=!state;
  const finished=new Set(snapshot.rows.filter(t=>t.progress===1).map(t=>t.id));
  const completed=state?.rows.some(r=>r.progress<1 && finished.has(r.id));
  if(state && state.server!==snapshot.server){
    $('confirm').close();$('add').close();$('detail').close();
  }
  state=snapshot;
  $('login').hidden=true;
  $('workspace').hidden=false;
  $('warnings').textContent=[!state.online?'Torrent engine unavailable. Retrying…':'',state.sabOffline?'SABnzbd is offline. Showing its last queue.':
    state.queuePaused?'Usenet queue paused. Resume in Web UI settings.':''].filter(Boolean).join(' ');
  $('sabQueue').hidden=!state.sab;
  $('sabQueue').disabled=state.sabOffline;
  $('sabQueue').textContent=state.queuePaused?'Resume Usenet queue':'Pause Usenet queue';
  prunePosters(state.rows);
  chart(state.history);
  if(!$('sample').hidden)inspectSample(+$('scrub').value);
  render();
  if(first||completed) glimmer();
}
function signOut(message=''){
  clearTimeout(timer);
  storage.set('key','');
  key='';state=null;previous='';
  document.querySelectorAll('dialog[open]').forEach(d=>d.close());
  $('workspace').hidden=true;$('login').hidden=false;
  $('loginError').textContent=message;
  unwatch(document);prunePosters([]);
  cards.clear();groups.clear();$('queue').replaceChildren();$('info').replaceChildren();
  $('connect').reset();$('addForm').reset();
  $('search').value='';filter.search='';file=null;question=null;
  $('toast').hidePopover?.();$('toast').textContent='';
}
$('logout').onclick=()=>signOut();
async function request(action){
  const token=key;
  const headers={Authorization:'Bearer '+token};
  if(!action && previous)headers['If-None-Match']=previous;
  let response;
  try {
    response=await fetch(action?'api/action':'api/state',{
      method:action?'POST':'GET',headers:action?{...headers,'Content-Type':'application/json'}:headers,
      body:action?JSON.stringify({...action,server:state.server}):undefined,signal:AbortSignal.timeout(22000)
    });
  } catch {throw Error('Check the network and make sure swiftTorrent is open on your Mac.')}
  if(token!==key) return null;
  if(response.status===401){signOut('Access key rejected. Copy the current key from your Mac.');return null}
  if(response.status===304)return null;
  if(!response.ok) throw Error((await response.json().catch(()=>null))?.error||'Request failed. Refresh and try again.');
  if(action)return response.text();
  return {tag:response.headers.get('etag'),data:await response.json()};
}
function schedule(){
  clearTimeout(timer);
  if(!key||document.hidden)return;
  const active=state?.rows.some(r=>r.down||r.up||r.status===2);
  timer=setTimeout(poll,active?3000:7500);
}
async function poll(){
  if(loading||busy||document.hidden||!key)return;
  loading=true;
  const token=key, start=revision;
  try{
    const raw=await request();
    if(!raw || key!==token || start!==revision)return;
    $('connection').textContent='Connected';
    $('connection').classList.remove('off');
    update(raw.data);previous=raw.tag;
    if($('connect').elements.remember.checked)storage.set('key',token);
    $('connect').elements.key.value='';
  }catch(error){
    if(key!==token||start!==revision)return;
    if(!state) signOut(error.message);
    else {$('connection').textContent='Reconnecting';$('connection').classList.add('off');
      $('warnings').textContent='Connection lost. Retrying…';previous=''}
  }finally{
    loading=false;
    $('connect').querySelector('button').disabled=false;
    if(!busy && start!==revision)poll();else schedule();
  }
}
document.addEventListener('visibilitychange',()=>{if(document.hidden)clearTimeout(timer);else poll()});
$('connect').onsubmit=e=>{
  e.preventDefault();
  key=e.target.elements.key.value.trim().toLowerCase();
  if(key){$('loginError').textContent='Connecting…';$('connect').querySelector('button').disabled=true;poll()}
};
async function execute(payload,success) {
  if(busy||!state)return;
  const token=key;
  busy=true;revision++;clearTimeout(timer);
  $('addForm').querySelector('.primary').disabled=true;
  try{
    const result=await request(payload);
    if(!result||key!==token)return;
    if(success)success();
    if(payload.action==='remove')toast('Transfer removed. Files kept.');
    else if(payload.id){
      const item=state.rows.find(r=>r.id===payload.id);
      const button=cards.get(item?.series||item?.id)?.querySelector('.control');
      if(button){button.classList.remove('changed');requestAnimationFrame(()=>button.classList.add('changed'))}
      toast(({pause:'Paused',resume:'Resumed',boost:'High priority',normal:'Normal priority',first:'Moved to top'})[payload.action]+' · '+item.title);
    }
  }catch(error){toast(error.message)}
  finally{
    busy=false;previous='';
    $('addForm').querySelector('.primary').disabled=false;
    if(key)poll();
  }
}
function confirm(title,message,label,payload){
  question=payload;
  $('confirm').querySelector('h2').textContent=title;
  $('confirm').querySelector('p').textContent=message;
  $('proceed').textContent=label;
  $('proceed').classList.toggle('danger',payload.action==='remove');
  openDialog('confirm');
}
$('proceed').onclick=()=>{$('confirm').close();execute(question)};
$('sabQueue').onclick=()=>{
  const verb=state.queuePaused?'Resume':'Pause';
  confirm(verb+' the Usenet queue?','This affects every job on the connected SABnzbd server, including hidden jobs.',verb+' queue',{action:verb.toLowerCase()+'Queue'});
};
function episode(r,multiple){
  const op=r.paused?'resume':'pause', priority=r.priority>0?'normal':'boost';
  const desc=[r.error||r.state,pct(r.progress),r.size?bytes(r.size):'',r.down||r.up?bytes(r.down||r.up)+'/s':'',duration(r)].filter(Boolean);
  const disable=blocked(r)?' disabled':'';
  return '<section class="episode" data-id="'+escape(r.id)+'" style="--progress:'+r.progress+';--status:'+(r.status===6?'var(--mint)':'var(--blue)')+'">'+
    '<div class="line">'+icon(source(r))+'<span class="title">'+escape(multiple?[r.label,r.episode||r.title].filter(Boolean).join(' · '):r.usenet?'Usenet · SABnzbd':'Torrent · Transmission')+'</span>'+
    '<button class="icon" data-action="'+op+'" aria-label="'+(r.paused?'Resume':'Pause')+' '+escape(r.title)+'"'+disable+'>'+icon(op)+'</button></div>'+
    '<p>'+escape(desc.join(' · '))+'</p><span class="progress"></span><details '+(multiple?'':'open')+'><summary>Details and actions</summary>'+
    '<p>'+escape(r.name)+'</p><p>'+escape([kindNames[r.kind],r.usenet?'Usenet':r.peers+' peers',!r.usenet&&r.ratio>=0?'Ratio '+r.ratio.toFixed(2):'',r.left>0?bytes(r.left)+' left':''].filter(Boolean).join(' · '))+'</p>'+
    '<div class="actions"><button data-action="'+priority+'"'+disable+'>'+(r.priority>0?'Normal priority':'Boost priority')+'</button>'+
    (r.usenet?'<button data-action="first"'+disable+'>Move to top</button>':'')+
    '<button class="danger" data-action="remove"'+disable+'>Remove…</button></div></details></section>';
}
function showGroup(id){
  const g=groups.get(id);
  if(!g){$('detail').close();return}
  const fresh=!$('detail').open;
  current=id;
  const root=$('info');
  const rows=[...g.items].sort((a,b)=>(a.season??999)-(b.season??999)||(a.episodes[0]||0)-(b.episodes[0]||0));
  const seasons=new Set(rows.map(r=>r.season).filter(Number.isFinite));
  const title=rows.length>1?[seasons.size?seasons.size+' season'+(seasons.size===1?'':'s'):'',rows.length+' transfers']: [g.year,g.label];
  const signature=JSON.stringify([id,g.poster,title,g.title]);
  if(fresh||signature!==root.signature){
    root.signature=signature;
    unwatch(root);
    root.innerHTML='<div class="summary">'+cover(g)+'<div><h2>'+escape(g.title)+'</h2><p>'+escape(title.filter(Boolean).join(' · '))+'</p></div></div><div id="episodes"></div>';
    watch(root);
  }
  const target=$('episodes');
  const old=[...target.querySelectorAll('details')];
  const open=new Map(old.map(el=>[el.parentNode.dataset.id,el.open]));
  const focus=document.activeElement;
  const focused=focus.closest('.episode')?.dataset.id;
  let last=-1,html='';
  for(const r of rows){
    if(rows.length>1&&r.season!==last){
      last=r.season;
      html+='<h3>'+(last==null?'Season packs':last===0?'Specials':'Season '+last)+'</h3>';
    }
    html+=episode(r,rows.length>1);
  }
  if(target.rendered!==html){
    target.rendered=html;target.innerHTML=html;
    for(const row of target.querySelectorAll('.episode')){
      const key=row.dataset.id;
      if(open.has(key))row.querySelector('details').open=open.get(key);
      if(key===focused)row.querySelector(focus.tagName==='SUMMARY'?'summary':'[data-action="'+focus.dataset.action+'"]')?.focus({preventScroll:true});
    }
  }
  if(fresh){
    openDialog('detail');$('detail').scrollTop=0;
    if(!reduced())target.querySelectorAll('.episode:nth-child(-n+7)').forEach((el,i)=>el.animate(
      [{opacity:0,transform:'translateX(20px)'},{opacity:1,transform:'none'}],
      {easing:ease,duration:330,delay:75+i*30,fill:'backwards'}));
  }
}
$('info').onclick=e=>{
  const button=e.target.closest('[data-action]');
  if(!button)return;
  const id=button.closest('.episode').dataset.id;
  const action=button.dataset.action;
  if(action==='remove')confirm('Remove transfer?',state.rows.find(r=>r.id===id).name+' will leave the queue. Downloaded files stay on disk.','Remove',{action,id});
  else execute({action,id});
};
$('queue').onclick=e=>{
  const card=e.target.closest('article');
  if(!card)return;
  const group=groups.get(card.dataset.group),control=e.target.closest('.control');
  if(control&&group.items.length===1)execute({action:control.dataset.op,id:group.id});
  else showGroup(group.groupID);
};
const inputs=$('addForm').elements;
let file;
function choose(f){
  file=f;
  if(f)inputs.magnet.value='';
  const nzb=f?.name.toLowerCase().endsWith('.nzb');
  inputs.category.disabled=inputs.paused.disabled=!!nzb;
  $('fileLabel').textContent=f?f.name:'Choose or drop a .torrent'+(state.sab?' or .nzb':'')+' file';
  $('fileInfo').textContent=nzb?'SABnzbd will use its server defaults.':'Files up to 8 MB. Downloads go to the configured folder on your Mac.';
}
function showAdd(f){
  $('addForm').reset();
  inputs.file.accept=state.sab?'.torrent,.nzb':'.torrent';
  choose(f);openDialog('add');
}
$('new').onclick=()=>showAdd();
inputs.file.onchange=()=>choose(inputs.file.files[0]);
inputs.magnet.oninput=()=>{inputs.file.value='';choose(null)};
$('addForm').onsubmit=async e=>{
  e.preventDefault();
  const payload={category:inputs.category.value,paused:inputs.paused.checked};
  if(file){
    const extension=file.name.toLowerCase().split('.').pop();
    if(extension!=='torrent'&&!(state.sab&&extension==='nzb'))return toast('Choose a .torrent file'+(state.sab?' or an NZB.':'.'));
    if(!file.size||file.size>8388608)return toast('Choose a nonempty file up to 8 MB.');
    payload.action=extension;
    const reader=new FileReader();
    reader.onload=()=>execute({...payload,value:reader.result.split(',')[1]},added);
    reader.onerror=()=>toast('Could not read this file.');
    reader.readAsDataURL(file);
  }else{
    const value=inputs.magnet.value.trim();
    if(!/^magnet:\?/i.test(value))return toast('Paste a magnet link or choose a file.');
    execute({...payload,action:'magnet',value},added);
  }
};
function added(){ $('add').close();reset();glimmer();toast('Transfer added') }
document.ondragover=e=>{
  if(document.querySelector('dialog[open]:not(#add)'))return;
  if(!state||!e.dataTransfer.types.includes('Files'))return;
  e.preventDefault();$('dropZone').hidden=$('add').open;
};
document.ondragleave=e=>{if(!e.relatedTarget)$('dropZone').hidden=true};
document.ondrop=e=>{
  e.preventDefault();$('dropZone').hidden=true;
  if(!state||!e.dataTransfer.files.length)return;
  if(e.dataTransfer.files.length>1)return toast('Add one transfer at a time.');
  if($('add').open)choose(e.dataTransfer.files[0]);
  else if(!document.querySelector('dialog[open]'))showAdd(e.dataTransfer.files[0]);
};
if(key){$('loginError').textContent='Connecting…';$('connect').querySelector('button').disabled=true;poll()}
