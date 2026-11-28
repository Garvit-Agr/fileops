#!/usr/bin/env python3
"""Writes Tests/samples/deck.pptx: a hand-built deck exercising the PPTX renderer
(theme colours, master decoration, inherited placeholders, bullets, shapes, picture,
table, rotated text and a group). Standard library only."""
import sys, zipfile, os

out_dir = sys.argv[1] if len(sys.argv) > 1 else "Tests/samples"
photo = os.path.join(out_dir, "photo.jpg")
NS = ('xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" '
      'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" '
      'xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"')
E = 12700  # EMU per point
W, H = 960, 540

def xfrm(x, y, w, h, rot=0):
    r = f' rot="{rot*60000}"' if rot else ""
    return f'<a:xfrm{r}><a:off x="{x*E}" y="{y*E}"/><a:ext cx="{w*E}" cy="{h*E}"/></a:xfrm>'

def grp_root(body):
    return ('<p:cSld><p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>'
            '<p:grpSpPr/>' + body + '</p:spTree></p:cSld>')

def sp(i, name, geom, x, y, w, h, fill=None, line=None, text="", ph=None, size=None, color=None, rot=0, bullets=False, algn=None, anchor=None):
    nvpr = f'<p:nvPr><p:ph type="{ph[0]}" idx="{ph[1]}"/></p:nvPr>' if ph else '<p:nvPr/>'
    sppr = ""
    if x is not None:
        sppr += xfrm(x, y, w, h, rot) + f'<a:prstGeom prst="{geom}"><a:avLst/></a:prstGeom>'
    if fill: sppr += f'<a:solidFill>{fill}</a:solidFill>'
    if line: sppr += f'<a:ln w="{line[1]*E}"><a:solidFill>{line[0]}</a:solidFill></a:ln>'
    tx = ""
    if text is not None and text != "":
        paras = ""
        for t in text.split("\n"):
            rpr = (f' sz="{size*100}"' if size else "")
            fillc = f'<a:solidFill>{color}</a:solidFill>' if color else ""
            ppr = ""
            if bullets: ppr += '<a:buChar char="•"/>'
            ppr_attr = f' algn="{algn}"' if algn else ""
            paras += f'<a:p><a:pPr{ppr_attr}>{ppr}</a:pPr><a:r><a:rPr lang="en-US"{rpr}>{fillc}</a:rPr><a:t>{t}</a:t></a:r></a:p>'
        anc = f' anchor="{anchor}"' if anchor else ""
        tx = f'<p:txBody><a:bodyPr{anc}/><a:lstStyle/>{paras}</p:txBody>'
    return (f'<p:sp><p:nvSpPr><p:cNvPr id="{i}" name="{name}"/><p:cNvSpPr/>{nvpr}</p:nvSpPr>'
            f'<p:spPr>{sppr}</p:spPr>{tx}</p:sp>')

srgb = lambda v: f'<a:srgbClr val="{v}"/>'
scheme = lambda v, mod=None: f'<a:schemeClr val="{v}">' + (f'<a:lumMod val="{mod}"/>' if mod else "") + '</a:schemeClr>'

theme = ('<?xml version="1.0" encoding="UTF-8" standalone="yes"?><a:theme xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" name="T"><a:themeElements>'
         '<a:clrScheme name="T"><a:dk1><a:srgbClr val="1A1A1A"/></a:dk1><a:lt1><a:srgbClr val="FFFFFF"/></a:lt1><a:dk2><a:srgbClr val="203040"/></a:dk2>'
         '<a:lt2><a:srgbClr val="F2F2F2"/></a:lt2><a:accent1><a:srgbClr val="2E86AB"/></a:accent1><a:accent2><a:srgbClr val="F18F01"/></a:accent2>'
         '<a:accent3><a:srgbClr val="C73E1D"/></a:accent3><a:accent4><a:srgbClr val="3B1F2B"/></a:accent4><a:accent5><a:srgbClr val="6A994E"/></a:accent5>'
         '<a:accent6><a:srgbClr val="A23B72"/></a:accent6><a:hlink><a:srgbClr val="0563C1"/></a:hlink><a:folHlink><a:srgbClr val="954F72"/></a:folHlink></a:clrScheme>'
         '<a:fontScheme name="T"><a:majorFont><a:latin typeface="Avenir Next"/><a:ea typeface=""/><a:cs typeface=""/></a:majorFont>'
         '<a:minorFont><a:latin typeface="Helvetica Neue"/><a:ea typeface=""/><a:cs typeface=""/></a:minorFont></a:fontScheme>'
         '<a:fmtScheme name="T"><a:fillStyleLst><a:solidFill><a:schemeClr val="phClr"/></a:solidFill><a:solidFill><a:schemeClr val="phClr"/></a:solidFill><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:fillStyleLst>'
         '<a:lnStyleLst><a:ln w="9525"><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:ln><a:ln w="9525"><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:ln><a:ln w="9525"><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:ln></a:lnStyleLst>'
         '<a:effectStyleLst><a:effectStyle><a:effectLst/></a:effectStyle><a:effectStyle><a:effectLst/></a:effectStyle><a:effectStyle><a:effectLst/></a:effectStyle></a:effectStyleLst>'
         '<a:bgFillStyleLst><a:solidFill><a:schemeClr val="phClr"/></a:solidFill><a:solidFill><a:schemeClr val="phClr"/></a:solidFill><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:bgFillStyleLst></a:fmtScheme>'
         '</a:themeElements></a:theme>')

