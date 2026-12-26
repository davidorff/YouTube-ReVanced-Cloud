#!/usr/bin/env python3
"""Report-only DEX/resource inspection for YouTube 21.39.525 player UI regressions."""
from __future__ import annotations
import argparse, json, re, xml.etree.ElementTree as ET
from dataclasses import dataclass
from pathlib import Path

CLASS_RE = re.compile(r"^\.class\s+.*?\s+(L[^\s]+;)")
METHOD_RE = re.compile(r"^\.method\s+(.*?)\s+([^\s(]+)(\(.*)$")
FIELD_RE = re.compile(r"L[^;\s]+/R\$(id|layout|string|dimen);->([A-Za-z0-9_]+):I")
CONST_RE = re.compile(r"^\s*const(?:/\d+|/high16)?\s+[vp]\d+,\s+(0x[0-9a-fA-F]+|-?\d+)\s*$")
STR_RE = re.compile(r'^\s*const-string(?:/jumbo)?\s+[vp]\d+,\s*"((?:\\.|[^"])*)"\s*$')
ENGAGEMENT = "EngagementPanelController: cannot show EngagementPanel before EngagementPanelController.init() has been called."
KEY = re.compile(r"(related.?video|related.?endscreen|endscreen.?results|more.?videos|playlist|engagement.?panel|player.?popup|miniplayer|floaty.?bar|floaty_(play|close|title))", re.I)
TEXT_KEY = re.compile(r"(more videos|related videos|playlist|engagement panel|related.?endscreen)", re.I)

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
    @property
    def signature(self):
        return f"{self.owner}->{self.name}{self.descriptor}"

def load_public(root):
    by_id, rows = {}, []
    for p in sorted(root.glob("res/values*/public.xml")):
        try: doc = ET.parse(p)
        except (OSError, ET.ParseError): continue
        for e in doc.getroot().iter("public"):
            try: rid = int(e.attrib.get("id", ""), 16)
            except ValueError: continue
            typ, name = e.attrib.get("type", ""), e.attrib.get("name", "")
            if not name: continue
            value = f"{typ}/{name}"
            by_id.setdefault(rid, set()).add(value)
            if KEY.search(name): rows.append({"id": f"0x{rid:08x}", "resource": value})
    return by_id, rows

def parse_methods(root, by_id):
    out = []
    for p in sorted(root.glob("smali*/**/*.smali")):
        try: lines = p.read_text(encoding="utf-8", errors="replace").splitlines()
        except OSError: continue
        owner = next((m.group(1) for line in lines if (m := CLASS_RE.match(line))), "UNKNOWN")
        i = 0
        while i < len(lines):
            m = METHOD_RE.match(lines[i])
            if not m: i += 1; continue
            flags, name, desc = m.group(1).split(), m.group(2), m.group(3)
            end = i + 1
            while end < len(lines) and lines[end].strip() != ".end method": end += 1
            body = lines[i:min(end+1, len(lines))]
            resources, strings = set(), set()
            for line in body:
                resources.update(f"{k}/{v}" for k,v in FIELD_RE.findall(line))
                cm = CONST_RE.match(line)
                if cm:
                    try: resources.update(by_id.get(int(cm.group(1),0), set()))
                    except ValueError: pass
                sm = STR_RE.match(line)
                if sm:
                    raw = '"' + sm.group(1).replace("\\'", "'") + '"'
                    try: strings.add(json.loads(raw))
                    except Exception: strings.add(sm.group(1))
            out.append(Method(owner,str(p.relative_to(root)),flags,name,desc,body,sorted(resources),sorted(strings)))
            i = end + 1
    return out

def find_strings(root):
    rows=[]
    for p in sorted(root.glob("res/values*/strings.xml")):
        try: doc=ET.parse(p)
        except (OSError,ET.ParseError): continue
        for e in doc.getroot().iter("string"):
            name=e.attrib.get("name",""); value="".join(e.itertext()).strip()
            if TEXT_KEY.search(name) or TEXT_KEY.search(value):
                rows.append({"name":name,"value":value[:240],"source":str(p.relative_to(root))})
    return rows

def find_layouts(root):
    rows=[]
    for p in sorted(root.glob("res/layout*/*.xml")):
        if not KEY.search(p.stem): continue
        try: doc=ET.parse(p)
        except (OSError,ET.ParseError): continue
        views=[]
        for e in doc.getroot().iter():
            attrs=e.attrib
            vid=next((v for k,v in attrs.items() if k.endswith("}id") or k=="android:id"),"")
            vis=next((v for k,v in attrs.items() if k.endswith("}visibility")), "")
            if vid or vis: views.append({"tag":e.tag,"id":vid,"visibility":vis})
        rows.append({"path":str(p.relative_to(root)),"root":doc.getroot().tag,"views":views[:100]})
    return rows

