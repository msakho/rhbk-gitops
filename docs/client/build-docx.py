#!/usr/bin/env python3
"""Builds the client document (Word) from the Red Hat template, the synthesis and the guide.

    python3 docs/client/build-docx.py TEMPLATE.docx OUTPUT.docx [--client NAME] [--author NAME]

Section 1 of the template (Document Information) is kept. Section 2 is docs/client/synthese.md.
Sections 3 to 13 are docs/base-ha.md (its sections 2 to 12, renumbered; its section 1 is in the
synthesis). Only the Markdown used by these two files is supported: headings, paragraphs, lists,
tables, code blocks, quotes, **bold**, `code` and [links](url).
The template is not modified. Word updates the table of contents when the document is opened.
"""
import argparse, datetime, html, re, sys, zipfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
GUIDE = HERE.parent / "base-ha.md"
SYNTH = HERE / "synthese.md"
TEXT_W = 9360  # usable width of the template page, in twentieths of a point
W = 'xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"'

ap = argparse.ArgumentParser()
ap.add_argument("template"); ap.add_argument("output")
ap.add_argument("--client", default="XXX")
ap.add_argument("--author", default="Red Hat Consulting", help="lines separated by |")
ap.add_argument("--version", default="V1.0", help="version of this document")
ap.add_argument("--changes", default="", help="comment of this version in the versions table (after V1.0)")
ap.add_argument("--v1-date", default=None, help="date of V1.0 when --version is not V1.0")
ap.add_argument("--title", default="Base de données PostgreSQL en haute disponibilité pour Red Hat build of Keycloak")
ap.add_argument("--date", default=datetime.date.today().strftime("%d/%m/%Y"))
args = ap.parse_args()

# ---------------------------------------------------------------- Markdown sources
def guide_for_client(md):
    """Guide sections 2..12 renumbered 3..13, adapted to a client reader."""
    md = md[md.index("\n## 2. "):]
    def bump(m):
        return m.group(1) + str(int(m.group(2)) + 1) + (m.group(3) or "")
    # headings "## 7. x" and "### 7.2 x"
    md = re.sub(r"^(#{2,3} )(\d+)((?:\.\d+)?[. ])", bump, md, flags=re.M)
    # references inside this guide ("section 7.2", "sections 9 à 11"), not those to other files
    def bump_ref(m):
        if re.search(r"\.md`?,\s*$", md[max(0, m.start() - 40):m.start()]):
            return m.group(0)
        txt = re.sub(r"(?<![\d.])(\d+)(?=(\.\d+)?)", lambda n: str(int(n.group(1)) + 1), m.group(2))
        return m.group(1) + txt
    md = re.sub(r"(sections? )(\d+(?:\.\d+)?(?: à \d+)?)", bump_ref, md)
    # annex table: "| 3. Opérateur |" -> "| 4. Opérateur |", "| 5.1 Compte" -> "| 6.1 Compte"
    k = md.index("\n## 13. ")
    annex = re.sub(r"^\| (\d+)((?:\.\d+)?)([ ,.])", lambda m: f"| {int(m.group(1)) + 1}{m.group(2)}{m.group(3)}", md[k:], flags=re.M)
    annex = re.sub(r"^\| (\d+\.\d+), (\d+)\.(\d+) ", lambda m: f"| {m.group(1)}, {int(m.group(2)) + 1}.{m.group(3)} ", annex, flags=re.M)
    md = md[:k] + annex
    md = md.replace("## 13. Annexe : le POC sur le sandbox", "## 13. Annexe : mise en œuvre GitOps (référence du POC)")
    md = md.replace("Sur le sandbox, tout passe par Git et ArgoCD. `rhbk-dev` utilise la base HA ; `rhbk-prod` utilise\nencore son ancienne base.",
                    "Pendant le POC, tout est passé par Git et ArgoCD, avec la même organisation des dépôts que\nchez le client : `rhbk-platform` pour les opérateurs, `rhbk-gitops` pour Keycloak et sa base.")
    md = re.sub(r"\nVariables du sandbox pour `env.sh`.*\Z", "\n", md, flags=re.S)
    if args.client != "XXX":
        md = md.replace("le client a peut-être déjà un miroir pour ces deux registres",
                        f"il existe peut-être déjà un miroir chez {args.client} pour ces deux registres")
        md = md.replace("### 6.2 Bucket S3\n", f"### 6.2 Bucket S3 (à adapter en fonction des contraintes {args.client})\n")
    return md

