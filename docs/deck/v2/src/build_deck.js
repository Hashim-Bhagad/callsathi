// Rebuild with src/render.sh. Layout units are 1/120 inch on a 1600 × 900 canvas.
const path=require('path'), pptxgen=require('pptxgenjs')
const {applyTheme}=require(path.join(process.env.PPTX_SKILL,'scripts/apply_theme.js'))
const manifest=require('./assets/manifest.json')
const dest=path.resolve(__dirname,'../CallSathi-daemon-v2.pptx')
const THEME={name:'CallSathi Signal',headFontFace:'Geist Mono',bodyFontFace:'Geist',colors:{
 dk1:'EDEDED',lt1:'050505',dk2:'8F8F8F',lt2:'111111',accent1:'FFB224',accent2:'7FD1B9',
 accent3:'F5E663',accent4:'FF4D4D',accent5:'FF7A1A',accent6:'2B2B2B',hlink:'FFB224',folHlink:'8F8F8F'}}
const p=new pptxgen(); p.layout='LAYOUT_WIDE'
p.theme={headFontFace:THEME.headFontFace,bodyFontFace:THEME.bodyFontFace}
p.title='CallSathi | Customer or scam?';p.author='Team daemon';p.company='Team daemon'
p.subject='iQOO Builders Cup 2026 | Productivity'
const C=p.SchemeColor,W=C.text1,G=C.text2,A=C.accent1,B=C.background1,S=C.background2,L=C.accent6
const bounds=(x,y,w,h)=>({x:x/120,y:y/120,w:w/120,h:h/120})
const base=(x,y,w,h,size,o={})=>({...bounds(x,y,w,h),fontSize:size*.6,margin:0,color:W,valign:'middle',align:'left',paraSpaceAfter:0,paraSpaceBefore:0,wrap:false,...o})
const label={fontFace:THEME.headFontFace,color:G,charSpacing:1.05}
const slot=(name,...args)=>({placeholder:{options:{name,type:'body',...base(...args)}}})
function logo(x,y,w,full=false){return {image:{path:path.join(__dirname,'icons',full?'callsathi-lockup-transparent.png':'callsathi-mark-transparent.png'),...bounds(x,y,w,full?w*400/1274:w),objectName:'CallSathi logo',altText:full?'CallSathi':'CallSathi mark'}}}
function layout(title,objects){p.defineSlideMaster({title,objects,background:{color:THEME.colors.lt1}})}
layout('Ring',[logo(86,64,250,true),slot('stakes',88,550,789,105,40,{wrap:true}),slot('event',88,733,760,56,24,label)])
layout('Voices',[slot('line',65,720,1470,90,46,{align:'center'})])
layout('Journey',[])
layout('Live call',[slot('words',805,531,715,127,43,{wrap:true}),slot('concept',805,760,520,50,24,label)])
layout('Proof clip',[slot('recall',90,571,625,89,42),slot('concept',90,760,615,50,24,label)])
layout('Architecture',[])
layout('Evaluation',[logo(1425,56,94),slot('team',90,747,275,60,30,{bold:true,color:A}),slot('members',357,747,1152,60,31,{align:'right'})])
function section(title){p.addSection({title});return masterName=>p.addSlide({masterName,sectionTitle:title})}
function fill(s,placeholder,text){s.addText(text,{placeholder,objectName:placeholder})}
function txt(s,text,x,y,w,h,size,o={}){s.addText(text,{...base(x,y,w,h,size),isTextBox:true,objectName:typeof text=='string'?text:'Text',...o})}
function tag(s,text,x,y,w,h=48,size=23,o={}){txt(s,text,x,y,w,h,size,{...label,...o})}
function img(s,name,x,y,w,alt){
 const [a,b,description]=manifest[name],h=w*b/a
 if(x===null)x=(1600-w)/2
 if(x<-.01||x+w>1600.01||y<-.01||y+h>900.01)throw Error('Out of bounds: '+name)
 s.addImage({path:path.join(__dirname,'assets',name+'.png'),...bounds(x,y,w,h),objectName:name,altText:alt||description})
}
function box(s,name,x,y,w,h,color=S,r=16){
 s.addShape(p.ShapeType.roundRect,{...bounds(x,y,w,h),rectRadius:r/120,fill:{color},line:{color:L,width:.85},objectName:name})
}
function line(s,x1,y1,x2,y2,arrow=false,color=A,width=2.1){
 const reverse=x2<x1||y2<y1
 s.addShape(p.ShapeType.line,{...bounds(Math.min(x1,x2),Math.min(y1,y2),Math.abs(x2-x1),Math.abs(y2-y1)),objectName:arrow?'Data flow':'Connector',line:{width,color,...(arrow?{[reverse?'beginArrowType':'endArrowType']:'triangle'}:{})}})
}
const notes=(s,key,body)=>s.addNotes(manifest[key][2]+'\n\n'+body)
const problem=section('The call')
{
 const s=problem('Ring')
 img(s,'incoming',670,0,930)
 img(s,'cover',84,213,646)
 fill(s,'stakes','A missed call could cost\nyou an order.')
 fill(s,'event','iQOO Builders Cup 2026  ·  Productivity  ·  Team daemon')
 tag(s,'CONCEPT SCREEN',88,796,337,44,22)
 notes(s,'cover',`Imagine you run a tile shop. The number on your screen is one you never saved. You pick up because it could be a new order, a driver looking for the site, or a supplier calling from a different phone.

We’re team daemon. Our idea for the iQOO 16 is CallSathi, an Android call companion for people who earn their living over the phone.

This is an illustrative incoming call. All app screens in this pitch are concepts. The number is masked.`)
}
{
 const s=problem('Voices')
 img(s,'payment',null,53,1080)
 img(s,'faces',null,206,1510)
 fill(s,'line',[{text:'It sounds like your supplier. '},{text:'It could be an AI clone.',options:{bold:true,color:A}}])
 notes(s,'payment',`The voice sounds just like Mehta, your regular supplier. He wants the advance sent to a new UPI ID. What would you do before paying?

A familiar voice can be imitated. Checking just the words misses that risk. A synthetic voice alone also tells us too little, because legitimate businesses use automated voices. We need to check both the sound and the request while there is still time to act.

The example is fictional. The waveforms illustrate how closely two voices can resemble one another.`)
}
const product=section('How CallSathi helps')
{
 const s=product('Journey')
 img(s,'pitch',null,84,1282)
 img(s,'journey',0,341,1600)
 ;[['BEFORE','Caller brief'],['DURING','Trust check'],['AFTER','Tasks + recap'],['MEMORY','Cited answers']].forEach(([stage,value],i)=>{
   const x=235+377*i-184
   tag(s,stage,x,635,368,47,25,{align:'center'})
   txt(s,value,x,692,368,65,40,{align:'center',bold:true})
 })
 notes(s,'pitch',`When the phone rings, the Caller brief brings back the last conversation and any open Promises, even for a returning Unsaved person.

During a call, the Trust check looks for a possible AI voice and signs of a scam in what the other party says. After a recorded call, CallSathi turns the transcript into a recap and Promises. A Promise you owe becomes a Task you can add to your calendar.

Later you can ask Memory across calls, even when you can only remember “the tile supplier”. The answer cites the original call and timestamp. The proposed free tier covers the Trust check. Paid business Memory would fund recaps and retrieval.`)
}
{
 const s=product('Live call')
 img(s,'live',40,0,738)
 img(s,'check',800,210,707)
 fill(s,'words','CallSathi checks the words\nfor scams.')
 fill(s,'concept','CONCEPT SCREEN')
 notes(s,'check',`Back to the request for money. Our VoiceGuard model checks rolling windows of live speakerphone audio for signs of an AI-generated voice. It runs on the phone’s CPU. The planned live path uses an Android accessibility service and the microphone with speakerphone on. We still need to validate capture quality and calibrate it on the iQOO 16.

For an Unsaved person, Sarvam transcribes live audio in the cloud. Local rules flag suspicious language, and Gemini checks the transcript to confirm what the other party actually requested. Here the caller asks for an urgent payment to a new UPI ID and asks the shopkeeper to keep it quiet. Urgency plus secrecy plus a request for money is a strong scam sign, so the Trust level is Likely scam. An AI voice alone only rates Be careful. The Trust check estimates risk and cannot establish identity. Call back on a known number before paying.

For Saved contacts, only the voice check runs by default. The user can ask to check the words. Sources within the project include GLOSSARY.md, FINAL_PLAN.md §§2 and 6, and ADR-0007.`)
}
{
 const s=product('Proof clip')
 img(s,'dispute',84,230,618)
 fill(s,'recall','Ask Memory across calls.')
 fill(s,'concept','CONCEPT SCREEN')
 // Expanded concept view, with the question, transcript and citation editable in PowerPoint.
 box(s,'Memory question',809,124,706,112,L)
 txt(s,'When are Mehta’s tiles due?',828,141,670,74,36,{align:'center'})
 box(s,'Cited response',755,270,760,496,S,18)
 txt(s,'“All 20 boxes by Friday.”',797,310,681,102,52,{bold:true})
 line(s,805,446,1464,446,false,L,1.2)
 tag(s,'PROOF CLIP',805,469,320,48,24,{color:A})
 tag(s,'Mehta Tiles  ·  02:14',1071,469,393,48,26,{align:'right',charSpacing:0,color:W})
 img(s,'play',805,576,90)
 img(s,'clip',926,560,537)
 notes(s,'dispute',`Now take a genuine supplier call. Mehta promised all twenty boxes by Friday. On Friday he says, “I never said that.” You remember the conversation, but you cannot remember which call it was.

Ask Memory once. It searches across calls by meaning and keyword, then quotes the original transcript and cites the call and timestamp. Tap the Proof clip to hear the exact moment while the audio is available. Creating a Proof clip pins the call so routine deletion skips it.

Recording is opt-in. The quantity, dialogue and timestamp illustrate the fictional tile order in IDEA.md. See also FINAL_PLAN.md §5 and GLOSSARY.md.`)
}
const build=section('Architecture and model evidence')
{
 const s=build('Architecture')
 img(s,'system',86,56,714)
 img(s,'android',1035,78,58)
 txt(s,'Android',1109,73,155,70,33)
 img(s,'flutter',1297,78,58)
 txt(s,'Flutter',1371,73,156,70,33)
 box(s,'Phone boundary',84,212,1432,303)
 box(s,'Cloud boundary',84,554,1432,266)
 tag(s,'iQOO 16',128,232,380,45,24,{color:A})
 tag(s,'CLOUD',128,570,110,48,23,{color:G})
 const ctr={align:'center'},bold={...ctr,bold:true}
 function node(x,y,icon,title,sub,w=348){
   img(s,icon,x-31,y,62)
   txt(s,title,x-w/2,y+75,w,53,34,bold)
   if(sub)txt(s,sub,x-w/2,y+125,w,46,26,{...ctr,color:G})
 }
 node(240,301,'icon-mic','Live audio','Speakerphone',286)
 node(602,301,'onnxruntime','VoiceGuard','ONNX Runtime · CPU')
 node(990,301,'icon-ring','Trust check','Voice + words',307)
 node(1332,301,'sqlite','Encrypted Memory','SQLite',359)
 node(602,625,'sarvam','Sarvam','Speech to text')
 node(990,625,'gemini','Gemini','Text only')
 line(s,359,384,466,384,true)
 line(s,742,384,860,384,true)
 line(s,240,474,240,686)
 line(s,240,686,469,686,true)
 tag(s,'Audio',285,629,140,50,23,{color:W,charSpacing:0})
 line(s,724,705,865,705,true)
 tag(s,'Text',729,644,133,47,23,{color:W,align:'center',charSpacing:0})
 line(s,990,611,990,483,true)
 line(s,1115,705,1332,705)
 line(s,1332,705,1332,483,true)
 tag(s,'Recap',1135,644,176,47,23,{color:W,align:'center',charSpacing:0})
 notes(s,'system',`This is the proposed architecture. Flutter runs the Android UI. Kotlin handles call screening. VoiceGuard is our fine-tuned XLS-R + AASIST model, served by ONNX Runtime on the CPU today. We are aiming for the Hexagon NPU. That needs a different export and profiling on the iQOO 16.

The top path checks live sound on the phone. The lower path sends eligible call audio to Sarvam Saaras v4 for transcription. After the call we use the dialer recording for a speaker-separated transcript. Gemini receives transcript text for scam confirmation, recaps, Promises, embeddings and answers. It does not receive audio. Recording is opt-in and onboarding explains both cloud transfers.

The app stores Memory in encrypted SQLite on the phone. FTS5 and sqlite-vec handle local search. There is no backend of ours. Without a network, VoiceGuard, the Caller brief and keyword search remain available. Cloud transcription and summaries wait.

Architecture sources in callsathi/docs include planning/FINAL_PLAN.md §§1, 2, 5 and 8 and ADR-0003, ADR-0004, ADR-0005, ADR-0006 and ADR-0008.`)
}
{
 const s=build('Evaluation')
 tag(s,'VoiceGuard  ·  On-phone int8',90,78,990,50,29,{color:W})
 img(s,'count',82,164,685)
 txt(s,'team clones caught',791,214,739,90,64,{bold:true})
 tag(s,'5.42% EER  ·  332 clips',795,330,716,61,36,{color:W,charSpacing:0})
 txt(s,'Clone tests  ·  English & Hindi only',795,411,732,61,34,{color:G})
 img(s,'clones',90,516,1420)
 fill(s,'team','Team daemon')
 fill(s,'members','Hashim Bhagad     ·     Asad Ali Khan     ·     Ratnesh Gandhi')
 notes(s,'count',`VoiceGuard’s on-phone int8 build caught 13 of 16 voice clones our team made and missed three. It measured 5.42% equal error rate (EER) on a paired 332-clip test set. The highlighted waveforms show how many clones the model caught. They do not represent individual recordings. These are clip benchmarks. We have yet to measure performance on live speakerphone calls.

Separately, the full trained fp32 model on a computer scored 2.97% EER and 0.996 ROC-AUC on 3,733 held-out clips. The training languages were English, Hindi, Marathi, Tamil and Bengali. Clone detection has been tested only in English and Hindi.

Sources for both builds are callsathi/BRAND.md, Writing, and callsathi/docs/planning/FINAL_PLAN.md §§1 and 8. The underlying results are in voice-guard-hashim/README.md, lines 86–106 and 198. Model card https://huggingface.co/Hashim-Bhagad/voiceguard-xlsr-aasist-indic

Our team fine-tuned VoiceGuard before the event using Meta XLS-R and Clova AI AASIST. Current weights are CC-BY-NC-4.0. Commercial use would require retraining on commercially licensed data. The app screens are concepts for the hackathon build.

Our iQOO 16 demo will put both calls to the test. Can the shopkeeper catch the suspicious payment request in time and replay the genuine promise on Friday?`)
}
async function write(){await p.writeFile({fileName:dest});await applyTheme(dest,THEME)}
write().catch(err=>{console.error(err);process.exitCode=1})
