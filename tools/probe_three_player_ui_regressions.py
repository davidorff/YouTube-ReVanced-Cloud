#!/usr/bin/env python3
"""Targeted report-only DEX/resource probe for the three v9994 UI regressions."""
from __future__ import annotations
import argparse, json, re, xml.etree.ElementTree as ET
from dataclasses import dataclass
from pathlib import Path

CLASS_RE = re.compile(r"^\.class\s+.*?\s+(L[^\s]+;)")
METHOD_RE = re.compile(r"^\.method\s+(.*?)\s+([^\s(]+)(\(.*)$")
FIELD_RE = re.compile(r"L[^;\s]+/R\$(id|layout|string|dimen);->([A-Za-z0-9_]+):I")
CONST_RE = re.compile(r"^\s*const(?:/\d+|/high16)?\s+[vp]\d+,\s+(0x[0-9a-fA-F]+|-?\d+)\s*$")
STR_RE = re.compile(r'^\s*const-string(?:/jumbo)?\s+[vp]\d+,\s*"((?:\\.|[^"])*)"\s*$')
INVOKE_RE = re.compile(r"^\s*invoke-[^\s]+\s+\{[^}]*\},\s+(L[^;]+;->[^\s]+)")
PANEL_ANCHOR = "EngagementPanelController: cannot show EngagementPanel before EngagementPanelController.init() has been called."
INTEREST = re.compile(
 r"(app_related|related.?video|related.?endscreen|endscreen|more.?video|floaty_bar|"
 r"floaty_(play|close|title)|miniplayer|playlist_panel|compact_playlist_panel|"
 r"playlist_entry_point|watch.?next|engagement_panel|player_popup|queue)", re.I)
STRING_INTEREST = re.compile(r"(more.?video|related.?video|playlist|watch.?next|queue|engagement.?panel)", re.I)

@dataclass
class Method:
    owner: str
    path: str
    flags: list[str]
    name: str
    descriptor: str
    body: list[str]
    resources: list[str]
    strings: list[str]
    invokes: list[str]
    @property
    def signature(self):
        return f"{self.owner}->{self.name}{self.descriptor}"

def load_public(root):
    by_id, rows = {}, []
    for p in sorted(root.glob("res/values*/public.xml")):
        try: doc=ET.parse(p)
        except (OSError,ET.ParseError): continue
        for e in doc.getroot().iter("public"):
            try: rid=int(e.attrib.get("id",""),16)
            except ValueError: continue
            typ,name=e.attrib.get("type",""),e.attrib.get("name","")
            if not name: continue
            item=f"{typ}/{name}"
            by_id.setdefault(rid,set()).add(item)
            if INTEREST.search(name): rows.append({"id":f"0x{rid:08x}","resource":item})
    return by_id,rows

def parse_methods(root, by_id):
    out=[]
    for p in sorted(root.glob("smali*/**/*.smali")):
        try: lines=p.read_text(encoding="utf-8",errors="replace").splitlines()
        except OSError: continue
        owner=next((m.group(1) for line in lines if (m:=CLASS_RE.match(line))),"UNKNOWN")
        i=0
        while i<len(lines):
            m=METHOD_RE.match(lines[i])
            if not m: i+=1; continue
            flags,name,desc=m.group(1).split(),m.group(2),m.group(3)
            end=i+1
            while end<len(lines) and lines[end].strip()!=".end method": end+=1
            body=lines[i:min(end+1,len(lines))]
            resources,strings,invokes=set(),set(),[]
            for line in body:
                resources.update(f"{k}/{v}" for k,v in FIELD_RE.findall(line))
                cm=CONST_RE.match(line)
                if cm:
                    try: resources.update(by_id.get(int(cm.group(1),0),set()))
                    except ValueError: pass
                sm=STR_RE.match(line)
                if sm:
                    raw='"'+sm.group(1).replace("\\'","'")+'"'
                    try: strings.add(json.loads(raw))
                    except Exception: strings.add(sm.group(1))
                im=INVOKE_RE.match(line)
                if im: invokes.append(im.group(1))
            out.append(Method(owner,str(p.relative_to(root)),flags,name,desc,body,
                              sorted(resources),sorted(strings),invokes))
            i=end+1
    return out