# ---------------------------------------------------------------- inline formatting
rels = []  # external hyperlinks: (rId, url)
def rid_for(url):
    for r, u in rels:
        if u == url:
            return r
    r = f"rIdLink{len(rels) + 1}"; rels.append((r, url)); return r

def esc(t):
    return html.escape(t, quote=False)

def run(text, bold=False, code=False, color=None, size=None, link=False):
    rpr = ""
    if code:
        rpr += '<w:rFonts w:ascii="Courier New" w:hAnsi="Courier New" w:cs="Courier New"/>'
    if bold:
        rpr += "<w:b/><w:bCs/>"
    if link:
        rpr += '<w:color w:val="0066CC"/><w:u w:val="single"/>'
    elif color:
        rpr += f'<w:color w:val="{color}"/>'
    if code and not size:
        size = 19
    if size:
        rpr += f'<w:sz w:val="{size}"/><w:szCs w:val="{size}"/>'
    return f'<w:r><w:rPr>{rpr}</w:rPr><w:t xml:space="preserve">{esc(text)}</w:t></w:r>'

TOKEN = re.compile(r"(\*\*.+?\*\*|`[^`]+`|\[[^\]]+\]\([^)]+\))")
def inline(text, bold=False, color=None, size=None):
    text = text.replace("\\|", "|")
    out = []
    for part in TOKEN.split(text):
        if not part:
            continue
        if part.startswith("**") and part.endswith("**") and len(part) > 4:
            out.append(inline(part[2:-2], True, color, size))
        elif part.startswith("`") and part.endswith("`"):
            out.append(run(part[1:-1], bold, True, color, size and size - 1))
        elif part.startswith("["):
            m = re.match(r"\[([^\]]+)\]\(([^)]+)\)", part)
            label, url = m.group(1), m.group(2)
            if url.startswith("http"):
                runs = re.sub(r"<w:rPr>", '<w:rPr><w:color w:val="0066CC"/><w:u w:val="single"/>', inline(label, bold, None, size))
                out.append(f'<w:hyperlink r:id="{rid_for(url)}">{runs}</w:hyperlink>')
            else:  # anchor or file in the repository: plain text
                out.append(inline(label, bold, color, size))
        else:
            out.append(run(part, bold, False, color, size))
    return "".join(out)

# ---------------------------------------------------------------- blocks
nums = []  # numbering instances: (numId, abstractId)
BULLET_ABS, DECIMAL_ABS = 9001, 9002
def new_num(kind):
    nid = 9100 + len(nums); nums.append((nid, BULLET_ABS if kind == "ul" else DECIMAL_ABS)); return nid

def para(content, style=None, extra=""):
    ppr = (f'<w:pStyle w:val="{style}"/>' if style else "") + extra
    return f"<w:p><w:pPr>{ppr}</w:pPr>{content}</w:p>"

def heading(level, text):
    # each top-level section starts on a new page
    return para(inline(text), f"Heading{level}", '<w:pageBreakBefore/>' if level == 1 else "")

def code_block(lines, indent=0):
    body = "<w:r><w:br/></w:r>".join(run(l, code=True, size=17) if l else "" for l in lines)
    ind = f'<w:ind w:left="{indent}"/>' if indent else ""
    return para(body, None, '<w:shd w:val="clear" w:color="auto" w:fill="F2F2F2"/>'
                '<w:spacing w:before="60" w:after="160" w:line="240" w:lineRule="auto"/>' + ind)

