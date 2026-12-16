'use strict';
// Each animation belongs to a single interaction. A second tap takes over
// from the current position, and closing a sheet releases its temporary art.
const smallSheet=matchMedia('(max-width:720px)');
const phoneTools=matchMedia('(max-width:820px), (pointer:coarse) and (max-width:1024px)');
const spring='cubic-bezier(.18,.94,.27,1.09)';
const motionRuns=new WeakMap();

function move(node,frames,duration=320,easing=ease,delay=0){
  const previous=motionRuns.get(node);
  if(previous){
    previous.oncancel=null;
    previous.cancel();
    motionRuns.delete(node);
  }
  if(reduced()||document.hidden||!node.animate)return;
  const animation=node.animate(frames,{duration,easing,delay,fill:'backwards'});
  motionRuns.set(node,animation);
  return animation;
}

function placeRail(active,animate){
  const rail=$('rail');
  const old=rail.getBoundingClientRect();
  if(!animate&&rail.dataset.x===String(active.offsetLeft)&&rail.offsetWidth===active.offsetWidth)return;
  rail.dataset.x=active.offsetLeft;
  const width=active.offsetWidth;
  rail.style.width=width+'px';
  rail.style.transform='translateX('+active.offsetLeft+'px)';
  if(!animate||!old.width)return;
  const x=old.left-$('tabs').getBoundingClientRect().left+$('tabs').scrollLeft;
  const dest=active.offsetLeft;
  const tension=Math.min(26,Math.abs(x-dest)*.23);
  move(rail,[
    {transform:'translateX('+x+'px)',width:old.width+'px'},
    {transform:'translateX('+((x+dest-tension)/2)+'px)',width:width+tension+'px',offset:.24},
    {transform:'translateX('+dest+'px)',width:width+'px'}
  ],380,spring);
}

function morphPoster(dialog,reverse){
  const source=cards.get(current)?.querySelector('.cover');
  const target=dialog.querySelector('.summary .cover');
  if(!source||!target||reduced()||document.hidden)return;
  const a=source.getBoundingClientRect(),b=target.getBoundingClientRect();
  if(a.bottom<0||a.top>innerHeight||b.bottom<0||!a.width||!b.width)return;
  const [from,to]=reverse?[b,a]:[a,b];
  const copy=source.cloneNode(true);
  copy.removeAttribute('data-poster');
  copy.classList.add('flight');
  copy.querySelectorAll('.coverStatus,.progress,.stack').forEach(el=>el.remove());
  Object.assign(copy.style,{width:b.width+'px',height:b.height+'px',left:to.left+'px',top:to.top+'px'});
  dialog.append(copy);
  const frames=[
    {transform:'translate('+(from.left-to.left)+'px,'+(from.top-to.top)+'px) scale('+from.width/b.width+')',borderRadius:14*b.width/from.width+'px'},
    {transform:'translate(0,0) scale('+to.width/b.width+')',borderRadius:12*b.width/to.width+'px'}
  ];
  const animation=move(copy,frames,reverse?240:430,reverse?'cubic-bezier(.38,0,.18,1)':spring);
  if(!animation){copy.remove();return}
  target.classList.add('in-flight');
  const clear=()=>{
    copy.remove();
    target.classList.remove('in-flight');
    if(dialog.clearFlight===clear)dialog.clearFlight=null;
  };
  dialog.clearFlight=clear;
  animation.onfinish=animation.oncancel=()=>{if(dialog.clearFlight===clear)clear()};
}

function sheetContent(dialog){return dialog.querySelector('.sheet')||dialog}
function openDialog(id){
  const dialog=$(id);
  if(dialog.open)return;
  dialog.classList.remove('leaving');
  const sheet=sheetContent(dialog);
  dialog.showModal();
  sheet.scrollTop=0;
  if(id==='detail')morphPoster(dialog,false);
  const from=smallSheet.matches?'translateY(100%)':id==='detail'?'translateX(100%)':'translateY(14px) scale(.955)';
  move(sheet,[{transform:from,opacity:smallSheet.matches?1:0},{transform:'none',opacity:1}],id==='detail'?385:305,ease);
}
function dismiss(dialog){
  if(!dialog.open||dialog.classList.contains('leaving'))return;
  const sheet=sheetContent(dialog);
  const start=getComputedStyle(sheet).transform;
  motionRuns.get(sheet)?.cancel();
  dialog.clearFlight?.();
  dialog.classList.add('leaving');
  if(dialog.id==='detail'&&sheet.scrollTop<28)morphPoster(dialog,true);
  const to=smallSheet.matches?'translateY(104%)':dialog.id==='detail'?'translateX(100%)':'translateY(10px) scale(.98)';
  const end=move(sheet,[{transform:start,opacity:1},{transform:to,opacity:0}],dialog.id==='detail'?235:165,'cubic-bezier(.42,0,.78,.45)');
  if(end)end.onfinish=end.oncancel=()=>{if(dialog.open&&dialog.classList.contains('leaving'))dialog.close()};
  else dialog.close();
}