def summarize(m):
    return {"signature":m.signature,"path":m.path,"flags":m.flags,
            "resources":m.resources,"strings":m.strings[:40],"body":m.body[:140]}

def main():
    ap=argparse.ArgumentParser()
    ap.add_argument("--decoded-root",required=True,type=Path)
    ap.add_argument("--output-dir",required=True,type=Path)
    ap.add_argument("--expected-stock-sha256",default="6ee08e8a686dbd006264daa64d49443d7d215127cc6fc5f5039339cd9d13e807")
    a=ap.parse_args(); root=a.decoded_root
    if not root.is_dir() or not list(root.glob("smali*")): raise SystemExit(f"Missing decoded DEX: {root}")
    by_id, resource_rows=load_public(root)
    methods=parse_methods(root,by_id)
    strings=find_strings(root); layouts=find_layouts(root)
    related=[m for m in methods if any(("app_related_endscreen_results" in r or KEY.search(r)) for r in m.resources)]
    engagement=[m for m in methods if ENGAGEMENT in m.strings]
    playlist=[m for m in methods if KEY.search(m.signature) or any(KEY.search(s) for s in m.strings) or any(KEY.search(r) for r in m.resources)]
    parent_owners={m.owner for m in related if any("app_related_endscreen_results" in r for r in m.resources)}
    related_child=[m for m in methods if m.owner in parent_owners and m.name!="<init>" and m.descriptor=="(IZI)V"]
    data={
      "expected_stock_sha256":a.expected_stock_sha256,
      "smali_method_count":len(methods),
      "related_public_resources":resource_rows[:400],
      "related_playlist_string_resources":strings[:400],
      "related_playlist_layouts":layouts[:200],
      "related_layout_methods":[summarize(m) for m in related[:60]],
      "engagement_panel_anchor_methods":[summarize(m) for m in engagement[:20]],
      "playlist_related_methods":[summarize(m) for m in playlist[:120]],
      "related_child_methods_signature_IZI":[summarize(m) for m in related_child[:30]],
      "notes":{
        "related_overlay":"Compare the actual 21.39.525 UI and method owner with legacy app_related_endscreen_results; matching a patch fingerprint alone does not prove it controls the requested bottom-right More videos overlay.",
        "playlist_panel":"Inspect the exact EngagementPanel controller and caller parameter semantics, especially p4, before changing its blocking condition.",
        "miniplayer":"Use decoded floaty_bar_controls layout/parent dimensions and clipping hierarchy before changing ViewGroup bounds."
      }
    }
    a.output_dir.mkdir(parents=True,exist_ok=True)
    jp=a.output_dir/"v9994-player-ui-dex-probe.json"; mp=a.output_dir/"v9994-player-ui-dex-probe.md"
    jp.write_text(json.dumps(data,indent=2,ensure_ascii=False),encoding="utf-8")
    md=["# YouTube 21.39.525 v9994 player UI DEX probe","",
        f"Expected stock SHA-256: {a.expected_stock_sha256}",
        f"Parsed smali methods: {len(methods)}","","## Related/playlist public resources"]
    md += [f"- {x['resource']} ({x['id']})" for x in resource_rows[:200]] or ["- none"]
    md += ["","## Related/playlist string resources"]
    md += [f"- {x['name']}: {x['value']}" for x in strings[:200]] or ["- none"]
    md += ["","## Related/playlist layouts"]
    md += [f"- {x['path']} root={x['root']}" for x in layouts[:200]] or ["- none"]
    for title,key in [("Related layout methods","related_layout_methods"),("EngagementPanel anchor","engagement_panel_anchor_methods"),("Playlist/related methods","playlist_related_methods"),("Related child signature (I,Z,I)","related_child_methods_signature_IZI")]:
      md += ["",f"## {title}"]
      for m in data[key]:
        md += ["",m["signature"],f"Smali: {m['path']}",
               "Resources: "+", ".join(m["resources"]),
               "Strings: "+", ".join(m["strings"][:16]),"","    "+ "\n    ".join(m["body"])]
      if not data[key]: md.append("- none")
    mp.write_text("\n".join(md)+"\n",encoding="utf-8")
    print(f"PLAYER_UI_DEX_PROBE_METHODS={len(methods)}")
    print(f"PLAYER_UI_DEX_RELATED_RESOURCES={len(resource_rows)}")
    print(f"PLAYER_UI_DEX_RELATED_STRINGS={len(strings)}")
    print(f"PLAYER_UI_DEX_RELATED_LAYOUTS={len(layouts)}")
    print(f"PLAYER_UI_DEX_ENGAGEMENT_ANCHORS={len(engagement)}")
    print(f"PLAYER_UI_DEX_PROBE_JSON={jp}")
    print(f"PLAYER_UI_DEX_PROBE_MARKDOWN={mp}")
    return 0
if __name__=="__main__":
    raise SystemExit(main())