def quote(text):
    return para(inline(text), None, '<w:pBdr><w:left w:val="single" w:sz="24" w:space="8" w:color="EE0000"/></w:pBdr>'
                '<w:shd w:val="clear" w:color="auto" w:fill="FDECEA"/><w:ind w:left="240"/>')

def list_item(text, nid, lvl=0):
    return para(inline(text), None, f'<w:numPr><w:ilvl w:val="{lvl}"/><w:numId w:val="{nid}"/></w:numPr>'
                '<w:spacing w:after="80"/>')

def table(rows):
    ncol = len(rows[0])
    rows = [r + [""] * (ncol - len(r)) for r in rows]
    weight = [max(8, min(60, max(len(re.sub(r"[*`]|\]\([^)]*\)", "", r[c])) for r in rows))) for c in range(ncol)]
    widths = [int(TEXT_W * w / sum(weight)) for w in weight]
    widths[-1] += TEXT_W - sum(widths)
    b = '<w:{0} w:val="single" w:sz="8" w:space="0" w:color="383838"/>'
    borders = "".join(b.format(x) for x in ("top", "left", "bottom", "right", "insideH", "insideV"))
    out = [f'<w:tbl><w:tblPr><w:tblW w:w="{TEXT_W}" w:type="dxa"/><w:tblBorders>{borders}</w:tblBorders>'
           '<w:tblLayout w:type="fixed"/><w:tblCellMar><w:top w:w="80" w:type="dxa"/><w:left w:w="100" w:type="dxa"/>'
           '<w:bottom w:w="80" w:type="dxa"/><w:right w:w="100" w:type="dxa"/></w:tblCellMar><w:tblLook w:val="0600"/></w:tblPr>'
           "<w:tblGrid>" + "".join(f'<w:gridCol w:w="{w}"/>' for w in widths) + "</w:tblGrid>"]
    for i, r in enumerate(rows):
        head = i == 0
        tr = '<w:tr><w:trPr><w:cantSplit/>' + ("<w:tblHeader/>" if head else "") + "</w:trPr>"
        for c, cell in enumerate(r):
            shd = '<w:shd w:val="clear" w:color="auto" w:fill="EE0000"/>' if head else ""
            content = inline(cell.strip(), head, "FFFFFF" if head else None, 19)
            tr += (f'<w:tc><w:tcPr><w:tcW w:w="{widths[c]}" w:type="dxa"/>{shd}</w:tcPr>'
                   f'<w:p><w:pPr><w:spacing w:before="0" w:after="0" w:line="240" w:lineRule="auto"/></w:pPr>{content}</w:p></w:tc>')
        out.append(tr + "</w:tr>")
    out.append("</w:tbl>")
    return "".join(out) + para("", None, '<w:spacing w:after="80"/>')

def split_row(line):
    cells, cur, i, in_code = [], "", 0, False
    line = line.strip()[1:-1] if line.strip().endswith("|") else line.strip()[1:]
    while i < len(line):
        ch = line[i]
        if ch == "\\" and i + 1 < len(line) and line[i + 1] == "|":
            cur += "\\|"; i += 2; continue
        if ch == "`":
            in_code = not in_code
        if ch == "|" and not in_code:
            cells.append(cur); cur = ""
        else:
            cur += ch
        i += 1
    cells.append(cur)
    return [c.strip() for c in cells]

