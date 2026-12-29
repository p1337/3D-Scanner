'use strict';
// A single in-flight cut, even while the finger moves quickly. Sections
// use the print file's frame, not the current orientation of the 3D view.
class PrintSection {
  constructor($,mm,send) {
    this.$=$;this.mm=mm;this.send=send;
    this.serial=0;this.range=$('cutHeight');this.canvas=$('cutPlane');
    this.dialog=$('layers');this.report=$('cutReport');
    this.range.oninput=()=>this.request();
    this.dialog.addEventListener('close',()=>{this.data=null;this.serial++;});
    new ResizeObserver(()=>{if(this.dialog.open)this.draw();}).observe(this.canvas);
    this.reset();
  }
  reset() {
    this.serial++;this.pending=false;this.data=null;this.meta=null;
    this.dialog.close();
  }
  open(meta) {
    const $=this.$,base=meta.diameter>0;
    this.meta=meta;this.data=null;
    this.range.max=(Math.round(meta.height*100)-1)/100;
    const thickness=meta.thickness||0,mid=(meta.height+thickness)/2;
    $('cutLow').textContent=base?'Sockel':'Unten';
    $('cutTouch').hidden=!base;
    this.stops={cutLow:base?thickness/2:.1,cutTouch:thickness+.1,cutMiddle:mid,cutHigh:meta.height-(meta.height-mid)*.2};
    for(const [name,z] of Object.entries(this.stops)) {
      $(name).onclick=()=>{this.range.value=z.toFixed(2);this.request();};
    }
    $('cutTouch').textContent='Kontakt';
    this.range.value=(base?thickness+.1:mid).toFixed(2);
    this.dialog.showModal();
    this.draw();
    this.request();
  }
  request() {
    const z=Number(this.range.value);
    this.serial++;
    const label=this.mm(z)+' mm';
    this.$('cutNumber').textContent=label;
    this.range.setAttribute('aria-valuetext',label);
    for(const [name,level] of Object.entries(this.stops))
      this.$(name).setAttribute('aria-pressed',String(Math.abs(level-z)<=.0051));
    if(!this.pending){
      this.pending=true;
      this.send({type:'section',z,serial:this.serial});
    }
  }
  accept(data) {
    this.pending=false;
    if(!this.dialog.open || !this.meta)return;
    if(data.serial!==this.serial){this.request();return;}
    this.data=data;
    this.draw();
  }
  draw() {
    if(!this.meta || !this.dialog.open)return;
    const canvas=this.canvas,ctx=canvas.getContext('2d');
    const ratio=Math.min(3,window.devicePixelRatio || 1),w=canvas.clientWidth,h=canvas.clientHeight;
    if(!w || !h)return;
    if(canvas.width!==Math.round(w*ratio))canvas.width=Math.round(w*ratio);
    if(canvas.height!==Math.round(h*ratio))canvas.height=Math.round(h*ratio);
    ctx.setTransform(ratio,0,0,ratio,w*ratio/2,h*ratio/2);
    ctx.clearRect(-w/2,-h/2,w,h);
    const m=this.meta,s=.9*Math.min(w/Math.max(m.width,m.shadow||0),h/Math.max(m.depth,m.shadow||0));
    const step=10**Math.round(Math.log10(32/s))*s;
    ctx.lineWidth=.75;ctx.strokeStyle='#20262e';ctx.beginPath();
    for(let i=0;i<Math.max(w,h)/2;i+=step) {
      for(const x of (i===0?[0]:[-i,i])){
        ctx.moveTo(x,-h/2);ctx.lineTo(x,h/2);ctx.moveTo(-w/2,x);ctx.lineTo(w/2,x);
      }
    }
    ctx.stroke();
    if(m.diameter){
      ctx.beginPath();ctx.arc(0,0,.5*m.diameter*s,0,Math.PI*2);
      ctx.strokeStyle='#7189a6';ctx.setLineDash([4,5]);ctx.lineWidth=1;ctx.stroke();ctx.setLineDash([]);
    }
    const cut=this.data;
    if(!cut || !cut.vertices) {
      this.report.textContent=cut?'Kein Schnitt':'…';
      return;
    }
    const xy=cut.vertices,off=cut.offsets,n=off.length-1;
    this.report.textContent=n+(n===1?' Kontur':' Konturen')+' · '+this.mm(cut.area/100)+' cm²';
    ctx.fillStyle='#175780';ctx.strokeStyle='#a5d6ff';ctx.lineWidth=1.5;
    ctx.lineJoin='round';ctx.beginPath();
    for(let i=0;i<n;i++){
      const l=2*off[i],end=2*off[i+1];
      ctx.moveTo(xy[l]*s,-xy[l+1]*s);
      for(let j=l+2;j<end;j+=2)ctx.lineTo(xy[j]*s,-xy[j+1]*s);
      ctx.closePath();
    }
    ctx.fill('evenodd');ctx.stroke();
  }
}