def text_resources(root):
    rows=[]
    for p in [root/"res/values/strings.xml",root/"res/values-en/strings.xml"]:
        if not p.exists(): continue
        try: doc=ET.parse(p)
        except (OSError,ET.ParseError): continue
        for e in doc.getroot().iter("string"):
            name=e.attrib.get("name",""); value="".join(e.itertext()).strip()
            if STRING_INTEREST.search(name) or STRING_INTEREST.search(value):
                rows.append({"name":name,"value":value[:300],"source":str(p.relative_to(root))})
    return rows

def layout_rows(root):
    rows=[]
    for p in sorted(root.glob("res/layout*/*.xml")):
        if not INTEREST.search(p.stem): continue
        try: doc=ET.parse(p)
        except (OSError,ET.ParseError): continue
        views=[]
        for e in doc.getroot().iter():
            attrs=dict(e.attrib)
            if attrs:
                views.append({"tag":e.tag,"attributes":attrs})
        raw=p.read_text(encoding="utf-8",errors="replace")
        rows.append({"path":str(p.relative_to(root)),"root":doc.getroot().tag,
                     "views":views[:160],"xml":raw[:30000]})
    return rows

def summary(m, body_limit=500):
    return {"signature":m.signature,"path":m.path,"flags":m.flags,
            "resources":m.resources,"strings":m.strings[:80],
            "invokes":m.invokes[:100],"body":m.body[:body_limit],
            "body_truncated":len(m.body)>body_limit}