def convert(md):
    lines = md.split("\n"); out = []; i = 0
    while i < len(lines):
        l = lines[i]; s = l.strip()
        if not s or s == "---":
            i += 1; continue
        m = re.match(r"^(#{2,4}) (.*)", l)
        if m:
            out.append(heading(len(m.group(1)) - 1, m.group(2))); i += 1; continue
        if s.startswith("```"):
            ind = len(l) - len(l.lstrip()); j = i + 1; code = []
            while not lines[j].strip().startswith("```"):
                code.append(lines[j][ind:] if lines[j][:ind].strip() == "" else lines[j]); j += 1
            out.append(code_block(code, 360 if ind else 0)); i = j + 1; continue
        if s.startswith("|"):
            rows = []
            while i < len(lines) and lines[i].strip().startswith("|"):
                if not re.match(r"^\|[\s|:-]+\|$", lines[i].strip()):
                    rows.append(split_row(lines[i]))
                i += 1
            out.append(table(rows)); continue
        if s.startswith(">"):
            buf = []
            while i < len(lines) and lines[i].strip().startswith(">"):
                buf.append(lines[i].strip()[1:].strip()); i += 1
            out.append(quote(" ".join(buf))); continue
        m = re.match(r"^(\s*)(- |\d+\. )(.*)", l)
        if m:
            kind = "ul" if m.group(2) == "- " else "ol"; nid = new_num(kind)
            while i < len(lines):
                m = re.match(r"^(\s*)(- |\d+\. )(.*)", lines[i])
                if not m or len(m.group(1)) > 0:
                    break
                text = m.group(3); i += 1
                inner = []
                while i < len(lines) and (lines[i].startswith("  ") or (not lines[i].strip() and i + 1 < len(lines) and lines[i + 1].startswith("  "))):
                    inner.append(lines[i]); i += 1
                # continuation text, then indented blocks (code) after a blank line
                cont = []
                k = 0
                while k < len(inner) and inner[k].strip() and not inner[k].strip().startswith("```"):
                    cont.append(inner[k].strip()); k += 1
                out.append(list_item(" ".join([text] + cont), nid))
                rest = "\n".join(x[2:] if x.startswith("  ") else x for x in inner[k:])
                if rest.strip():
                    out.append(convert(rest).replace("<w:ind w:left=\"360\"/>", "").replace(
                        'w:line="240" w:lineRule="auto"/></w:pPr>', 'w:line="240" w:lineRule="auto"/><w:ind w:left="720"/></w:pPr>'))
                if i < len(lines) and not lines[i].strip() and i + 1 < len(lines) and re.match(r"^(- |\d+\. )", lines[i + 1]):
                    i += 1
            continue
        buf = [s]; i += 1
        while i < len(lines) and lines[i].strip() and not re.match(r"^(#{2,4} |```|\||>|\s*- |\s*\d+\. )", lines[i]):
            buf.append(lines[i].strip()); i += 1
        out.append(para(inline(" ".join(buf))))
    return "".join(out)

body = convert(SYNTH.read_text()) + convert(guide_for_client(GUIDE.read_text()))

# ---------------------------------------------------------------- template surgery
src = zipfile.ZipFile(args.template)
files = {n: src.read(n) for n in src.namelist()}
doc = files["word/document.xml"].decode()

def text_of(p):
    return "".join(re.findall(r"<w:t[^>]*>([^<]*)", p))

def set_para_text(d, old, new):
    """Replaces the text of the paragraph whose text is `old`, keeping the first run's format."""
    for p in re.findall(r"<w:p[ >].*?</w:p>", d, flags=re.S):
        if text_of(p) == old:
            first = re.search(r"<w:r[ >].*?</w:r>", p, flags=re.S).group(0)
            rpr = re.search(r"<w:rPr>.*?</w:rPr>", first, flags=re.S)
            newp = re.sub(r"<w:r[ >].*</w:r>", f'<w:r>{rpr.group(0) if rpr else ""}<w:t xml:space="preserve">{esc(new)}</w:t></w:r>', p, flags=re.S)
            return d.replace(p, newp, 1)
    sys.exit(f"paragraph not found in template: {old!r}")