master_shapes = (sp(2, "Accent bar", "rect", 0, 520, W, 20, fill=scheme("accent1")) +
                 sp(3, "Title", "rect", 48, 30, 864, 80, ph=("title", 0), text="") +
                 sp(4, "Body", "rect", 48, 130, 864, 360, ph=("body", 1), text=""))
master = (f'<?xml version="1.0" encoding="UTF-8" standalone="yes"?><p:sldMaster {NS}>' +
          '<p:cSld><p:bg><p:bgPr><a:solidFill>' + scheme("lt2") + '</a:solidFill><a:effectLst/></p:bgPr></p:bg>' +
          grp_root(master_shapes)[len('<p:cSld>'):] +
          '<p:clrMap bg1="lt1" tx1="dk1" bg2="lt2" tx2="dk2" accent1="accent1" accent2="accent2" accent3="accent3" accent4="accent4" accent5="accent5" accent6="accent6" hlink="hlink" folHlink="folHlink"/>'
          '<p:sldLayoutIdLst><p:sldLayoutId id="2147483649" r:id="rId1"/></p:sldLayoutIdLst></p:sldMaster>')
layout = (f'<?xml version="1.0" encoding="UTF-8" standalone="yes"?><p:sldLayout {NS} type="obj">' +
          grp_root(sp(2, "Title", "rect", 48, 30, 864, 80, ph=("title", 0), text="") + sp(3, "Body", "rect", 48, 130, 500, 360, ph=("body", 1), text="")) +
          '<p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sldLayout>')

slide1 = (f'<?xml version="1.0" encoding="UTF-8" standalone="yes"?><p:sld {NS}>' +
          grp_root(sp(2, "Title", None, None, None, None, None, ph=("title", 0), text="Quarterly Review", size=44) +
                   sp(3, "Body", None, None, None, None, None, ph=("body", 1), text="Revenue up 12 percent\nTwo new offices\nRenderer test deck", bullets=True, size=22) +
                   sp(4, "Badge", "ellipse", 640, 200, 220, 220, fill=scheme("accent2"), text="2026", size=40, color=srgb("FFFFFF"), algn="ctr", anchor="ctr") +
                   sp(5, "Tilted", "rect", 600, 440, 260, 40, text="Rotated note", size=18, color=scheme("accent3"), rot=-8)) +
          '<p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sld>')

table = ('<p:graphicFrame><p:nvGraphicFramePr><p:cNvPr id="6" name="Table"/><p:cNvGraphicFramePr/><p:nvPr/></p:nvGraphicFramePr>'
         f'<p:xfrm><a:off x="{48*E}" y="{300*E}"/><a:ext cx="{420*E}" cy="{120*E}"/></p:xfrm>'
         '<a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/table"><a:tbl><a:tblGrid>'
         + "".join(f'<a:gridCol w="{140*E}"/>' for _ in range(3)) + '</a:tblGrid>')
for r, row in enumerate([["Region", "Q2", "Q3"], ["North", "1200", "1350"], ["South", "980", "1105"]]):
    table += f'<a:tr h="{40*E}">' + "".join(f'<a:tc><a:txBody><a:bodyPr/><a:lstStyle/><a:p><a:r><a:rPr lang="en-US" sz="1600"/><a:t>{c}</a:t></a:r></a:p></a:txBody><a:tcPr/></a:tc>' for c in row) + '</a:tr>'
table += '</a:tbl></a:graphicData></a:graphic></p:graphicFrame>'
pic = ('<p:pic><p:nvPicPr><p:cNvPr id="7" name="Photo"/><p:cNvPicPr/><p:nvPr/></p:nvPicPr><p:blipFill><a:blip r:embed="rId2"/><a:stretch><a:fillRect/></a:stretch></p:blipFill>'
       f'<p:spPr>{xfrm(560, 140, 360, 240)}<a:prstGeom prst="rect"><a:avLst/></a:prstGeom></p:spPr></p:pic>')
