// Rebuild with src/render.sh. Layout units are 1/120 inch on a 1600 × 900 canvas.
const path=require('path'), pptxgen=require('pptxgenjs')
const {applyTheme}=require(path.join(process.env.PPTX_SKILL,'scripts/apply_theme.js'))
const manifest=require('./assets/manifest.json')
const dest=path.resolve(__dirname,'../CallSathi-daemon-v3.pptx')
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
layout('Ring',[logo(86,64,250,true),slot('stakes',88,550,789,105,40,{wrap:true}),slot('event',88,733,770,56,22,{...label,charSpacing:.25})])
layout('Voices',[slot('line',65,720,1470,90,46,{align:'center'})])
layout('Journey',[])
layout('Live call',[slot('words',805,531,715,127,43,{wrap:true}),slot('concept',805,760,520,50,24,label)])
layout('Proof clip',[slot('recall',90,571,625,89,42),slot('concept',90,760,615,50,24,label)])
layout('Architecture',[logo(1427,48,88)])
layout('Evaluation',[logo(1453,45,67),slot('team',80,800,275,60,30,{bold:true,color:A}),slot('members',357,800,1163,60,30,{align:'right'})])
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
 fill(s,'event','iQOO Builders Cup 2026 · Productivity · Team daemon')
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
 img(s,'system',77,47,1180)
 // The lanes show the order of operations. Cloud inputs and model roles sit alongside them.
 const center={align:'center'},title={...center,bold:true},subtitle={...center,color:'C1C1C1'}
 const lane=(cy,icon,name,source)=>{
   img(s,'icon-'+icon,167,cy-57,45)
   tag(s,name,75,cy-10,230,36,22,{...center,color:A,charSpacing:.75})
   txt(s,source,75,cy+25,230,36,22,subtitle)
   line(s,307,cy,351,cy,true,A,1.85)
   line(s,602,cy,643,cy,true,A,1.85)
   line(s,850,cy,890,cy,true,A,1.85)
 }
 function stage(x,y,w,heading,detail){
   txt(s,heading,x-w/2,y-44,w,48,27,title)
   txt(s,detail,x-w/2,y+3,w,42,22,subtitle)
 }
 tag(s,'ANDROID',80,160,153,42,23,{color:A})
 txt(s,'Call screening  ·  Accessibility  ·  Home widget',237,160,523,42,22,{color:'C1C1C1'})
 txt(s,'No backend of ours',783,157,335,47,26,{align:'right',bold:true})
 lane(287,'mic','LIVE','Speakerphone mic')
 stage(477,287,246,'VoiceGuard · CPU','Scam check on text')
 stage(746,287,197,'Trust level','Voice + words')
 stage(1010,287,236,'Live overlay','OTP shield · SMS alert')
 line(s,80,371,1120,371,false,L,1.1)
 lane(449,'dialer','AFTER CALL','Dialer recording')
 stage(477,449,246,'Job queue','Sarvam Batch')
 stage(746,449,197,'Passages','Speaker turns')
 stage(1010,449,236,'Digest','Then embeddings')
 line(s,80,531,1120,531,false,L,1.1)
 lane(613,'bot','ASK MEMORY','User question')
 stage(477,613,246,'Agent loop','Tool calls')
 stage(746,613,204,'Hybrid search','FTS5 + sqlite-vec')
 stage(1010,613,236,'Cited answer','[[p:ID]] + Proof clip')
 // Passages flow back to the agent, which can request another tool round.
 line(s,746,662,746,686,false,A,1.45)
 line(s,746,686,477,686,false,A,1.45)
 line(s,477,686,477,662,true,A,1.45)
 box(s,'Phone storage',76,730,1047,106,S,16)
 img(s,'icon-keystore',104,760,45)
 txt(s,'Memory in encrypted SQLite',171,750,426,64,28,{bold:true})
 txt(s,'SQLite3MultipleCiphers  ·  Android Keystore',599,750,497,64,23,{align:'right'})
 box(s,'Direct cloud APIs',1161,160,367,676,S,16)
 img(s,'icon-cloud',1190,188,38)
 tag(s,'CLOUD APIs',1243,185,268,44,23,{color:A})
 function cloud(y,what,to,logo){
   img(s,'logo_'+logo,1191,y,62)
   txt(s,what,1270,y-6,235,34,23,{color:'C1C1C1'})
   txt(s,to,1270,y+21,235,48,30,{bold:true})
 }
 cloud(268,'Call audio to','Sarvam','sarvam')
 txt(s,'Live transcription',1191,349,315,43,24)
 txt(s,'Batch with speaker labels',1191,390,316,43,24)
 line(s,1191,462,1498,462,false,L,1.1)
 cloud(493,'Text only to','Gemini','gemini')
 for(const [i,name,purpose] of [[0,'3.5 Flash-Lite','Scam confirmation'],[1,'3.8 Flash','Digest + Ask agent'],[2,'Embedding 2','Search vectors']]){
   txt(s,name,1191,580+i*78,310,37,24,{bold:true})
   txt(s,purpose,1191,614+i*78,310,35,22,{color:'C1C1C1'})
 }
 notes(s,'system',`The app calls cloud APIs directly. We run no backend or backend database. Call audio goes to Sarvam Saaras v4. Gemini receives only text, including transcripts, questions and retrieved passages. Recording is opt-in. The first-run screen explains both transfers.

Live, an Android foreground service takes microphone audio with speakerphone on. VoiceGuard runs in ONNX Runtime on the CPU. For an Unsaved person, Sarvam streams a transcript. Local rules find suspicious words and Gemini 3.5 Flash-Lite checks whether the other party said them. Saved contacts get only the voice check by default. An AI voice alone rates Be careful. Likely scam requires a strong sign, such as a request for a PIN. Only Likely scam lasting five seconds triggers an Emergency contact SMS. The OTP shield is a separate local warning. It never forwards the code.

After the call, a job queues the dialer recording for Sarvam Batch, which labels speakers. We group turns into timestamped passages. Gemini 3.8 Flash generates a digest with English rewrites, a recap and Promises. Embedding 2 supplies the search vectors.

Ask runs a tool loop with Gemini 3.8 Flash. It can call get_contact, search_calls and get_clip over up to four rounds. On the phone, search_calls combines FTS5 keyword hits and sqlite-vec nearest neighbours by reciprocal rank fusion. The agent gets ranked passages back. The app checks each [[p:ID]] against the returned passage IDs and hides uncited answers. With audio available, the user can replay a Proof clip. Tasks, events and messages stay on draft cards until the user confirms them.

SQLite3MultipleCiphers encrypts Memory on the phone. Android Keystore protects the database key. Audio files live separately in app-private storage. The sqlite-vec integration and speakerphone capture still need device testing. Without a network, the voice check, Caller brief and keyword search remain available.

Design sources include FINAL_PLAN.md §§1–5 and 8, ADR-0003 through ADR-0008, GLOSSARY.md and docs/architecture/callsathi-architecture-dark.png.`)
}
{
 const s=build('Evaluation')
 tag(s,'VoiceGuard  ·  On-phone int8',79,53,776,54,29,{color:W,charSpacing:.6})
 img(s,'count',70,116,485)
 txt(s,'team clones\ncaught',572,138,297,165,44,{bold:true,wrap:true})
 img(s,'clones',78,349,760)
 tag(s,'5.42% EER  ·  332 clips',79,451,773,63,38,{color:W,charSpacing:0})
 txt(s,'Clone tests in English and Hindi only',80,518,785,46,29,{color:'C1C1C1'})
 line(s,80,592,839,592,false,L,1.1)
 tag(s,'Full trained model  ·  fp32 on a computer',79,613,790,52,25,{color:'C1C1C1',charSpacing:0})
 tag(s,'2.97% EER  ·  0.996 ROC-AUC',79,666,780,58,34,{color:W,charSpacing:0})
 txt(s,'3,733 held-out clips',80,722,780,45,26,{color:'C1C1C1'})
 line(s,887,67,887,762,false,L,1.2)
 tag(s,'ON THE PHONE',936,54,420,48,24,{color:A})
 const tech=(name,x,y)=>img(s,'logo_'+name,x,y,59)
 const stack=(name,x,y,width=245)=>txt(s,name,x,y,width,59,24,{bold:true})
 tech('flutter',936,133);tech('dart',1004,133);stack('Flutter/Dart',1077,133,155)
 tech('kotlin',1240,133);stack('Kotlin',1311,133,204)
 tech('onnxruntime',936,221);stack('ONNX Runtime',1012,221,212)
 tech('sqlite',1240,221);stack('SQLite + sqlite-vec',1311,221,234)
 tech('qualcomm',936,309)
 txt(s,'VoiceGuard runs on the CPU today.\nWe’re aiming for the Hexagon NPU via QNN.',1012,296,530,85,24,{wrap:true})
 tag(s,'CLOUD APIs',936,430,570,46,24,{color:A})
 tech('sarvam',936,504);stack('Sarvam',1012,504,205)
 tech('gemini',1240,504);stack('Gemini',1311,504,217)
 line(s,936,592,1520,592,false,L,1.1)
 tag(s,'Estimated API cost  ·  Jan 2027',936,613,599,52,25,{color:'C1C1C1',charSpacing:0})
 txt(s,'₹390/day',934,676,288,86,54,{bold:true})
 txt(s,'for 100 calls',1215,689,310,70,31)
 fill(s,'team','Team daemon')
 fill(s,'members','Hashim Bhagad     ·     Asad Ali Khan     ·     Ratnesh Gandhi')
 notes(s,'count',`VoiceGuard’s on-phone int8 build caught 13 of 16 voice clones our team made and missed three. It measured 5.42% equal error rate (EER) on a paired 332-clip test set. The highlighted waveforms show how many clones the model caught. They do not represent individual recordings. These are clip benchmarks. We have yet to measure performance on live speakerphone calls.

Separately, the full trained fp32 model on a computer scored 2.97% EER and 0.996 ROC-AUC on 3,733 held-out clips. The training languages were English, Hindi, Marathi, Tamil and Bengali. Clone detection has been tested only in English and Hindi.

Flutter and Dart run the app. Kotlin handles Android call screening. Accessibility supports microphone capture. Android overlays, SMS and a home widget provide the live Trust check, alerts and open Promises. VoiceGuard runs on the CPU today. We are aiming for the Hexagon NPU via Qualcomm QNN. That requires a new fixed-shape export and profiling on the iQOO 16.

The estimated ₹390 per day covers 100 three-minute calls, 30 streamed live, plus 20 questions, at the January 2027 API prices assumed in FINAL_PLAN.md §8. This is a forecast for Sarvam and Gemini usage.

Sources for both builds are callsathi/BRAND.md, Writing, and callsathi/docs/planning/FINAL_PLAN.md §§1 and 8. The underlying results are in voice-guard-hashim/README.md, lines 86–106 and 198. Model card https://huggingface.co/Hashim-Bhagad/voiceguard-xlsr-aasist-indic

Our team fine-tuned VoiceGuard before the event using Meta XLS-R and Clova AI AASIST. Current weights are CC-BY-NC-4.0. Commercial use would require retraining on commercially licensed data. The app screens are concepts for the hackathon build.

Our iQOO 16 demo will put both calls to the test. Can the shopkeeper catch the suspicious payment request in time and replay the genuine promise on Friday?`)
}
async function write(){await p.writeFile({fileName:dest});await applyTheme(dest,THEME)}
write().catch(err=>{console.error(err);process.exitCode=1})
