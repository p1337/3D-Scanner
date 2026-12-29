'use strict';
// A separate view keeps a cancelled draft out of exports, colours and sections.
// Reuse the printed mesh whenever possible. The worker fits a new one only
// when the source has changed, or when there is no stand yet.
class StandEditor {
  constructor($,mm) {
    this.$=$;this.mm=mm;
    this.dialog=$('standTune');
    this.factor=$('factor');this.thickness=$('thickness');
    this.factor.oninput=this.thickness.oninput=()=>this.update();
    $('standFit').onclick=()=>this.scene?.reset();
    $('standReset').onclick=()=>this.set(1.5,5);
    $('applyStand').onclick=()=>this.done(true);
    $('removeStand').onclick=()=>this.done(false);
    this.dialog.addEventListener('close',()=>{if(!this.dialog.open)this.clear();});
  }
  clear() {
    this.worker?.terminate();
    this.worker=this.mesh=this.commit=null;
    this.scene?.set(null);
  }
  open(project,plan,ready,commit) {
    if(this.dialog.open)return;
    this.clear();
    const $=this.$;
    this.plan={...plan,stand:true};
    this.commit=commit;
    this.scene??=new PrintScene($('standScene'));
    $('standPanel').hidden=true;
    $('standLoading').hidden=false;
    $('standLoading').classList.remove('failed');
    $('standLoading').replaceChildren(Object.assign(document.createElement('span'),{className:'spinner'}),'Standfläche berechnen');
    this.dialog.showModal();
    if(ready){this.attach(ready);return;}
    const task=this.worker=new Worker('worker.js?v=7');
    const fail=message=>{
      if(this.worker!==task)return;
      task.terminate();this.worker=null;
      $('standLoading').classList.add('failed');
      $('standLoading').textContent=message||'Standfläche nicht verfügbar. Bitte den Ausschnitt prüfen.';
    };
    task.onerror=e=>{e.preventDefault();fail();};
    task.onmessage=({data})=>{
      if(task!==this.worker)return;
      if(data.type==='error'){fail(data.message);return;}
      if(data.type==='mesh'){
        task.terminate();this.worker=null;
        if(this.dialog.open)this.attach(data);
      }
    };
    task.postMessage({type:'preview',file:project.file,plan:this.plan});
  }
  attach(mesh) {
    const $=this.$,scene=this.scene,m=mesh.meta;
    this.mesh=mesh;
    $('standPanel').hidden=false;
    $('standLoading').hidden=true;
    this.factor.min=String(Math.min(2.45,Math.max(.5,Math.ceil(20*m.minimum/m.shadow)/20)));
    // Share topology and palette. Keep a separate position buffer.
    scene.set({...mesh,vertices:mesh.vertices.slice()});
    const envelope=m.shadow*2.5;
    const motif=m.height-m.thickness;
    scene.span=[envelope*.001,(motif+30)*.001,envelope*.001];
    scene.center=[0,(motif+2*m.thickness-30)*.0005,0];
    this.set(this.plan.factor,this.plan.thickness);
    scene.resize();
  }
  set(factor,thickness) {
    if(!this.mesh)return;
    this.factor.value=String(factor);
    this.thickness.value=String(thickness);
    this.update();
  }
  update() {
    if(!this.mesh)return;
    const $=this.$,mm=this.mm,m=this.mesh.meta;
    const f=this.factor.valueAsNumber,h=this.thickness.valueAsNumber;
    const d=Math.max(m.minimum,m.shadow*f);
    $('factorLabel').value=mm(f)+' ×';
    $('thicknessLabel').value=mm(h)+' mm';
    $('standSize').value='Ø '+mm(d)+' mm · '+mm(this.plan.height+h)+' mm gesamt';
    this.factor.setAttribute('aria-valuetext',$('factorLabel').value);
    this.thickness.setAttribute('aria-valuetext',$('thicknessLabel').value);
    const scene=this.scene,base=m.rimStart*6,original=this.mesh.vertices;
    const dst=scene.model.vertices,ratio=d/m.diameter;
    // The pole and pairs (upper, lower) are the last vertices. Leave the
    // contact ring and the rest of the model in exactly the same place.
    for(let i=base;i<dst.length;i+=6) {
      dst[i]=original[i]*ratio;
      dst[i+2]=original[i+2]*ratio;
      if((i-base)%12===0)dst[i+1]=(m.thickness-h)*.001;
    }
    const gl=scene.gl;
    if(gl) {
      gl.bindBuffer(gl.ARRAY_BUFFER,scene.coords);
      gl.bufferSubData(gl.ARRAY_BUFFER,base*4,dst.subarray(base));
    }
    scene.schedule();
  }
  done(stand) {
    if(!this.mesh || !this.commit)return;
    const change={stand,factor:this.factor.valueAsNumber,thickness:this.thickness.valueAsNumber};
    const save=this.commit;
    this.dialog.close();
    this.clear();
    save(change);
  }
}