group = ('<p:grpSp><p:nvGrpSpPr><p:cNvPr id="8" name="Group"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>'
         f'<p:grpSpPr><a:xfrm><a:off x="{560*E}" y="{400*E}"/><a:ext cx="{200*E}" cy="{100*E}"/><a:chOff x="0" y="0"/><a:chExt cx="{400*E}" cy="{200*E}"/></a:xfrm></p:grpSpPr>'
         + sp(9, "G1", "rect", 0, 0, 180, 180, fill=scheme("accent5")) + sp(10, "G2", "triangle", 220, 0, 180, 180, fill=scheme("accent6")) + '</p:grpSp>')
slide2 = (f'<?xml version="1.0" encoding="UTF-8" standalone="yes"?><p:sld {NS}>' +
          grp_root(sp(2, "Title", None, None, None, None, None, ph=("title", 0), text="Figures") +
                   sp(3, "Text", "roundRect", 48, 140, 460, 120, fill=scheme("accent1", 75000), text="Shapes, tables and pictures", size=24, color=srgb("FFFFFF"), anchor="ctr", algn="ctr") +
                   table + pic + group) +
          '<p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sld>')

rels = lambda items: ('<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">' +
                      "".join(f'<Relationship Id="{i}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/{t}" Target="{g}"/>' for i, t, g in items) + '</Relationships>')
ct = ('<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
      '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/>'
      '<Default Extension="jpg" ContentType="image/jpeg"/>'
      '<Override PartName="/ppt/presentation.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.presentation.main+xml"/>'
      '<Override PartName="/ppt/slideMasters/slideMaster1.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slideMaster+xml"/>'
      '<Override PartName="/ppt/slideLayouts/slideLayout1.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slideLayout+xml"/>'
      '<Override PartName="/ppt/theme/theme1.xml" ContentType="application/vnd.openxmlformats-officedocument.theme+xml"/>'
      '<Override PartName="/ppt/slides/slide1.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slide+xml"/>'
      '<Override PartName="/ppt/slides/slide2.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slide+xml"/></Types>')
pres = (f'<?xml version="1.0" encoding="UTF-8" standalone="yes"?><p:presentation {NS}><p:sldMasterIdLst><p:sldMasterId id="2147483648" r:id="rId1"/></p:sldMasterIdLst>'
        '<p:sldIdLst><p:sldId id="256" r:id="rId3"/><p:sldId id="257" r:id="rId4"/></p:sldIdLst>'
        f'<p:sldSz cx="{W*E}" cy="{H*E}"/><p:notesSz cx="6858000" cy="9144000"/></p:presentation>')

with zipfile.ZipFile(os.path.join(out_dir, "deck.pptx"), "w", zipfile.ZIP_DEFLATED) as z:
    z.writestr("[Content_Types].xml", ct)
    z.writestr("_rels/.rels", rels([("rId1", "officeDocument", "ppt/presentation.xml")]))
    z.writestr("ppt/presentation.xml", pres)
    z.writestr("ppt/_rels/presentation.xml.rels", rels([("rId1", "slideMaster", "slideMasters/slideMaster1.xml"), ("rId2", "theme", "theme/theme1.xml"),
                                                       ("rId3", "slide", "slides/slide1.xml"), ("rId4", "slide", "slides/slide2.xml")]))
    z.writestr("ppt/theme/theme1.xml", theme)
    z.writestr("ppt/slideMasters/slideMaster1.xml", master)
    z.writestr("ppt/slideMasters/_rels/slideMaster1.xml.rels", rels([("rId1", "slideLayout", "../slideLayouts/slideLayout1.xml"), ("rId2", "theme", "../theme/theme1.xml")]))
    z.writestr("ppt/slideLayouts/slideLayout1.xml", layout)
    z.writestr("ppt/slideLayouts/_rels/slideLayout1.xml.rels", rels([("rId1", "slideMaster", "../slideMasters/slideMaster1.xml")]))
    z.writestr("ppt/slides/slide1.xml", slide1)
    z.writestr("ppt/slides/_rels/slide1.xml.rels", rels([("rId1", "slideLayout", "../slideLayouts/slideLayout1.xml")]))
    z.writestr("ppt/slides/slide2.xml", slide2)
    z.writestr("ppt/slides/_rels/slide2.xml.rels", rels([("rId1", "slideLayout", "../slideLayouts/slideLayout1.xml"), ("rId2", "image", "../media/photo.jpg")]))
    z.write(photo, "ppt/media/photo.jpg")
print("wrote", os.path.join(out_dir, "deck.pptx"))
