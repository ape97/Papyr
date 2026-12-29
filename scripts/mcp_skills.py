# The tool examples of the MCP server, the calls in skills/*/SKILL.md and the names in docs/MCP.md, checked against the
# real server. Called by mcp_driver.py. A call line in a skill is:  tool_name {"json": "arguments"}
# The calls of one skill run top to bottom in a fresh folder of generated sample files ("/path/to/" points there).
# PAPYR_SKILLS_SHOW=1 prints every answer.
import glob, json, os, re, shutil, uuid

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CALL = re.compile(r"^([a-z_]+) (\{.*\})$")
PREFIX = re.compile(r"^(pdf|pages|text|form|metadata|outline|signature|annotate|image|region|export|convert|reduce|library|compare)_[a-z_]+$")


def page(lines):
    return b"".join(b"BT /F1 %d Tf %d %d Td (%s) Tj ET\n" % (size, x, y, text.encode()) for size, x, y, text in lines)


def fixtures(m, c, folder, total):
    os.makedirs(folder)
    f = lambda n: os.path.join(folder, n)
    body = [(22, 70, 760, "Invoice 2025"), (12, 70, 700, "Total %s EUR" % total), (12, 70, 670, "Contact: Jane Doe"),
            (12, 70, 640, "Account 0012 3456"), (12, 70, 420, "Kind regards")]
    m.layout_pdf(f("report.pdf"), [(595, 842, page(body)), (595, 842, page([(18, 70, 760, "Delivery")])),
                                   (595, 842, page([(18, 70, 760, "Terms")]))], outline=(("Invoice", 0), ("Terms", 2)))
    m.layout_pdf(f("report-v2.pdf"), [(595, 842, page([(12, 70, 700, "Total 150 EUR")]))])
    m.layout_pdf(f("letterhead.pdf"), [(595, 842, page([(10, 400, 810, "Acme Ltd")]))])
    m.form_pdf(f("form.pdf"))
    open(f("notes.md"), "w").write("# Notes\n\nAcme meeting notes.\n")
    open(f("photo.png"), "wb").write(m.png(200, 120))
    c.call("export_images", path=f("report.pdf"), pages="1", dpi=150, output_dir=f("scan-image"))
    c.call("convert_to_pdf", path=glob.glob(f("scan-image/*.png"))[0], output=f("scan.pdf"))
    c.call("protect", path=f("report.pdf"), user_password="correct-horse-42", output=f("locked.pdf"))


def calls_of(path):
    fenced, out = False, []
    for line in open(path, encoding="utf-8"):
        line = line.strip()
        if line.startswith("```"):
            fenced = not fenced
        elif fenced and CALL.match(line):
            out.append(CALL.match(line).groups())
    return out


def run(m, c):
    show = os.environ.get("PAPYR_SKILLS_SHOW")
    listed = c.request("tools/list")["result"]["tools"]
    params = {t["name"]: set(t["inputSchema"].get("properties", {})) for t in listed}
    every = set().union(*params.values())

    sigdir = m.W("skill-signatures")
    os.makedirs(sigdir)
    sid = str(uuid.uuid4()).upper()
    open(os.path.join(sigdir, sid + ".png"), "wb").write(m.png(120, 40, (20, 30, 110)))
    json.dump([{"id": sid, "label": "Signature", "added": 0}], open(os.path.join(sigdir, "index.json"), "w"))
    s = m.Client(dict(os.environ, PAPYR_SIGNATURES_DIR=sigdir))
    s.request("initialize", {"protocolVersion": "2025-06-18", "capabilities": {}})
    master = m.W("skill-fixtures")
    fixtures(m, s, master, "120")

    def execute(name, raw, folder, label):
        if name not in params:
            m.check(False, label + ": tool exists", name)
            return
        try:
            args = json.loads(raw.replace("/path/to/", folder + "/"))
        except ValueError as e:
            m.check(False, label + ": arguments are JSON", e)
            return
        unknown = set(args) - params[name]
        if unknown:
            m.check(False, label + ": parameters exist", sorted(unknown))
            return
        r, err, _ = s.call(name, **args)
        if show:
            print("     %s %s\n     -> %s" % (name, raw, json.dumps(r).replace(folder + "/", "/path/to/")[:700]))
        # Spotlight does not index the temporary folder: an empty answer is fine there, an error is not.
        m.check(not err, label, r)

    def fresh(n):
        folder = m.W(n)
        shutil.copytree(master, folder)
        return folder

    for t in listed:
        d = t["description"]
        if " Example: " not in d:
            m.check(False, "tool %s has an example" % t["name"])
            continue
        folder = fresh("example-" + t["name"])
        execute(t["name"], d.rsplit(" Example: ", 1)[1], folder, "example " + t["name"])
        shutil.rmtree(folder)

    # A file without an Info dictionary must keep new properties (PDFKit alone drops them).
    r, err, _ = s.call("metadata_set", path=os.path.join(master, "report.pdf"), title="Q3 report", output=m.W("titled.pdf"))
    back = s.call("metadata_get", path=m.W("titled.pdf"))[0]
    m.check(not err and back["metadata"].get("title") == "Q3 report", "metadata_set on a file without properties keeps the title", back)

    skills = sorted(glob.glob(os.path.join(ROOT, "skills", "*", "SKILL.md")))
    m.check(bool(skills), "skills present")
    for path in skills:
        skill = os.path.basename(os.path.dirname(path))
        text = open(path, encoding="utf-8").read()
        head = re.match(r"---\nname: (\S+)\ndescription: (.+)\n---\n", text)
        m.check(bool(head) and head.group(1) == skill, "skill %s: frontmatter name and description" % skill)
        folder = fresh("skill-" + skill)
        for i, (name, raw) in enumerate(calls_of(path), 1):
            execute(name, raw, folder, "skill %s call %d %s" % (skill, i, name))
        shutil.rmtree(folder)

    for path in skills + [os.path.join(ROOT, "docs", "MCP.md")]:
        rel = os.path.relpath(path, ROOT)
        words = set(re.findall(r"`([a-z][a-z_]*)`", open(path, encoding="utf-8").read()))
        unknown = sorted(w for w in words if PREFIX.match(w) and w not in params and w not in every
                         and w not in ("text_box", "text_layer", "pages_merge"))
        m.check(not unknown, rel + ": every tool named exists", unknown)

    # docs/MCP.md tables: | `tool` | parameters | example |
    documented = []
    for line in open(os.path.join(ROOT, "docs", "MCP.md"), encoding="utf-8"):
        row = re.match(r"\| `([a-z_]+)` \| (.*?) \| (.*) \|$", line.rstrip())
        if not row:
            continue
        name, columns, example = row.groups()
        documented.append(name)
        if name not in params:
            m.check(False, "docs/MCP.md row %s is a tool" % name)
            continue
        plain = re.sub(r"\([^()]*\)|`[^`]*`", " ", columns)
        named = {w for w in re.findall(r"\b[a-z]+(?:_[a-z]+)+\b", plain)}
        m.check(named <= every, "docs/MCP.md %s: parameters exist" % name, sorted(named - every))
        for snippet in re.findall(r"`(\{.*?\})`", example):
            try:
                keys = set(json.loads(snippet))
            except ValueError:
                continue
            m.check(keys <= params[name], "docs/MCP.md %s: example keys exist" % name, sorted(keys - params[name]))
    m.check(sorted(documented) == sorted(params), "docs/MCP.md documents exactly the server's tools", sorted(set(documented) ^ set(params)))
    m.check(s.close() == 0, "skill client exits cleanly")
