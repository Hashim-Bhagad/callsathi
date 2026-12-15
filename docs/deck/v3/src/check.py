"""Check the OOXML deck, including words in graphic assets and layout wordmarks."""
from lxml import etree as ET
from zipfile import ZipFile
from pathlib import Path
import re
base=Path(__file__).resolve().parents[1]
ns={'p':'http://schemas.openxmlformats.org/presentationml/2006/main','a':'http://schemas.openxmlformats.org/drawingml/2006/main'}
with ZipFile(base/'CallSathi-daemon-v3.pptx') as z:
    assert len([x for x in z.namelist() if re.fullmatch(r'ppt/slides/slide\d+\.xml',x)])==7
    assert len([x for x in z.namelist() if x.endswith('.fntdata')])==3
    for i,headline in enumerate(['cover','payment','pitch','check','dispute','system','count'],1):
        s=ET.fromstring(z.read(f'ppt/slides/slide{i}.xml'))
        notes=ET.fromstring(z.read(f'ppt/notesSlides/notesSlide{i}.xml'))
        get=lambda e,expr:e.xpath(expr,namespaces=ns)
        pictures={k.get('name'):k.get('descr') for k in get(s,'//p:pic/p:nvPicPr/p:cNvPr')}
        assert pictures[headline] in ' '.join(get(notes,'//a:t/text()'))
        words=get(s,'//a:t/text()')+[pictures[headline]]
        # Count each masked number once, ignoring standalone punctuation and operators.
        if i==1:words+=['CallSathi','Incoming call +91•••••••417 Number not saved']
        if i==4:words+=[pictures['live'].replace('Call from +91 ••••• ••417.','+91•••••••417')]
        line=' '.join(words)
        assert '—' not in line
        count=sum(bool(re.search(r'\w',word)) for word in line.split())
        print(i,count,' '.join(line.split()))
        if i<=5:assert count<=27
        for t in get(s,'//a:xfrm'):
            o=get(t,'a:off')[0]; e=get(t,'a:ext')[0]
            for dim in 'xy':
                pos=int(o.get(dim));length=int(e.get('c'+dim))
                assert pos>=0 and pos+length<={'x':12192000,'y':6858000}[dim]+1
        if i>=6:
            sizes=[int(v)/100 for v in get(s,'//a:rPr/@sz')]
            print(f'  Minimum explicit label size is {min(sizes):g} pt')
            assert min(sizes)>=12
        if i==7:
            assert len([k for k in pictures if k.startswith('logo_')])==8
    # The only stack marks in the deck are the intact supplied logo PNGs.
    media={z.read(n) for n in z.namelist() if n.startswith('ppt/media/') and n.endswith('.png')}
    logos=list((base/'src/assets').glob('logo_*.png'))
    assert len(logos)==8
    for logo in logos:
        assert logo.read_bytes() in media,logo.name
