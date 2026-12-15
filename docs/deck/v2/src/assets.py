"""Rasterise only the custom art, concept phone screens and LED text in Chromium."""
from pathlib import Path
from playwright.sync_api import sync_playwright
from PIL import Image
import json, re, html
here=Path(__file__).resolve().parent
out=here/'assets'
out.mkdir(exist_ok=True)
art=(here/'art.js').read_text()
fontcss=''.join(f'@font-face{{font-family:"{name}";src:url("fonts/{file}.woff2");font-weight:{weight};}}' for name,file,weight in [
    ('Geist','Geist-Variable','100 900'),('Geist Mono','GeistMono-Variable','100 900'),
    ('Grid','GeistPixel-Grid','400'),('Square','GeistPixel-Square','400')])
css=fontcss+'''
*{box-sizing:border-box;margin:0} body{color:#ededed;background:transparent;font-family:Geist;font-feature-settings:"ss01","cv11","tnum";-webkit-font-smoothing:antialiased}
#shot{display:block;position:relative;width:max-content;overflow:hidden}
.mono{font-family:"Geist Mono";letter-spacing:.06em;font-weight:500}
.phone{position:absolute;background:linear-gradient(117deg,#383838,#9a9a9a 8%,#2b2b2b 15%,#141414 29%,#484848 45%,#a7a7a7 72%,#333 84%);padding:4px;border-radius:78px;box-shadow:0 0 0 2px #323232, 5px 4px 0 3px #111,8px 6px 0 3px #333,20px 26px 34px #000c}
.phone:after{content:'';position:absolute;top:198px;right:-12px;height:140px;width:8px;background:linear-gradient(#888,#252525 4%,#424242 95%,#777);border-radius:3px}
.glass{height:100%;border:12px solid #020202;border-radius:75px;box-shadow:inset 0 0 0 1px #292929;overflow:hidden;position:relative;background:linear-gradient(145deg,#161616 0,#090909 68%)}
.cam{position:absolute;top:16px;left:50%;transform:translateX(-50%);border-radius:50%;border:3px solid #222;background:radial-gradient(circle at 40% 40%,#252525,#000 40%);width:25px;height:25px}
.incoming{width:484px;height:975px;top:66px;left:272px;transform:rotate(10deg)}
.incoming .glass{text-align:center;background:radial-gradient(ellipse at 50% 34%,#2a2108,#10100f 37%,#060606 70%)}
.uihead{color:#bbb;font-size:23px;letter-spacing:.085em}
#avatar{margin:43px auto 20px;display:grid;place-items:center;width:275px;height:275px;border-radius:50%;border:1px solid #53411f;background:#ffb22407}
#avatar canvas{transform:scale(.75)}
.actions{display:flex;align-items:center;justify-content:space-evenly;margin-top:39px}
.action{height:90px;width:90px;border-radius:50%;display:grid;place-items:center;background:#292929}
.action.answer{background:#ffb224}
.live{width:640px;height:1210px;top:42px;left:46px}
.live .glass{background:radial-gradient(circle at 45% 40%,#220f0f,#0c0c0c 53%)}
.overlay{margin:35px 17px 0;padding:31px 30px 19px;border:1px solid #ffffff26;border-radius:20px;background:linear-gradient(#ffffff10,#ffffff09);box-shadow:0 24px 48px -12px #000b,0 2px 8px #0008}
.row{display:flex;align-items:center;gap:18px}
.risk{color:#ff4d4d;font-weight:630;font-size:59px;letter-spacing:-.04em;margin:18px 0 28px}
.reason{font-size:34px;letter-spacing:-.025em;padding:18px 0;border-top:1px solid #ffffff17}
.tile{width:96px;height:96px;border-radius:22px;display:grid;place-items:center;background:#ededed}
.tile img{max-width:70px;max-height:70px;filter:grayscale(1)}
'''
def icon(name,color,size):
    src=(here/'icons'/f'{name}.svg').read_text()
    src=re.sub(r'stroke="#[0-9a-fA-F]+"',f'stroke="{color}"',src)
    if name=='caller':
        src=re.sub(r'<path d="[Mm](?:16 2|22 2)[^>]+/>','',src)
    return src.replace('width="24"',f'width="{size}"').replace('height="24"',f'height="{size}"')
def phone(cls,body):
    return f'<div class="phone {cls}"><div class="glass"><div class="cam"></div>{body}</div></div>'
