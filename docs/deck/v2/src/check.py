"""Check the OOXML deck, including words in graphic assets and layout wordmarks."""
from lxml import etree as ET
from zipfile import ZipFile
from pathlib import Path
import re
base=Path(__file__).resolve().parents[1]
ns={'p':'http://schemas.openxmlformats.org/presentationml/2006/main','a':'http://schemas.openxmlformats.org/drawingml/2006/main'}
with ZipFile(base/'CallSathi-daemon-v2.pptx') as z:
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
        if i!=6:assert count<=27
        for t in get(s,'//a:xfrm'):
            o=get(t,'a:off')[0]; e=get(t,'a:ext')[0]
            for dim in 'xy':
                pos=int(o.get(dim));length=int(e.get('c'+dim))
                assert pos>=0 and pos+length<={'x':12192000,'y':6858000}[dim]+1
