// Signal illustration library. Logical coordinates are CSS pixels at 1600 x 900.
const amber='#FFB224', paper='#EDEDED'
let seed=1008
function random(){seed=(seed*1664525+1013904223)>>>0;return seed/4294967296}
function canvas(w,h,host=document.body){
  const el=document.createElement('canvas'); el.width=w*2;el.height=h*2
  el.style.cssText='width:'+w+'px;height:'+h+'px;display:block;'
  host.appendChild(el); const c=el.getContext('2d');c.scale(2,2);return c
}
function cell(c,x,y,s,col,a=1){c.globalAlpha=a;c.fillStyle=col;c.fillRect(x-s/2,y-s/2,s,s);c.globalAlpha=1}
function wave(c,l,r,y,amp,pitch=9,col=amber,fn=null){
  const n=Math.floor((r-l)/pitch)
  for(let i=0;i<n;i++){
    const t=i/n
    const env=fn?fn(t):Math.pow(Math.sin(t*Math.PI),1.2)*(.68+.3*Math.cos(29*t))
    const ht=Math.round(amp*env*(.32+.70*random())/pitch)
    for(let j=-ht;j<=ht;j++){
      cell(c,l+(i+.5)*pitch,y+j*pitch,pitch*.74,typeof col=='function'?col(t):col,.96-(ht?Math.abs(j)/ht*.26:0))
    }
  }
}
function ringField(host){
  const c=canvas(930,900,host)
  for(let j=0;j<19;j++){
    const r=144+j*24
    const n=Math.floor(r*.68)
    for(let i=0;i<n;i++){
      const a=Math.PI*2*i/n+.01*j, x=554+Math.cos(a)*r,y=428+Math.sin(a)*r
      const k=Math.min(1,Math.max(0,(x-55)/200))*(1-j/19)*(.14+.83*(.5+.5*Math.cos(j*1.64)))
      cell(c,x,y,5.3,amber,k)
    }
  }
}
function avatar(host){
 const c=canvas(238,238,host)
 for(let y=-11;y<12;y++)for(let x=-11;x<12;x++){
   let d=Math.hypot(x,y+4.5),r=Math.hypot(x,(y-11)*1.2)
   if(d<=4.55||(r<=9.3&&y<=9))cell(c,119+x*10,119+y*10,8,amber,1-.36*(x+11)/22)
 }
}
function faces(){
 const c=canvas(1600,530,host)
 // The second profile repeats the same silhouette with broken scanlines.
 const profile=new Path2D('M0 535L0 20 Q80 -8 207 14 C308 24 364 77 383 142 Q391 166 388 188 Q387 197 383 209 Q379 220 396 241 L434 287 Q447 305 419 312 L399 317 Q395 319 400 330 Q412 343 393 350 L384 354 L396 360 Q401 364 394 373 Q384 382 389 397 Q400 427 384 439 C359 455 320 440 284 439 Q255 437 248 461 L232 540Z')
 for(let side=0;side<2;side++){
   c.save()
   if(side){c.translate(1600,0); c.scale(-1,1)}
   c.translate(65,0)
   const color=side?amber:paper
   for(let j=0;j<82;j++){
     const y=3+j*6.5
     const glitch=side&&(j%11==4||j%13==1||j%17==3)
     const offset=glitch?random()*68-29:0
     for(let i=-9;i<79;i++){
       const x=i*6.5
       if(!c.isPointInPath(profile,(side?1600-65-x:65+x)*2,y*2))continue
       let dist=0
       for(;dist<180;dist+=6.5)if(!c.isPointInPath(profile,(side?1600-65-x-dist:65+x+dist)*2,y*2))break
       const k=Math.min(1,Math.max(0,x/280))*Math.min(1,(530-y)/72)
       const ridge=.22+.78*Math.pow(.5+.5*Math.cos(.069*x+.004*y+2.1*Math.sin(.019*y+.003*x)+.62*Math.cos(.05*y)),3)
       const power=k*(.12+.5*ridge+.84*Math.exp(-dist/23))*(.62+.38*random())
       if(side&&random()>.91&&dist>12)continue
       cell(c,x+offset,y,Math.min(5.6,2.3+3.9*power),color,Math.min(1,power))
       if(side&&random()<.027)cell(c,x+offset-random()*125,y,5,amber,.7)
     }
     if(glitch){c.fillStyle=amber;c.globalAlpha=.38;c.fillRect(92+random()*155,y-2.5,random()*176,4);c.globalAlpha=1}
   }
   c.restore()
 }
 wave(c,493,1107,352,175,9,t=>t<.5?paper:amber,t=>(.12+.85*Math.pow(Math.sin(t*Math.PI),.7))*(.62+.38*Math.cos(t*28)))
}
function timeline(){
 const c=canvas(1600,264,host)
 // Custom square-cell glyphs plotted on the same grid as the live meter.
 const phone=['             ###     ','               ###   ','                 ##  ','            ###   ## ','   ####       ##   # ','  #####        ##  ##','  ######        #   #','  ######        ##  #','  ######            #','  #####              ','   ###               ','   ####              ','    ####             ','     ####     ####   ','      ####   ######  ','       #### #######  ','        ###########  ','          #########  ','            ######   ']
 const shield=['          #          ','        #####        ','      #########      ','  ######     ######  ','  ###           ###  ','  ##             ##  ','  ##             ##  ','  ##          ## ##  ','  ##         ##  ##  ','  ##        ##   ##  ','  ##   ##  ##    ##  ','  ###   ####    ###  ','   ##    ##     ##   ','   ###         ###   ','    ###       ###    ','     ###     ###     ','      ###   ###      ','       #######       ','         ###         ']
 const task=['    ##       ##    ','    ##       ##    ',' ################# ','###################','##               ##','##               ##','###################','###################','##               ##','##           ##  ##','##          ##   ##','##         ##    ##','##    ##  ##     ##','##     ####      ##','##      ##       ##','##               ##','##               ##','###################',' ################# ']
 const query=['     #######        ','   ###########      ','  ###       ###     ',' ###         ###    ',' ##           ##    ','##             ##   ','##      #      ##   ','##    # # #    ##   ','##  # # # # #  ##   ','##    # # #    ##   ','##      #      ##   ',' ##           ##    ',' ###         ###    ','  ###       ####    ','   ########### ##   ','     #######   ###  ','                ### ','                 ###','                  ##']
 const centers=[235,612,989,1366]
 const glyphs=[phone,shield,task,query]
 centers.forEach((cx,k)=>{
   const rows=glyphs[k]
   rows.forEach((row,i)=>[...row].forEach((v,j)=>{
     if(v=='#')cell(c,cx+(j-(row.length-1)/2)*10,132+(i-9)*10,8.45,amber)
   }))
 })
 for(let i=0;i<3;i++){
   let l=centers[i]+133,r=centers[i+1]-133
   wave(c,l,r-14,132,48,7,paper,t=>Math.sin(t*Math.PI))
   for(let j=-2;j<=2;j++)cell(c,r-7*Math.abs(j),132+j*7,5.7,paper)
 }
}
function segments(){
 const c=canvas(1420,150,host)
 for(let i=0;i<16;i++){
   const x=i*89+3, hot=i<13
   const color=hot?amber:'#606060'
   for(let j=0;j<7;j++){
     const n=Math.round((1+Math.sin(Math.PI*j/6)*6.6)*(.5+.5*random()))
     for(let k=-n;k<=n;k++){
       if(hot) cell(c,x+9+j*9,75+k*9,7.3,color,.94)
       else {c.strokeStyle=color;c.lineWidth=1.4;c.strokeRect(x+6+j*9,72+k*9,6,6)}
     }
   }
 }
}
function clip(host){
 const c=canvas(630,130,host)
 wave(c,0,630,65,60,7,t=>t<.62?amber:'#777',t=>.32+.68*Math.pow(.5+.5*Math.cos(t*26),.55))
 c.fillStyle=paper;c.fillRect(390,0,3,130)
}
function trust(host){
 const c=canvas(508,110,host)
 wave(c,0,508,55,51,8,amber,t=>.3+.7*Math.pow(Math.cos(t*12),2))
}
