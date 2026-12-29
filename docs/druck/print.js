'use strict';
(()=>{
  const $=id=>document.getElementById(id);
  const scene=new PrintScene($('scene'));
  const footer=document.querySelector('footer');
  const mm=n=>n.toLocaleString('de-DE',{maximumFractionDigits:2});
  const short=n=>n.toLocaleString('de-DE',{maximumFractionDigits:1});
  const text=(node,value)=>{node.textContent=value;};
  const tags={ '3mf':$('mf'),stl:$('stl') };
  const cleanName=(s)=>s.replace(/\.[^.]+$/,'').replace(/[^\p{L}\d _-]/gu,'').trim().slice(0,64)||'RaumScan';
  const basePlan=Object.freeze({height:110,detail:1,bridge:1,stand:false,colors:4,factor:1.5,thickness:5});
  let project=null,worker=null,active=null,source=null,revision=0,recoloring=false;
  let plan={...basePlan},actual=null,files={},colors=null,originals=null,edits=null;
  let result=null,working=false,stage='',preview=null;
  let initialStand=new URLSearchParams(location.search).get('sockel')==='1';
  const tuner=new StandEditor($,mm);
  let draftSize={factor:1.5,thickness:5};
  let savedColors=null;
  let initialCut=new URLSearchParams(location.search).get('schnitt')==='kontakt';
  const plane=new PrintSection($,mm,data=>worker?.postMessage(data));
  $('cut').onclick=()=>{if(result && worker && !working)plane.open(result.meta);};
  function showError(reason) {
    $('error').hidden=!reason;
    text($('error').querySelector('span'),reason||'');
  }
  $('error').querySelector('button').onclick=()=>showError();
  function dispose() {
    revision++;
    plane.reset();
    if(worker){worker.terminate();worker=null;}
    if(active){active.abort();active=null;}
  }
  function release(kind) {
    const item=tags[kind];
    if(item.hasAttribute('href'))URL.revokeObjectURL(item.href);
    item.removeAttribute('href');item.setAttribute('aria-disabled','true');item.removeAttribute('tabindex');
    delete files[kind];
  }
  function clearFiles(){release('3mf');release('stl');}
  function busy(message) {
    stage=message||'';
    working=Boolean(message);
    $('progress').hidden=!message;
    text($('step'),stage);
    $('run').disabled=working;
    $('quickBase').disabled=working;
    $('options').disabled=!project || working;
    $('stop').hidden=!!result && (stage==='3MF erstellen' || stage==='STL erstellen' || recoloring);
    if(!working)$('stop').hidden=false;
    $('details').disabled=!result || working;
  }
  function canSend(kind) {
    try{return !!files[kind] && !!navigator.share && !!navigator.canShare?.({files:[files[kind]]});}
    catch{return false;}
  }
  function update() {
    const open=project!=null;
    const complete=!!result;
    footer.hidden=!open;
    $('empty').hidden=open || working;
    $('reset').hidden=!open;
    $('home').hidden=open;
    $('run').hidden=complete;
    $('mf').hidden=$('stl').hidden=!complete;
    $('send').hidden=!canSend('3mf')&&!canSend('stl');
    $('shareMF').hidden=!canSend('3mf');
    $('shareSTL').hidden=!canSend('stl');
    $('details').hidden=!open;
    $('quickBase').hidden=!complete;
    $('details').disabled=!complete || working;
    $('details').querySelector('svg').classList.toggle('sprite',!complete);
    $('alert').hidden=true;
    text($('title'),project?.name||'Druckmodell');
    if(complete){
      const m=result.meta;
      text($('details').querySelector('span'),'Geschlossen · '+short(m.height)+' mm'+(m.diameter?' · Ø '+short(m.diameter)+' × '+mm(m.thickness)+' mm':''));
      if(m.retained<.99){
        text($('alert'),Math.round(m.retained*100)+' % der Messpunkte im Hauptmotiv. Auf fehlende Teile prüfen.');
        $('alert').hidden=false;
      }
    } else if(open) {
      text($('details').querySelector('span'),preview.used.toLocaleString('de-DE')+' Punkte · Motiv '+mm(plan.height)+' mm');
    }
    $('options').disabled=!open || working;
    requestAnimationFrame(()=>scene.resize());
  }
  function cancel(){
    dispose();source=null;recoloring=false;busy(null);showError();
    if(result && (!files.stl || !files['3mf'])){clearFiles();result=null;scene.set(preview);}
    update();
  }
  function start(type,file,message) {
    dispose();showError();busy(message);
    worker=new Worker('worker.js?v=7');
    const serial=revision;
    worker.onerror=event=>{
      event.preventDefault();
      if(serial===revision)fail('Berechnung unterbrochen. Versuche die Qualität HD oder öffne die Seite erneut.');
    };
    worker.onmessage=({data})=>{
      if(serial!==revision)return;
      if(data.type==='error')fail(data.message);
      else if(data.type==='points')accept(data);
      else if(data.type==='mesh')showMesh(data);
      else if(data.type==='file')publish(data);
      else if(data.type==='section')plane.accept(data);
    };
    worker.postMessage({type,file,plan});
  }
  function fail(reason) {
    dispose();source=null;
    if(result && (!files.stl || !files['3mf'])){clearFiles();result=null;scene.set(preview);}
    recoloring=false;
    busy(null);
    update();
    showError(reason);
  }
  function chooseFile(){$('choose').close();$('file').click();}
  function open(file,demo=false) {
    dispose();clearFiles();
    project=null;preview=null;result=null;colors=null;originals=null;recoloring=false;
    plan={...basePlan};savedColors=null;
    scene.set(null);
    source={file,demo,name:demo?'Orbit':cleanName(file.name)};
    start('open',file,'Punkte lesen');
    update();
  }
  function accept(data) {
    const {file,demo,name}=source;
    project={file,demo,name};
    source=null;
    dispose();
    actual=data.span[1]*1000;
    plan=demo ? {...basePlan,stand:true,detail:2} : {...basePlan,height:Math.round(Math.min(180,Math.max(5,actual)))};
    preview=data;
    scene.set(data);
    busy(null);update();
    if(demo)run();
  }
  async function example() {
    $('choose').close();showError();
    if(working)cancel();
    busy('Orbit laden');update();
    const serial=revision;
    const controller=new AbortController();active=controller;
    try {
      const r=await fetch('Orbit.raumscan',{signal:controller.signal});
      if(!r.ok)throw Error();
      const f=await r.blob();
      if(serial===revision)open(f,true);
    } catch {if(serial===revision)fail('Orbit konnte nicht geladen werden. Internetverbindung prüfen.');}
  }
  function run(oldPlan=null){
    if(!project)return;
    $('config').close();
    savedColors=oldPlan?.colors===plan.colors && result && colors &&
      originals?.some((v,i)=>v!==colors[i]) ? colors.slice():null;
    recoloring=false;
    result=null;clearFiles();
    scene.set(preview,true);
    start('run',project.file,'Volumen berechnen');
    update();
  }
  function showMesh(mesh){
    result=mesh;
    colors=mesh.colors.slice();
    originals=colors.slice();
    scene.set(mesh);
    busy('3MF erstellen');update();
  }
  function publish({kind,data}) {
    release(kind);
    const custom=plan.stand && (plan.factor!==1.5 || plan.thickness!==5);
    const shape=plan.stand?'-Sockel'+(custom?'-'+Number(result.meta.diameter.toFixed(2))+'x'+plan.thickness:''):'';
    const filename=project.name+shape+'-'+String(Number((plan.height+(plan.stand?plan.thickness:0)).toFixed(2)))+'mm.'+kind;
    const file=files[kind]=new File([data],filename,{type:kind==='3mf'?'model/3mf':'model/stl'});
    const link=tags[kind];
    link.download=file.name;
    link.href=URL.createObjectURL(file);
    link.removeAttribute('aria-disabled');
    if(kind==='3mf' && !recoloring)busy('STL erstellen');
    else {
      if(kind==='stl' && savedColors && result.meta.materials*3===savedColors.length) {
        colors=savedColors;savedColors=null;
        release('3mf');recoloring=true;
        busy('3MF erstellen');worker.postMessage({type:'recolor',colors});update();
        return;
      }
      savedColors=null;
      busy(null);
      if(recoloring) {result.colors.set(colors);scene.schedule();}
      recoloring=false;
      if(initialStand && project.demo && !document.querySelector('dialog[open]')) {
        initialStand=false;
        editStand(true);
      } else if(initialCut && project.demo && result && !document.querySelector('dialog[open]')) {
        initialCut=false;
        plane.open(result.meta);
      }
    }
    update();
  }
  function showConfig() {
    if(!project)return;
    showError();
    $('height').value=String(plan.height).replace('.',',');
    $('base').checked=plan.stand;
    draftSize={factor:plan.factor,thickness:plan.thickness};
    $('count').value=String(plan.colors);
    $('bridge').value=String(plan.bridge);
    const picks=document.getElementsByName('detail');
    picks[plan.detail].checked=true;
    $('actual').hidden=actual<5 || actual>5000;
    text($('actual'),'Originalhöhe übernehmen · '+mm(actual)+' mm');
    validate();
    $('config').showModal();
  }
  function readPlan(){
    const raw=$('height').value.trim().replace(',','.');
    const height=/^\d{1,4}(?:\.\d{0,2})?$/.test(raw)?Number(raw):0;
    return {...draftSize,height,stand:$('base').checked,colors:Number($('count').value),
      bridge:Number($('bridge').value),detail:Number(document.querySelector('input[name=detail]:checked').value)};
  }
  function validate(){
    const p=readPlan(),valid=p.height>=5&&p.height<=5000;
    $('invalid').hidden=valid;
    $('baseTune').hidden=!p.stand;
    $('baseTune').disabled=!valid;
    $('standHint').hidden=!p.stand;
    text($('standHint'),mm(p.factor)+' × Kontur · '+mm(p.thickness)+' mm dick');
    $('confirm').disabled=!valid;
    text($('confirm'),valid?'Berechnen · '+mm(p.height+(p.stand?p.thickness:0))+' mm':'Berechnen');
  }
  function editStand(direct) {
    if(!project || working)return;
    const input=direct?plan:readPlan();
    const ready=result?.meta.diameter && ['height','detail','bridge','colors'].every(k=>input[k]===plan[k])?result:null;
    tuner.open(project,input,ready,change=>{
      if(direct) {
        if(['stand','factor','thickness'].every(k=>plan[k]===change[k]))return;
        const old=plan;
        plan={...plan,...change};run(old);
      } else {
        draftSize={factor:change.factor,thickness:change.thickness};
        $('base').checked=change.stand;
        validate();
      }
    });
  }
  function metrics(){
    if(!result || working)return;
    const m=result.meta,dl=$('values');
    dl.replaceChildren();
    function entry(label,value) {
      const pair=document.createElement('div'),key=document.createElement('dt'),data=document.createElement('dd');
      text(key,label);text(data,value);pair.append(key,data);dl.append(pair);
    }
    entry('Maße',[m.width,m.depth,m.height].map(short).join(' × ')+' mm');
    entry('Sockel',m.diameter?'Ø '+short(m.diameter)+' × '+mm(m.thickness)+' mm':'Ohne');
    entry('Volumen',short(m.volume)+' cm³');
    entry('Dreiecke',m.triangles.toLocaleString('de-DE'));
    entry('Messpunkte',m.used.toLocaleString('de-DE'));
    $('cut').hidden=!worker;
    $('material').hidden=!m.materials || !worker;
    $('swatches').replaceChildren();$('paint').hidden=true;
    edits=colors.slice();
    const hex=rgb=>'#'+Array.from(rgb,v=>v.toString(16).padStart(2,'0')).join('');
    for(let i=0;i<m.materials;i++) {
      const item=document.createElement('input');
      item.type='color';item.value=hex(edits.subarray(i*3,i*3+3));
      item.setAttribute('aria-label','Farbe '+(i+1)+(m.base===i?' und Sockel':''));
      item.oninput=()=>{
        for(let j=0;j<3;j++)edits[3*i+j]=parseInt(item.value.substring(1+j*2,3+j*2),16);
        result.colors.set(edits);scene.schedule();$('paint').hidden=false;
      };
      $('swatches').append(item);
    }
    $('resets').onclick=()=>{
      edits.set(originals);result.colors.set(edits);scene.schedule();
      Array.from($('swatches').children).forEach((item,i)=>{item.value=hex(edits.subarray(3*i,3*i+3));});
      $('paint').hidden=false;
    };
    $('metrics').showModal();
  }
  $('metrics').onclose=()=>{if(result && colors){result.colors.set(colors);scene.schedule();}};
  $('paint').onclick=()=>{
    if(!worker || working || !edits)return;
    colors=edits.slice();
    $('metrics').close();
    release('3mf');recoloring=true;
    busy('3MF erstellen');update();
    worker.postMessage({type:'recolor',colors});
  };
  async function share(kind) {
    if(!canSend(kind))return;
    $('shareFiles').close();
    try {await navigator.share({files:[files[kind]]});}
    catch(e){if(e.name!=='AbortError')showError('Teilen nicht möglich. Über die Formattaste in „Dateien“ sichern.');}
  }
  $('options').onclick=showConfig;
  $('baseTune').onclick=()=>editStand(false);
  $('quickBase').onclick=()=>editStand(true);
  $('config').oninput=validate;
  $('actual').onclick=()=>{$('height').value=String(Number(actual.toFixed(2))).replace('.',',');validate();};
  $('confirm').onclick=()=>{validate();if(!$('confirm').disabled){const old=plan;plan=readPlan();run(old);}};
  $('details').onclick=metrics;
  $('load').onclick=$('pick').onclick=chooseFile;
  $('example').onclick=$('demo').onclick=example;
  $('files').onclick=()=>$('choose').showModal();
  $('file').onchange=()=>{
    const file=$('file').files[0];
    $('file').value='';
    if(file)open(file);
  };
  $('run').onclick=()=>run();$('stop').onclick=cancel;
  $('send').onclick=()=>$('shareFiles').showModal();
  $('shareMF').onclick=()=>share('3mf');
  $('shareSTL').onclick=()=>share('stl');
  $('reset').onclick=()=>scene.reset();
  for(const sheet of document.querySelectorAll('dialog')){
    sheet.querySelector('.dismiss').onclick=()=>sheet.close();
    sheet.addEventListener('click',e=>{
      const r=sheet.getBoundingClientRect();
      if(e.target===sheet && (e.clientX<r.left || e.clientY<r.top || e.clientX>r.right || e.clientY>r.bottom))
        sheet.close();
    });
  }
  document.addEventListener('dragover',e=>e.preventDefault());
  document.addEventListener('drop',e=>{
    e.preventDefault();const f=e.dataTransfer.files[0];
    if(f){for(const sheet of document.querySelectorAll('dialog[open]'))sheet.close();open(f);}
  });
  window.addEventListener('pagehide',e=>{if(!e.persisted){dispose();clearFiles();}});
  if(new URLSearchParams(location.search).get('scan')==='orbit')example();
  else update();
})();