doc = set_para_text(doc, "Titre du doc", args.title)
doc = set_para_text(doc, "XXX", args.client)
doc = set_para_text(doc, "Preparé pour:", "Préparé pour:")
# author: one paragraph per line, after "Prepared by:" (the template has empty paragraphs there)
doc = set_para_text(doc, "Prepared by:", "Prepared by: ")
i = doc.index(">Prepared by: <")
p_end = doc.index("</w:p>", i) + 6
empty = re.compile(r"<w:p[ >](?:(?!</w:p>).)*?</w:p>", re.S)
pos = p_end
for line in args.author.split("|"):
    m = empty.match(doc, pos)
    if not m or text_of(m.group(0)).strip():
        sys.exit("no empty paragraph left after 'Prepared by:' in the template")
    p = m.group(0)
    filled = re.sub(r"(<w:r[ >](?:(?!</w:r>).)*?)(</w:r>)", lambda r: r.group(1) + f'<w:t xml:space="preserve">{esc(line.strip())}</w:t>' + r.group(2), p, count=1, flags=re.S)
    if filled == p:
        filled = p.replace("</w:p>", f'<w:r><w:t xml:space="preserve">{esc(line.strip())}</w:t></w:r></w:p>')
    doc = doc[:m.start()] + filled + doc[m.end():]
    pos = m.start() + len(filled)
doc = set_para_text(doc, "Date: ", f"Date: {args.date}")

# table of contents: one field, rebuilt by Word when the document is opened
a = doc.index("<w:sdtContent>") + len("<w:sdtContent>"); b = doc.index("</w:sdtContent>")
doc = doc[:a] + ('<w:p><w:r><w:fldChar w:fldCharType="begin" w:dirty="true"/></w:r>'
                 '<w:r><w:instrText xml:space="preserve"> TOC \\o "1-2" \\h \\z \\u </w:instrText></w:r>'
                 '<w:r><w:fldChar w:fldCharType="separate"/></w:r>'
                 '<w:r><w:t>Table des matières : clic droit, puis « Mettre à jour les champs ».</w:t></w:r>'
                 '<w:r><w:fldChar w:fldCharType="end"/></w:r></w:p>') + doc[b:]

# terminology table: add the terms of this document after the last existing row
terms = [("CNPG", "CloudNativePG, opérateur PostgreSQL pour Kubernetes"),
         ("Primaire / secondaire", "Instance PostgreSQL qui accepte les écritures / copie synchronisée qui peut la remplacer"),
         ("Bascule (failover)", "Promotion automatique d'un secondaire quand le primaire est perdu"),
         ("WAL", "Write-Ahead Log : journal des transactions de PostgreSQL, archivé en continu"),
         ("PITR", "Point-In-Time Recovery : restauration à une date et une heure données"),
         ("S3", "Stockage objet, utilisé pour les sauvegardes"),
         ("OLM", "Operator Lifecycle Manager : installation des opérateurs dans OpenShift"),
         ("IDMS", "ImageDigestMirrorSet : redirection des images vers un registre interne"),
         ("GitOps / ArgoCD", "Déploiement à partir de l'état décrit dans Git")]
i = doc.index(">SAML<"); t_end = doc.index("</w:tbl>", i)
last_row = doc[doc.rfind("<w:tr>", 0, t_end) if doc.rfind("<w:tr>", 0, t_end) > 0 else doc.rfind("<w:tr ", 0, t_end):t_end]
new_rows = ""
for k, v in terms:
    cells = re.findall(r"<w:t xml:space=\"preserve\">[^<]*</w:t>", last_row)
    row = last_row.replace(cells[0], f'<w:t xml:space="preserve">{esc(k)}</w:t>', 1)
    row = row.replace(cells[1], f'<w:t xml:space="preserve">{esc(v)}</w:t>', 1)
    new_rows += row
doc = doc[:t_end] + new_rows + doc[t_end:]

# versions table: the initial version is this one
doc = doc.replace(">11/10/2026<", f">{esc(args.v1_date or args.date)}<", 1)
if args.version != "V1.0":
    i = doc.index(">Comments<"); t_end = doc.index("</w:tbl>", i)
    rows = list(re.finditer(r"<w:tr[ >].*?</w:tr>", doc[i:t_end], flags=re.S))
    row = rows[1].group(0)  # first empty row after V1.0
    for val in (args.version, args.date, args.changes):
        row = re.sub(r"(<w:tc>(?:(?!<w:t[ >]).)*?<w:r[ >](?:(?!</w:r>|<w:t[ >]).)*?)(</w:r>)",
                     lambda r: r.group(1) + f'<w:t xml:space="preserve">{esc(val)}</w:t>' + r.group(2), row, count=1, flags=re.S)
    a = i + rows[1].start(); doc = doc[:a] + row + doc[i + rows[1].end():]