function wireSheet(dialog){
  const sheet=sheetContent(dialog);
  const handle=dialog.querySelector('.handle,.bar');
  dialog.addEventListener('cancel',event=>{event.preventDefault();dismiss(dialog)});
  dialog.addEventListener('close',()=>{
    dialog.clearFlight?.();
    dialog.classList.remove('leaving');
    sheet.style.removeProperty('transform');
  });
  dialog.addEventListener('click',event=>{
    if(event.target.closest('.close'))return dismiss(dialog);
    if(event.target!==dialog)return;
    const r=sheet.getBoundingClientRect();
    if(event.clientX<r.left||event.clientX>r.right||event.clientY<r.top||event.clientY>r.bottom)dismiss(dialog);
  });
  if(!handle)return;
  let drag=null;
  const dragZone=dialog.id==='detail'?sheet:handle;
  dragZone.onpointerdown=e=>{
    if(!e.target.closest('.handle,.summary,.bar')||!smallSheet.matches||e.target.closest('button')||!e.isPrimary||dialog.classList.contains('leaving'))return;
    motionRuns.get(sheet)?.cancel();
    drag={start:e.clientY,time:e.timeStamp,id:e.pointerId,dy:0};
    dragZone.setPointerCapture(e.pointerId);
  };
  dragZone.onpointermove=e=>{
    if(drag?.id!==e.pointerId)return;
    const dy=e.clientY-drag.start;
    drag.dy=dy<0?-Math.sqrt(-dy)*1.6:dy;
    if(!reduced())sheet.style.transform='translateY('+drag.dy+'px)';
  };
  dragZone.onlostpointercapture=dragZone.onpointerup=dragZone.onpointercancel=e=>{
    if(drag?.id!==e.pointerId)return;
    const speed=drag.dy/Math.max(1,e.timeStamp-drag.time);
    const leave=drag.dy>Math.min(114,sheet.clientHeight*.27)||drag.dy>30&&speed>.55;
    drag=null;
    if(leave&&e.type==='pointerup')dismiss(dialog);
    else move(sheet,[{transform:sheet.style.transform||'none'},{transform:'none'}],300,spring);
    sheet.style.removeProperty('transform');
  };
}

function motionSetup(){
  document.querySelectorAll('dialog').forEach(wireSheet);
  const root=document.documentElement;
  const collapse=new IntersectionObserver(([entry])=>{
    root.classList.toggle('scrolled',entry.boundingClientRect.bottom<=(entry.rootBounds?.top??0));
  },{rootMargin:'-74px 0px 0px 0px'});
  collapse.observe($('history'));
  const strip=$('tabs');
  const fade=()=>strip.classList.toggle('at-end',strip.scrollLeft+strip.clientWidth>=strip.scrollWidth-1);
  strip.addEventListener('scroll',fade,{passive:true});
  const relayout=new ResizeObserver(()=>{rail();fade()});
  relayout.observe($('tabs'));
  relayout.observe(document.querySelector('.topbar'));
  document.fonts.ready.then(()=>rail());
  $('mini').onclick=$('home').onclick=()=>window.scrollTo({top:0,behavior:reduced()?'instant':'smooth'});
  $('find').onclick=()=>{
    root.classList.add('searching');
    $('search').focus({preventScroll:true});
    move($('search').parentElement,[{transform:'scaleX(.87)',opacity:0},{transform:'none',opacity:1}],270,spring);
  };
  $('endSearch').onclick=()=>{
    root.classList.remove('searching');
    $('search').value='';
    $('search').blur();
    filter.search='';render();
  };
  $('search').onkeydown=e=>{
    if(e.key==='Escape'){e.preventDefault();$('endSearch').click()}
    if(e.key==='Enter'&&phoneTools.matches){
      root.classList.remove('searching');$('search').blur();
    }
  };
  $('quickAdd').onclick=()=>{
    move($('quickAdd').querySelector('svg'),[{transform:'rotate(0)'},{transform:'rotate(180deg)'}],360,spring);
    showAdd();
  };
  phoneTools.addEventListener('change',()=>{root.classList.remove('searching');if(state)render()});
  const viewport=window.visualViewport;
  const keyboard=()=>{
    if(!viewport)return;
    const inset=Math.max(0,innerHeight-viewport.height-viewport.offsetTop);
    root.style.setProperty('--keyboard',inset+'px');
    root.style.setProperty('--available',Math.max(140,viewport.height-16)+'px');
  };
  viewport?.addEventListener('resize',keyboard);
  viewport?.addEventListener('scroll',keyboard);
  keyboard();
  // Media queries stop CSS transitions. Also settle any Web Animations
  // already running when the user switches preferences or leaves the app.
  const settle=()=>{
    if(document.hidden||reduced())document.getAnimations().forEach(animation=>animation.cancel());
  };
  document.addEventListener('visibilitychange',settle);
  systemMotion.addEventListener('change',settle);
  $('reduce').addEventListener('change',settle);
}