manifest={}
with sync_playwright() as p:
    browser=p.chromium.launch(args=['--no-sandbox'])
    page=browser.new_page(viewport={'width':2200,'height':1100},device_scale_factor=2)
    page.goto((here/'art.js').as_uri())
    def render(name,body='',script='',alt='',style=''):
        page.set_content(f'<!doctype html><meta charset="UTF-8"><base href="{here.as_uri()}/"><style>{css}</style><div id="shot" style="{html.escape(style)}">{body}</div><script>(()=>{{{art}\nconst host=document.querySelector("#shot");{script}}})();</script>')
        page.evaluate('document.fonts.ready')
        page.locator('#shot').screenshot(path=out/f'{name}.png',omit_background=True)
        manifest[name]=[*Image.open(out/f'{name}.png').size,alt]
    def title(name,lines,size=104,family="Grid"):
        body=''.join(f'<div style="color:{color}">{html.escape(line)}</div>' for line,color in lines)
        if name=='pitch':
            body=f'<div style="text-align:center">{body}</div>'
        render(name,body,alt=' '.join(l[0] for l in lines),style=f'font:400 {size}px/.99 "{family}";letter-spacing:-.022em;white-space:nowrap;padding:.04em .05em .1em 0')
    A='#FFB224';W='#EDEDED'
    title('cover',[('Customer',A),('or scam?',W)],144)
    title('payment',[('“Pay my new UPI ID.”',W)],102)
    title('pitch',[('CallSathi checks the voice',W),('and remembers the deal',A)],97)
    title('check',[('VoiceGuard',W),('checks live audio',W),('on your phone',A)],84)
    title('dispute',[('“I never',W),('said that.”',A)],122)
    title('system',[('Inside CallSathi',W)],96)
    title('count',[('13/16',A)],268,'Square')
    render('faces',script='faces()',style='width:1600px;height:530px',alt='A voice and its synthetic double face each other across a sound wave.')
    render('journey',script='timeline()',style='width:1600px;height:264px',alt='A ringing phone connects to a shield, a calendar and an audio search.')
    render('clones',script='segments()',style='width:1420px;height:150px',alt='Thirteen filled waveforms show the clones caught. Three outlines show the misses.')
    render('clip',script='clip(host)',alt='The playhead marks the quoted line in the Proof clip.')
    body=f'''<div class="mono uihead" style="margin-top:93px">INCOMING CALL</div>
    <div id="avatar"></div><div class="mono" style="font-size:36px;letter-spacing:-.03em">+91 ••••• ••417</div>
    <div style="font-size:30px;margin-top:10px;color:#bfbfbf">Number not saved</div>
    <div id="ringbars" style="margin:29px auto 0;width:245px"></div><div class="actions"><div class="action"><div style="transform:rotate(135deg)">{icon("caller",W,40)}</div></div>
    <div class="action answer">{icon("call","#2A2108",43)}</div></div>'''
    render('incoming','<div id="field"></div>'+phone('incoming',body),script="ringField(document.querySelector('#field'));avatar(document.querySelector('#avatar'));wave(canvas(245,53,document.getElementById('ringbars')),0,245,26,23,6)",style="width:930px;height:900px",alt='Incoming call. +91 ••••• ••417. Number not saved.')
    body=f'''<div style="text-align:center;margin:99px auto 0;font:500 42px Geist Mono;letter-spacing:-.04em">+91 ••••• ••417</div>
      <div id="signal" style="margin:30px auto 0;width:508px"></div>
      <div class="overlay">
      <div class="mono uihead row"><span style="background:#ffb224;width:14px;height:14px"></span>TRUST CHECK</div>
      <div class="row risk">{icon("siren","#ff4d4d",60)}Likely scam</div>
      <div class="row reason">{icon("ring",W,35)}Possible AI voice</div>
      <div class="row reason">{icon("scam",W,35)}Urgent, secret payment</div></div>
      <div class="actions" style="margin-top:40px"><div class="action">{icon("mic",W,42)}</div>
      <div class="action" style="transform:rotate(135deg);background:#ededed">{icon("caller","#050505",45)}</div>
      <div class="action">{icon("live",W,42)}</div></div>'''
    render('live',phone('live',body),script="trust(document.querySelector('#signal'))",style="width:738px;height:900px",alt='Call from +91 ••••• ••417. Trust check. Likely scam. Possible AI voice. Urgent, secret payment.')
    for n in ['android','flutter','gemini','sarvam','sqlite','onnxruntime']:
        img=next((here/'icons').glob(n+'.*'))
        content=f'<img src="icons/{img.name}">'
        if n=='sqlite':
            content=re.sub(r'  <path d="M194.5[^\n]+','',img.read_text()).replace('512 228','201 228').replace('<svg ','<svg style="height:72px;filter:grayscale(1)" ')
        render(n,f'<div class="tile">{content}</div>',alt=n)
    for n in ['mic','ring']:
        render('icon-'+n,icon(n,A,110),style='height:110px;width:110px',alt=n)
    render('play','<svg viewBox="0 0 100 100" width="100" height="100"><circle cx="50" cy="50" r="50" fill="#FFB224"/><path d="M40 29L72 50 40 71Z" fill="#2A2108"/></svg>',style='width:100px;height:100px',alt='Play Proof clip')
    browser.close()
(out/'manifest.json').write_text(json.dumps(manifest,ensure_ascii=False,indent=2)+'\n')