# body: everything from the template's "2. Synthèse" heading to the section properties
start = doc.rfind("<w:p ", 0, doc.index(">2. Synthèse<"))
end = doc.index("<w:sectPr")
doc = doc[:start] + body + doc[end:]
doc = doc.replace("<w:document ", '<w:document xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" ', 1) \
    if 'xmlns:r=' not in doc[:2000] else doc
doc = re.sub(r"(<w:pgMar (?![^>]*w:gutter)[^>]*?)/>", r'\1 w:gutter="0"/>', doc)
files["word/document.xml"] = doc.encode()

# hyperlinks
r = files["word/_rels/document.xml.rels"].decode()
r = r.replace("</Relationships>", "".join(
    f'<Relationship Id="{i}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink" '
    f'Target="{html.escape(u)}" TargetMode="External"/>' for i, u in rels) + "</Relationships>")
files["word/_rels/document.xml.rels"] = r.encode()

# numbering: one bullet and one decimal definition, one instance per list (numbers restart)
n = files["word/numbering.xml"].decode()
def abstract(aid, fmt, txt):
    lv = ""
    for lvl in range(3):
        t = txt if fmt == "bullet" else f"%{lvl + 1}."
        font = '<w:rPr><w:rFonts w:ascii="Symbol" w:hAnsi="Symbol" w:hint="default"/></w:rPr>' if fmt == "bullet" else ""
        lv += (f'<w:lvl w:ilvl="{lvl}"><w:start w:val="1"/><w:numFmt w:val="{fmt}"/><w:lvlText w:val="{t}"/>'
               f'<w:lvlJc w:val="left"/><w:pPr><w:ind w:left="{360 * (lvl + 1)}" w:hanging="360"/></w:pPr>{font}</w:lvl>')
    return f'<w:abstractNum w:abstractNumId="{aid}"><w:multiLevelType w:val="hybridMultilevel"/>{lv}</w:abstractNum>'
n = re.sub(r"(<w:numbering\b[^>]*?)\s*/>\s*$", r"\1></w:numbering>", n)  # empty in the template
m = re.search(r"<w:num\b(?!bering)", n)
first_num = m.start() if m else n.index("</w:numbering>")
n = n[:first_num] + abstract(BULLET_ABS, "bullet", "\uf0b7") + abstract(DECIMAL_ABS, "decimal", "") + n[first_num:]
n = n.replace("</w:numbering>", "".join(
    f'<w:num w:numId="{nid}"><w:abstractNumId w:val="{aid}"/><w:lvlOverride w:ilvl="0"><w:startOverride w:val="1"/></w:lvlOverride></w:num>'
    for nid, aid in nums) + "</w:numbering>")
files["word/numbering.xml"] = n.encode()

# French spelling, and table of contents refreshed when Word opens the document
st = files["word/styles.xml"].decode().replace('<w:lang w:val="en"/>', '<w:lang w:val="fr-FR"/>', 1)
files["word/styles.xml"] = st.encode()
se = files["word/settings.xml"].decode()
if "<w:updateFields" not in se:
    m = re.search(r"<(w:hdrShapeDefaults|w:footnotePr|w:endnotePr|w:compat|w:docVars|w:rsids|m:mathPr|w:themeFontLang|w:clrSchemeMapping|w:shapeDefaults|w:decimalSymbol|w:listSeparator)\b", se)
    se = se[:m.start()] + '<w:updateFields w:val="true"/>' + se[m.start():]
files["word/settings.xml"] = se.encode()

with zipfile.ZipFile(args.output, "w", zipfile.ZIP_DEFLATED) as z:
    for name, data in files.items():
        if not name.endswith("/"):
            z.writestr(name, data)
print(f"{args.output}: {len(body) // 1000} kB of content, {len(rels)} links, {len(nums)} lists")