def main():
    ap=argparse.ArgumentParser()
    ap.add_argument("--decoded-root",required=True,type=Path)
    ap.add_argument("--output-dir",required=True,type=Path)
    ap.add_argument("--expected-stock-sha256",default="6ee08e8a686dbd006264daa64d49443d7d215127cc6fc5f5039339cd9d13e807")
    a=ap.parse_args(); root=a.decoded_root
    if not root.is_dir() or not list(root.glob("smali*")): raise SystemExit(f"Missing decoded DEX: {root}")
    by_id,public=load_public(root); methods=parse_methods(root,by_id)
    strings=text_resources(root); layouts=layout_rows(root)
    related_parents=[m for m in methods if any("app_related_endscreen_results" in r for r in m.resources)]
    related_owners={m.owner for m in related_parents}
    related_class_methods=[m for m in methods if m.owner in related_owners]
    related_children=[m for m in related_class_methods if m.descriptor=="(IZI)V"]
    related_child_sigs={m.signature for m in related_children}
    related_child_callers=[m for m in methods if any(s in inv for s in related_child_sigs for inv in m.invokes)]
    floaty_methods=[m for m in methods if any(("floaty_bar" in r or "floaty_play_pause_button" in r or "floaty_close_button" in r) for r in m.resources)]
    playlist_layout_methods=[m for m in methods if any(("playlist_panel" in r or "compact_playlist_panel" in r or "playlist_entry_point" in r) for r in m.resources)]
    playlist_owners={m.owner for m in playlist_layout_methods}
    playlist_class_methods=[m for m in methods if m.owner in playlist_owners]
    engagement=[m for m in methods if PANEL_ANCHOR in m.strings]
    engagement_owners={m.owner for m in engagement}
    engagement_callers=[m for m in methods if any("->U(Lbcxo;Lajrj;ZZ)Lajrl;" in inv for inv in m.invokes)]
    string_methods=[m for m in methods if any(STRING_INTEREST.search(s) for s in m.strings)]
    panel_id_candidates=[]
    for m in string_methods:
        for s in m.strings:
            if STRING_INTEREST.search(s):
                panel_id_candidates.append({"signature":m.signature,"value":s})
    # Specific control-flow facts around the two incoming booleans of the current
    # EngagementPanel controller method, with the complete decoded method body.
    data={
      "expected_stock_sha256":a.expected_stock_sha256,
      "smali_method_count":len(methods),
      "related_public_resources":public,
      "related_playlist_string_resources":strings,
      "related_playlist_layouts":layouts,
      "related_parent_methods":[summary(m,900) for m in related_parents],
      "related_parent_class_methods":[summary(m,450) for m in related_class_methods[:80]],
      "related_child_methods_signature_IZI":[summary(m,450) for m in related_children],
      "related_child_callers":[summary(m,220) for m in related_child_callers[:80]],
      "floaty_bar_layout_methods":[summary(m,350) for m in floaty_methods[:100]],
      "playlist_panel_layout_methods":[summary(m,350) for m in playlist_layout_methods[:160]],
      "playlist_panel_class_methods":[summary(m,350) for m in playlist_class_methods[:120]],
      "engagement_panel_anchor_methods":[summary(m,8000) for m in engagement],
      "engagement_panel_U_callers":[summary(m,1200) for m in engagement_callers[:100]],
      "engagement_panel_wrapper_view_accessors":[summary(m,600) for m in methods if m.owner=="Lajrl;" and m.descriptor.endswith(")Landroid/view/View;")],
      "playlist_view_controller_callers":[summary(m,1200) for m in methods if any(re.match(r"Lq(?:xx|xf|xs);->", inv) for inv in m.invokes)][:300],
      "engagement_show_callers":[summary(m,1200) for m in methods if any(re.match(r"Lajrz;->(?:e|f|E)\(", inv) for inv in m.invokes)][:200],
      "playlist_related_string_method_candidates":panel_id_candidates[:1000],
      "notes":{
       "miniplayer":"Inspect floaty_bar_controls.xml including actual layout_width/layout_height/gravity attributes and which parent clips descendants. Source must not infer layout from screen width alone.",
       "related_video":"The app_related_endscreen_results target is a RecyclerView resource; compare the exact bottom-right More videos UI with this owner and its (I,Z,I) child method.",
       "playlist_panel":"The distinct compact_playlist_panel layouts must be traced to their panel-open call path. Do not assume all playlist panels go through the same EngagementPanel boolean p4 gate."
      }
    }
    a.output_dir.mkdir(parents=True,exist_ok=True)
    jp=a.output_dir/"v9994-player-ui-targeted-dex-probe.json"
    mp=a.output_dir/"v9994-player-ui-targeted-dex-probe.md"
    jp.write_text(json.dumps(data,indent=2,ensure_ascii=False),encoding="utf-8")
    md=["# YouTube 21.39.525 targeted v9994 player UI DEX probe",
        f"Expected stock SHA-256: {a.expected_stock_sha256}",
        f"Parsed methods: {len(methods)}","","## Key resources"]
    md += [x["resource"]+" "+x["id"] for x in public]
    md += ["","## Text resources"]+[x["name"]+": "+x["value"] for x in strings]
    for x in layouts:
        md += ["", "## LAYOUT "+x["path"], x["xml"]]
    for title,key in [
      ("Related parent methods","related_parent_methods"),
      ("Related class methods","related_parent_class_methods"),
      ("Related child methods with (I,Z,I)","related_child_methods_signature_IZI"),
      ("Related child call sites","related_child_callers"),
      ("Floaty/miniplayer layout callers","floaty_bar_layout_methods"),
      ("Playlist panel layout callers","playlist_panel_layout_methods"),
      ("Playlist panel owner classes","playlist_panel_class_methods"),
      ("EngagementPanel controller anchor","engagement_panel_anchor_methods"),
      ("EngagementPanel controller callers","engagement_panel_U_callers"),
      ("EngagementPanel wrapper View accessors","engagement_panel_wrapper_view_accessors"),
    ]:
      md += ["", "## "+title]
      for m in data[key]:
        md += ["", "### "+m["signature"], "Smali: "+m["path"],
               "Resources: "+", ".join(m["resources"]),
               "Strings: "+", ".join(m["strings"][:30]),
               "Invokes: "+", ".join(m["invokes"][:40]),
               "    "+"\n    ".join(m["body"])]
      if not data[key]: md.append("- none")
    md += ["","## Playlist/related/engagement string candidates"]
    md += [x["signature"]+" => "+x["value"] for x in panel_id_candidates[:1000]]
    mp.write_text("\n".join(md)+"\n",encoding="utf-8")
    print(f"PLAYER_UI_TARGETED_METHODS={len(methods)}")
    print(f"PLAYER_UI_TARGETED_RELATED_PARENT_METHODS={len(related_parents)}")
    print(f"PLAYER_UI_TARGETED_FLOATY_METHODS={len(floaty_methods)}")
    print(f"PLAYER_UI_TARGETED_PLAYLIST_PANEL_METHODS={len(playlist_layout_methods)}")
    print(f"PLAYER_UI_TARGETED_ENGAGEMENT_ANCHORS={len(engagement)}")
    print(f"PLAYER_UI_TARGETED_PANEL_WRAPPER_VIEW_ACCESSORS={sum(1 for m in methods if m.owner=="Lajrl;" and m.descriptor.endswith(")Landroid/view/View;"))}")
    print(f"PLAYER_UI_TARGETED_REPORT_JSON={jp}")
    print(f"PLAYER_UI_TARGETED_REPORT_MARKDOWN={mp}")
    return 0
if __name__=="__main__": raise SystemExit(main())
