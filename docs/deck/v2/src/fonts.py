"""Make local static faces for LibreOffice and embed the same faces in PowerPoint."""
import struct,sys,zipfile
from pathlib import Path
from lxml import etree as E
from fontTools.ttLib import TTFont
from fontTools.varLib.instancer import instantiateVariableFont
root=Path(__file__).resolve().parents[1]
temp=root/'.work'
fonts=temp/'fonts'
fonts.mkdir(parents=True,exist_ok=True)
specs=[('Geist','Regular',400),('Geist','Bold',700),('Geist Mono','Regular',500)]
def path(family,style):
    return fonts/(family.replace(' ','')+'-'+style+'.ttf')
def static():
    for family,style,weight in specs:
        f=TTFont(root/'src'/'fonts'/(family.replace(' ','')+'-Variable.woff2'))
        f=instantiateVariableFont(f,{'wght':weight})
        f.flavor=None
        # Match the two PowerPoint family slots, retaining the OFL and copyright records.
        full=family+(' Bold' if style=='Bold' else '')
        names={1:family,2:style,4:full,6:family.replace(' ','')+'-'+style,16:family,17:style}
        for id,n in names.items():
            f['name'].removeNames(nameID=id)
            f['name'].setName(n,id,3,1,0x409)
        f['OS/2'].fsSelection=(f['OS/2'].fsSelection & ~96)|(32 if weight==700 else 64)
        f['head'].macStyle=int(weight==700)
        f.save(path(family,style))
    (temp/'fonts.conf').write_text(f'<fontconfig><dir>{fonts}</dir><cachedir>{temp}/fc</cachedir><include>/etc/fonts/fonts.conf</include></fontconfig>')
def eot(file):
    # EOT v2.0001, uncompressed OpenType data. No subsetting or edit restrictions.
    b=file.read_bytes()
    tt=TTFont(file)
    os2=tt['OS/2']
    assert os2.fsType==0
    data=bytearray(82)
    struct.pack_into('<III',data,4,len(b),0x20001,0)
    data[16:26]=tt.getTableData('OS/2')[32:42]
    struct.pack_into('<BBIHH',data,26,1,0,os2.usWeightClass,0,0x504c)
    struct.pack_into('<7I',data,36,*[getattr(os2,'ulUnicodeRange'+str(i)) for i in range(1,5)],os2.ulCodePageRange1,os2.ulCodePageRange2,tt['head'].checkSumAdjustment)
    for i in (1,2,5,4):
        name=tt['name'].getDebugName(i).encode('utf-16-le')
        data+=struct.pack('<H',len(name))+name+b'\0\0'
    data+=b'\0\0'+b
    struct.pack_into('<I',data,0,len(data))
    return bytes(data)
def embed(file):
    with zipfile.ZipFile(file) as z:parts={x:z.read(x) for x in z.namelist()}
    pns='{http://schemas.openxmlformats.org/presentationml/2006/main}'
    rns='http://schemas.openxmlformats.org/officeDocument/2006/relationships'
    a='ppt/presentation.xml'; b='ppt/_rels/presentation.xml.rels'; d='[Content_Types].xml'
    doc,rels,types=[E.fromstring(parts[x]) for x in (a,b,d)]
    doc.set('embedTrueTypeFonts','1')
    doc.set('saveSubsetFonts','0')
    fl=E.Element(pns+'embeddedFontLst')
    doc.find(pns+'notesSz').addnext(fl)
    entries={}
    for i,(family,style,_) in enumerate(specs,1):
        if family not in entries:
            entries[family]=E.SubElement(fl,pns+'embeddedFont')
            E.SubElement(entries[family],pns+'font',typeface=family,charset='0')
        rid='rIdGeist'+str(i)
        E.SubElement(entries[family],pns+style.lower(),{'{'+rns+'}id':rid})
        target=f'fonts/font{i}.fntdata'
        parts['ppt/'+target]=eot(path(family,style))
        E.SubElement(rels,rels[0].tag,Id=rid,Type=rns+'/font',Target=target)
    E.SubElement(types,'{'+types.nsmap[None]+'}Default',Extension='fntdata',ContentType='application/x-fontdata')
    for name,obj in ((a,doc),(b,rels),(d,types)):
        parts[name]=E.tostring(obj,encoding='UTF-8',xml_declaration=True,standalone=True)
    with zipfile.ZipFile(file,'w',compression=zipfile.ZIP_DEFLATED) as z:
        for name,content in parts.items():z.writestr(name,content)
if __name__=='__main__':
    if len(sys.argv)==1:static()
    else:embed(sys.argv[1])
