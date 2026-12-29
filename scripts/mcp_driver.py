# End-to-end test of papyr-mcp over stdio JSON-RPC. Run via scripts/test-mcp.sh (python3 -I).
# Usage: mcp_driver.py <binary> <work dir> [corpus dir]. Prints ok/FAIL lines and RESULT: GREEN/RED.
import base64, glob, json, math, os, select, struct, subprocess, sys, time, uuid, zlib

BIN, WORK = sys.argv[1], sys.argv[2]
CORPUS = sys.argv[3] if len(sys.argv) > 3 else ""
fails = 0
checks = 0


def check(cond, name, detail=""):
    global fails, checks
    checks += 1
    if cond:
        print("ok   " + name)
    else:
        fails += 1
        print("FAIL " + name + (" -- " + str(detail)[:300] if detail else ""))


class Client:
    def __init__(self, env=None):
        self.err = open(os.path.join(WORK, "stderr.log"), "ab")
        self.p = subprocess.Popen([BIN], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=self.err, env=env)
        self.next = 1
        self.buf = b""

    def send_raw(self, line):
        self.p.stdin.write(line.encode() + b"\n")
        self.p.stdin.flush()

    def read(self, timeout=300):
        end = time.time() + timeout
        while b"\n" not in self.buf:
            left = end - time.time()
            if left <= 0:
                raise TimeoutError("no response")
            r, _, _ = select.select([self.p.stdout], [], [], left)
            if r:
                chunk = os.read(self.p.stdout.fileno(), 1 << 20)
                if not chunk:
                    raise EOFError("server closed stdout")
                self.buf += chunk
        line, self.buf = self.buf.split(b"\n", 1)
        return json.loads(line)  # every stdout line must be JSON

    def request(self, method, params=None):
        i = self.next
        self.next += 1
        msg = {"jsonrpc": "2.0", "id": i, "method": method}
        if params is not None:
            msg["params"] = params
        self.send_raw(json.dumps(msg))
        r = self.read()
        assert r.get("id") == i, "response id mismatch"
        return r

    def call(self, _tool, **args):
        r = self.request("tools/call", {"name": _tool, "arguments": args})
        if "error" in r:
            return {"_rpc_error": r["error"]}, True, []
        res = r["result"]
        text = res["content"][0]["text"]
        images = [c for c in res["content"] if c["type"] == "image"]
        if res.get("isError"):
            return {"_error": text}, True, images
        return json.loads(text), False, images

    def close(self):
        self.p.stdin.close()
        code = self.p.wait(timeout=30)
        self.err.close()
        return code


def W(name):
    return os.path.join(WORK, name)


def png(w, h, rgb=(200, 30, 30)):
    raw = b"".join(b"\x00" + bytes(rgb) * w for _ in range(h))
    def chunk(t, d):
        return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xFFFFFFFF)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b"")


def form_pdf(path):
    objs = [
        b"<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [4 0 R 5 0 R 10 0 R] /DA (/Helv 12 Tf 0 g) /DR << /Font << /Helv 6 0 R >> >> >> >>",
        b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Annots [4 0 R 5 0 R 10 0 R] /Contents 7 0 R /Resources << /Font << /F1 6 0 R >> >> >>",
        b"<< /Type /Annot /Subtype /Widget /FT /Tx /T (full_name) /Rect [100 700 300 720] /P 3 0 R /DA (/Helv 12 Tf 0 g) /F 4 >>",
        b"<< /Type /Annot /Subtype /Widget /FT /Btn /T (agree) /Rect [100 650 115 665] /P 3 0 R /F 4 /V /Off /AS /Off /AP << /N << /Yes 8 0 R /Off 9 0 R >> >> >>",
        b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
        None,
        None,
        None,
        b"<< /Type /Annot /Subtype /Widget /FT /Ch /Ff 131072 /T (colour) /Opt [(Red) (Green) (Blue)] /V (Red) /Rect [100 600 250 620] /P 3 0 R /DA (/Helv 12 Tf 0 g) /F 4 >>",
    ]
    def stream(body, extra=b""):
        return b"<< /Length %d %s>>\nstream\n" % (len(body), extra) + body + b"\nendstream"
    objs[6] = stream(b"BT /F1 14 Tf 100 740 Td (Form test page) Tj ET")
    objs[7] = stream(b"0 g 2 2 11 11 re f", b"/Type /XObject /Subtype /Form /BBox [0 0 15 15] ")
    objs[8] = stream(b"0 G 0.5 0.5 14 14 re S", b"/Type /XObject /Subtype /Form /BBox [0 0 15 15] ")
    out = b"%PDF-1.7\n"
    offs = []
    for n, o in enumerate(objs, 1):
        offs.append(len(out))
        out += b"%d 0 obj\n" % n + o + b"\nendobj\n"
    x = len(out)
    out += b"xref\n0 %d\n0000000000 65535 f \n" % (len(objs) + 1) + b"".join(b"%010d 00000 n \n" % o for o in offs)
    out += b"trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (len(objs) + 1, x)
    open(path, "wb").write(out)


def pdf_stream(body, extra=b""):
    return b"<< /Length %d %s>>\nstream\n" % (len(body), extra) + body + b"\nendstream"


def write_pdf(path, objs):
    out = b"%PDF-1.7\n"
    offs = []
    for n, o in enumerate(objs, 1):
        offs.append(len(out))
        out += b"%d 0 obj\n" % n + o + b"\nendobj\n"
    x = len(out)
    out += b"xref\n0 %d\n0000000000 65535 f \n" % (len(objs) + 1) + b"".join(b"%010d 00000 n \n" % o for o in offs)
    out += b"trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (len(objs) + 1, x)
    open(path, "wb").write(out)


def layout_pdf(path, pages, outline=()):
    """Pages of (width, height, content); every page lists one 4x3 RGB image; top-level bookmarks (title, page index)."""
    objs = []

    def add(o):
        objs.append(o)
        return len(objs)

    def stream(body, extra=b""):
        return b"<< /Length %d %s>>\nstream\n" % (len(body), extra) + body + b"\nendstream"
    cat, pages_id = add(None), add(None)
    font = add(b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
    img = add(stream(bytes([200, 30, 30] * 12), b"/Type /XObject /Subtype /Image /Width 4 /Height 3 /ColorSpace /DeviceRGB /BitsPerComponent 8 "))
    kids = []
    for w, h, body in pages:
        cs = add(stream(body))
        kids.append(add(b"<< /Type /Page /Parent %d 0 R /MediaBox [0 0 %d %d] /Contents %d 0 R /Resources << /Font << /F1 %d 0 R >> /XObject << /Im1 %d 0 R >> >> >>"
                        % (pages_id, w, h, cs, font, img)))
    objs[pages_id - 1] = b"<< /Type /Pages /Kids [%s] /Count %d >>" % (b" ".join(b"%d 0 R" % k for k in kids), len(kids))
    extra = b""
    if outline:
        root = add(None)
        items = [add(None) for _ in outline]
        for i, (title, pg) in enumerate(outline):
            d = b"<< /Title (%s) /Parent %d 0 R /Dest [%d 0 R /XYZ 0 0 0]" % (title.encode(), root, kids[pg])
            if i > 0:
                d += b" /Prev %d 0 R" % items[i - 1]
            if i < len(items) - 1:
                d += b" /Next %d 0 R" % items[i + 1]
            objs[items[i] - 1] = d + b" >>"
        objs[root - 1] = b"<< /Type /Outlines /First %d 0 R /Last %d 0 R /Count %d >>" % (items[0], items[-1], len(items))
        extra = b" /Outlines %d 0 R" % root
    objs[cat - 1] = b"<< /Type /Catalog /Pages %d 0 R%s >>" % (pages_id, extra)
    out = b"%PDF-1.7\n"
    offs = []
    for n, o in enumerate(objs, 1):
        offs.append(len(out))
        out += b"%d 0 obj\n" % n + o + b"\nendobj\n"
    x = len(out)
    out += b"xref\n0 %d\n0000000000 65535 f \n" % (len(objs) + 1) + b"".join(b"%010d 00000 n \n" % o for o in offs)
    out += b"trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (len(objs) + 1, x)
    open(path, "wb").write(out)


def text_of(c, path, pages=None, ocr="never", password=None):
    a = {"path": path, "ocr": ocr}
    if pages:
        a["pages"] = pages
    if password:
        a["password"] = password
    r, err, _ = c.call("pdf_get_text", **a)
    return "" if err else "\n".join(p["text"] for p in r["pages"])


def xmp_pdf(path):
    """Hand-written one-page PDF with an XMP packet, an Info dictionary and the word XMPWORD."""
    xmp = b'<?xpacket begin="x"?><x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description dc:title="XMPTITLE"/></rdf:RDF></x:xmpmeta><?xpacket end="w"?>'
    content = b"BT /F1 24 Tf 72 700 Td (XMPWORD) Tj ET"
    objs = [
        b"<< /Type /Catalog /Pages 2 0 R /Metadata 5 0 R >>",
        b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R /Resources << /Font << /F1 << /Type /Font /Subtype /Type1 /BaseFont /Helvetica >> >> >> >>",
        b"<< /Length %d >>\nstream\n%s\nendstream" % (len(content), content),
        b"<< /Type /Metadata /Subtype /XML /Length %d >>\nstream\n%s\nendstream" % (len(xmp), xmp),
        b"<< /Title (INFOTITLE) /Author (INFOAUTHOR) >>",
    ]
    out = b"%PDF-1.4\n"
    offs = []
    for i, o in enumerate(objs, 1):
        offs.append(len(out))
        out += b"%d 0 obj\n%s\nendobj\n" % (i, o)
    x = len(out)
    out += b"xref\n0 %d\n0000000000 65535 f \n" % (len(objs) + 1)
    for o in offs:
        out += b"%010d 00000 n \n" % o
    out += b"trailer\n<< /Size %d /Root 1 0 R /Info 6 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (len(objs) + 1, x)
    open(path, "wb").write(out)


def main():
    sigdir = W("signatures")
    os.makedirs(sigdir)
    sid = str(uuid.uuid4()).upper()
    open(os.path.join(sigdir, sid + ".png"), "wb").write(png(120, 40, (20, 30, 110)))
    json.dump([{"id": sid, "label": "Test Signature", "added": 0}], open(os.path.join(sigdir, "index.json"), "w"))
    env = dict(os.environ, PAPYR_SIGNATURES_DIR=sigdir)
    c = Client(env)

    # --- protocol ---
    r = c.request("initialize", {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "test", "version": "1"}})
    check(r["result"]["protocolVersion"] == "2025-06-18" and r["result"]["serverInfo"]["name"] == "papyr", "initialize 2025-06-18")
    c.send_raw(json.dumps({"jsonrpc": "2.0", "method": "notifications/initialized"}))
    r = c.request("initialize", {"protocolVersion": "2024-11-05", "capabilities": {}})
    check(r["result"]["protocolVersion"] == "2024-11-05", "older protocol version echoed")
    check(c.request("ping")["result"] == {}, "ping")
    tl = c.request("tools/list")["result"]["tools"]
    names = {t["name"] for t in tl}
    want = {"pdf_info", "pdf_get_text", "pdf_search", "pdf_render_page", "pdf_ocr", "pages_rotate", "pages_delete", "pages_move",
            "pages_extract", "pages_crop", "pages_insert", "pages_merge", "pages_split", "annotate_add", "image_add", "signature_list",
            "signature_add", "text_list_lines", "text_replace", "text_move", "region_move", "redact", "form_list", "form_fill", "protect", "unprotect",
            "reduce_size", "convert_to_pdf", "export_images", "metadata_get", "metadata_set", "metadata_strip", "library_search", "compare_pages",
            "pdf_page_sizes", "pages_resize", "pages_stamp", "pdf_watermark", "pages_nup", "pages_booklet", "pages_halve",
            "pages_remove_blank", "pdf_split", "pdf_extract_images", "pdf_compare", "outline_get", "outline_set", "outline_generate",
            "pages_deskew", "pdf_colors", "pdf_flatten", "pdf_rasterize", "pdf_overlay", "pages_poster"}
    check(want <= names, "tools/list has all %d tools" % len(want), want - names)
    bad = [t["name"] for t in tl if not t.get("description") or t["inputSchema"].get("type") != "object" or "annotations" not in t
           or any("description" not in p and "oneOf" not in p for p in t["inputSchema"]["properties"].values())]
    check(not bad, "every tool has description, object schema, annotations", bad)
    c.send_raw("this is not json")
    check(c.read()["error"]["code"] == -32700, "parse error -32700")
    c.send_raw(json.dumps({"jsonrpc": "2.0", "id": 900, "method": 5}))
    check(c.read()["error"]["code"] == -32600, "invalid request -32600")
    c.send_raw(json.dumps([{"jsonrpc": "2.0", "id": 901, "method": "ping"}]))
    check(c.read()["error"]["code"] == -32600, "batch rejected -32600")
    check(c.request("no/such")["error"]["code"] == -32601, "unknown method -32601")
    check(c.request("tools/call", {"name": "no_such_tool", "arguments": {}})["error"]["code"] == -32602, "unknown tool -32602")
    res = c.request("resources/read", {"uri": "papyr://signatures"})["result"]["contents"][0]["text"]
    check(json.loads(res)["signatures"][0]["name"] == "Test Signature", "resource papyr://signatures")

    # --- fixtures via convert_to_pdf ---
    md = W("notes.md")
    body = "# Report\n\nInvoice 2024 for SECRETWORD customer.\n\n" + "\n\n".join(
        "Paragraph %d with ordinary words to fill the page and make several pages exist." % i for i in range(160))
    open(md, "w").write(body)
    r, err, _ = c.call("convert_to_pdf", path=md)
    doc = W("notes.pdf")
    check(not err and r["output"] == doc and r["pages"] >= 3, "convert markdown -> pdf", r)
    n = r.get("pages", 0)
    r, err, _ = c.call("convert_to_pdf", path=md)
    check(err and "already exists" in r["_error"], "overwrite refusal (convert)", r)
    r, err, _ = c.call("convert_to_pdf", path=md, overwrite=True)
    check(not err, "overwrite: true replaces", r)

    # --- read tools ---
    r, err, _ = c.call("pdf_info", path=doc)
    check(not err and r["pages"] == n and r["encrypted"] is False and r["text_layer"]["verdict"] == "text", "pdf_info", r)
    t = text_of(c, doc, "1")
    check("SECRETWORD" in t, "pdf_get_text page 1")
    r, err, _ = c.call("pdf_search", path=doc, query="secretword")
    check(not err and r["count"] == 1 and r["matches"][0]["page"] == 1 and len(r["matches"][0]["rect"]) == 4, "pdf_search", r)
    r, err, _ = c.call("pdf_search", path=doc, query=r"Paragraph 1\d\b", regex=True)
    check(not err and r["count"] == 10, "pdf_search regex", r.get("count"))
    r, err, imgs = c.call("pdf_render_page", path=doc, page=1, dpi=72)
    check(not err and imgs and base64.b64decode(imgs[0]["data"])[:8] == b"\x89PNG\r\n\x1a\n", "pdf_render_page returns PNG")
    r, err, imgs = c.call("pdf_render_page", path=doc, page=1, dpi=150, crop=[50, 700, 200, 100])
    check(not err and abs(r["width_px"] - 417) <= 2, "render crop", r)
    r, err, _ = c.call("text_list_lines", path=doc, page=1)
    check(not err and r["count"] > 3 and any("Invoice" in l["text"] and l.get("font") for l in r["lines"]), "text_list_lines", r.get("count"))
    r, err, _ = c.call("compare_pages", path=doc, page=1)
    check(not err and r["identical"], "compare_pages same page identical", r)
    r, err, _ = c.call("compare_pages", path=doc, page=1, other_page=2)
    check(not err and r["score"] > 0, "compare_pages different pages", r)
    r, err, _ = c.call("library_search", query="papyr", folder=WORK, limit=5)
    check(not err and "results" in r, "library_search answers", r)

    # --- invalid arguments ---
    r, err, _ = c.call("pdf_render_page", path=doc, page=999)
    check(err and "between 1 and" in r["_error"], "page out of range -> isError", r)
    r, err, _ = c.call("pdf_info")
    check(err and "path" in r["_error"], "missing argument -> isError", r)
    r, err, _ = c.call("pdf_info", path="relative.pdf")
    check(err and "absolute" in r["_error"], "relative path -> isError", r)
    r, err, _ = c.call("pdf_info", path=doc, bogus=1)
    check(err and "Unknown argument" in r["_error"], "unknown argument -> isError", r)
    r, err, _ = c.call("annotate_add", path=doc, kind="rectangle", page=1, rect=[10, 10, 50, 50], color="ultraviolet")
    check(err and "colour" in r["_error"], "bad colour -> isError", r)
    r, err, _ = c.call("pages_rotate", path=doc, degrees=45)
    check(err and "90" in r["_error"], "bad degrees -> isError", r)
    r, err, _ = c.call("pdf_get_text", path=md)
    check(err and "convert_to_pdf" in r["_error"], "non-PDF input -> isError", r)

    # --- page tools ---
    r, err, _ = c.call("pages_rotate", path=doc, pages="1", degrees=90, output=W("rot.pdf"))
    i2, _, _ = c.call("pdf_info", path=W("rot.pdf"))
    check(not err and i2.get("first_page_boxes", {}).get("rotation") == 90 and i2["rotated_pages"] == 1, "pages_rotate", i2)
    r, err, _ = c.call("pages_rotate", path=doc, pages="1", degrees=90, output=W("rot.pdf"))
    check(err and "already exists" in r["_error"], "overwrite refusal (rotate)")
    r, err, _ = c.call("pages_delete", path=doc, pages="1", output=W("del.pdf"))
    check(not err and r["pages"] == n - 1 and "SECRETWORD" not in text_of(c, W("del.pdf")), "pages_delete", r)
    r, err, _ = c.call("pages_delete", path=doc, pages="all", output=W("del2.pdf"))
    check(err and "at least one" in r["_error"], "cannot delete all pages")
    last = text_of(c, doc, str(n))
    r, err, _ = c.call("pages_move", path=doc, pages=[n], before=1, output=W("move.pdf"))
    check(not err and text_of(c, W("move.pdf"), "1") == last and "SECRETWORD" in text_of(c, W("move.pdf"), "2"), "pages_move", r)
    r, err, _ = c.call("pages_extract", path=doc, pages="2-3", output=W("ext.pdf"))
    check(not err and r["pages"] == 2, "pages_extract", r)
    r, err, _ = c.call("pages_crop", path=doc, pages="1", margins={"top": 50, "left": 30}, output=W("crop.pdf"))
    i2, _, _ = c.call("pdf_info", path=W("crop.pdf"))
    check(not err and i2["first_page_boxes"]["crop"][2] < i2["first_page_boxes"]["media"][2] - 29, "pages_crop", i2.get("first_page_boxes"))
    open(W("red.png"), "wb").write(png(60, 40))
    r, err, _ = c.call("pages_insert", path=doc, source=W("red.png"), after=1, output=W("ins.pdf"))
    check(not err and r["pages"] == n + 1, "pages_insert from image", r)
    r, err, _ = c.call("pages_merge", inputs=[doc, {"path": W("ext.pdf"), "pages": "1"}, W("red.png")], output=W("merged.pdf"))
    check(not err and r["pages"] == n + 2, "pages_merge", r)
    r, err, _ = c.call("pages_split", path=doc, every=2, output_dir=WORK)
    check(not err and r["files"] == (n + 1) // 2 and os.path.exists(W("notes (part 1).pdf")), "pages_split every", r.get("files"))
    r, err, _ = c.call("pages_split", path=doc, every=2, output_dir=WORK)
    check(err and "already exists" in r["_error"], "split refuses existing parts")
    r, err, _ = c.call("export_images", path=doc, pages="1-2", dpi=50, output_dir=W("imgs"))
    check(not err and r["count"] == 2 and os.path.getsize(r["files"][0]["file"]) > 1000, "export_images", r)
    r, err, _ = c.call("reduce_size", path=doc, output=W("small.pdf"))
    check(not err and ("before" in r), "reduce_size answers", r)

    # --- OCR on an image-only page ---
    r, err, _ = c.call("convert_to_pdf", path=r_files_first(W("imgs")), output=W("scan.pdf"))
    check(not err and text_of(c, W("scan.pdf")).strip() == "", "image-only fixture has no text", r)
    r, err, _ = c.call("pdf_ocr", path=W("scan.pdf"))
    check(not err and r["recognized_pages"] == "1", "pdf_ocr", r)
    r, err, _ = c.call("pdf_get_text", path=W("scan.pdf"), ocr="auto")
    check(not err and r["pages"][0]["source"] == "ocr" and "Report" in r["pages"][0]["text"], "get_text ocr auto", r)


    # --- layout tools (sizes, resize, stamp, watermark, n-up, booklet, halve, blank pages, split, images) ---
    def txt(s):
        return b"BT /F1 24 Tf 72 500 Td (%s) Tj ET" % s
    lay = W("lay.pdf")
    layout_pdf(lay, [(595, 842, txt(b"Alpha one") + b" q 40 0 0 30 100 100 cm /Im1 Do Q"), (612, 792, txt(b"Beta two")), (595, 842, b""),
                     (842, 595, txt(b"Delta four")), (595, 842, txt(b"Echo five")), (595, 842, txt(b"Foxtrot six"))],
               outline=[("Start", 0), ("Later", 3)])
    r, err, _ = c.call("pdf_page_sizes", path=lay)
    check(not err and r["sizes"][0]["name"] == "A4" and r["sizes"][0]["count"] == 4 and not r["uniform"] and r["suggested_size"] == "A4"
          and "1 × Letter" in r["summary"], "pdf_page_sizes", r)
    r, err, _ = c.call("pages_resize", path=lay)
    check(not err and r["output"] == W("lay (resized).pdf") and r["changed_pages"] == 6 and r["sizes_after"] == "5 × A4, 1 × A4 landscape", "pages_resize to A4", r)
    check("Beta two" in text_of(c, W("lay (resized).pdf"), "2"), "pages_resize keeps text searchable")
    r, err, _ = c.call("pages_resize", path=lay)
    check(err and "already exists" in r["_error"], "pages_resize refuses to overwrite", r)
    r, err, _ = c.call("pages_resize", path=lay, only_differing=True, orientation="portrait", output=W("lay-p.pdf"))
    check(not err and r["changed_pages"] == 2 and r["sizes_after"] == "6 × A4", "pages_resize only_differing + portrait", r)
    r, err, _ = c.call("pages_resize", path=lay, width=100, height=150, unit="mm", scaling="fill", output=W("lay-c.pdf"))
    check(not err and r["sizes_after"].startswith("5 × 100 × 150 mm"), "pages_resize custom mm size", r)
    for bad, why in [(dict(size="A9"), "must be one of"), (dict(width=100), "both"), (dict(size="A5", like_page=1), "one target"),
                     (dict(like_page=9), "does not exist"), (dict(scaling="zoom"), "must be one of"), (dict(margin=-1), "between")]:
        r, err, _ = c.call("pages_resize", path=lay, output=W("bad.pdf"), **bad)
        check(err and why in r.get("_error", ""), "pages_resize rejects %s" % bad, r)
    r, err, _ = c.call("pages_stamp", path=lay, footer_center="Page {page} of {pages}", header_left="{file}", skip_first=True)
    out = W("lay (numbered).pdf")
    check(not err and r["stamped_pages"] == 5 and "Page 1 of 5" in text_of(c, out, "2") and "lay" in text_of(c, out, "2")
          and "Page" not in text_of(c, out, "1"), "pages_stamp header/footer with tokens", r)
    r, err, _ = c.call("pages_stamp", path=lay, output=W("bad.pdf"))
    check(err and "at least one" in r["_error"], "pages_stamp needs text", r)
    r, err, _ = c.call("pdf_watermark", path=lay, text="CONFIDENTIAL", opacity=0.5, pages="1")
    out = W("lay (watermarked).pdf")
    d, e2, _ = c.call("compare_pages", path=lay, page=1, other_path=out, other_page=1)
    check(not err and r["watermarked_pages"] == 1 and "CONFIDENTIAL" in text_of(c, out, "1") and not e2 and d["changed_fraction"] > 0.01,
          "pdf_watermark text", (r, d))
    r, err, _ = c.call("pdf_watermark", path=lay, text="X", image=W("red.png"), output=W("bad.pdf"))
    check(err and "not both" in r["_error"], "pdf_watermark text or image", r)
    r, err, _ = c.call("pdf_watermark", path=lay, image=W("red.png"), placement="tile", output=W("lay-wi.pdf"))
    check(not err and r["watermarked_pages"] == 6, "pdf_watermark image tiled", r)
    r, err, _ = c.call("pages_nup", path=lay, per_sheet=4, border=True)
    check(not err and r["pages"] == 2 and r["sheets"] == [[1, 2, 3, 4], [5, 6, None, None]] and "Echo five" in text_of(c, W("lay (4-up).pdf"), "2"),
          "pages_nup 4 per sheet", r)
    r, err, _ = c.call("pages_nup", path=lay, per_sheet=3, output=W("bad.pdf"))
    check(err and "2, 4, 6, 9 or 16" in r["_error"], "pages_nup rejects 3", r)
    r, err, _ = c.call("pages_booklet", path=lay)
    check(not err and r["pages"] == 4 and r["sheets"] == [[None, 1], [2, None], [6, 3], [4, 5]], "pages_booklet imposition (padded)", r)
    r, err, _ = c.call("pages_halve", path=lay, pages="4")
    i2, _, _ = c.call("pdf_page_sizes", path=W("lay (halved).pdf"))
    check(not err and r["pages"] == 7 and r["new_pages"] == 2 and "2 × A5" in i2.get("summary", ""), "pages_halve", (r, i2))
    r, err, _ = c.call("pages_remove_blank", path=lay, dry_run=True)
    check(not err and r["blank_pages"] == [3] and not r["written"] and not os.path.exists(W("lay (no blanks).pdf")), "pages_remove_blank dry run", r)
    r, err, _ = c.call("pages_remove_blank", path=lay)
    check(not err and r["removed_pages"] == [3] and r["pages"] == 5, "pages_remove_blank", r)
    parts = W("parts")
    os.makedirs(parts)
    r, err, _ = c.call("pdf_split", path=lay, every=2, output_dir=parts)
    check(not err and r["files"] == 3 and os.path.exists(os.path.join(parts, "lay (part 3).pdf")), "pdf_split every 2", r)
    before = sorted(os.listdir(parts))
    r, err, _ = c.call("pdf_split", path=lay, every=2, output_dir=parts)
    check(err and "already exists" in r["_error"] and sorted(os.listdir(parts)) == before, "pdf_split never overwrites", r)
    r, err, _ = c.call("pdf_split", path=lay, every=2, output_dir=parts, overwrite=True)
    check(err and "Unknown argument" in r["_error"], "pdf_split has no overwrite", r)
    r, err, _ = c.call("pdf_split", path=lay, odd_even=True, output_dir=parts)
    check(not err and [o["pages"] for o in r["outputs"]] == [3, 3] and r["outputs"][0]["output"].endswith("lay (odd pages).pdf"), "pdf_split odd/even", r)
    r, err, _ = c.call("pdf_split", path=lay, bookmarks=True, output_dir=parts)
    check(not err and [os.path.basename(o["output"]) for o in r["outputs"]] == ["lay (01 Start).pdf", "lay (02 Later).pdf"], "pdf_split by bookmarks", r)
    r, err, _ = c.call("pdf_split", path=lay, ranges=["1-2", "5"], output_dir=parts)
    check(not err and os.path.basename(r["outputs"][0]["output"]) == "lay (pages 1-2).pdf", "pdf_split ranges", r)
    r, err, _ = c.call("pdf_split", path=lay, max_mb=0.01, output_dir=W("imgs"))
    check(not err and r["files"] >= 2, "pdf_split by size", r)
    r, err, _ = c.call("pdf_split", path=lay, every=2, odd_even=True, output_dir=parts)
    check(err and "exactly one" in r["_error"], "pdf_split one mode", r)
    r, err, _ = c.call("pdf_extract_images", path=lay)
    check(not err and r["count"] == 1 and r["files"][0]["pixels"] == [4, 3] and r["files"][0]["file"].endswith("page-1-1.png"), "pdf_extract_images", r)
    r, err, _ = c.call("pdf_extract_images", path=lay)
    check(err and "already exists" in r["_error"], "pdf_extract_images refuses existing files", r)
    r, err, _ = c.call("pdf_extract_images", path=lay, overwrite=True)
    check(not err and r["count"] == 1, "pdf_extract_images overwrite", r)
    # hostile numbers: every numeric argument of the page tools gives a tool error, never a crash
    num_args = {"pages_resize": ["width", "height", "margin"], "pages_stamp": ["font_size", "margin", "first_number"],
                "pdf_watermark": ["font_size", "image_scale", "angle", "opacity"], "pages_nup": ["per_sheet", "margin", "gutter"],
                "pages_booklet": ["margin", "gutter"], "pages_remove_blank": ["threshold"], "pdf_split": ["every", "max_mb"]}
    base = {"pages_resize": {}, "pages_stamp": {"footer_center": "x"}, "pdf_watermark": {"text": "x"}, "pages_nup": {}, "pages_booklet": {},
            "pages_remove_blank": {"dry_run": True}, "pdf_split": {"output_dir": W("imgs")}}
    hostile = []
    for tool, keys in num_args.items():
        for k in keys:
            for v in [1e21, -1e21, -5, "NaN", "Infinity", 1e14]:
                if (k, v) in (("angle", -5), ("every", 1e14)):
                    continue   # valid values
                args = dict(base[tool], path=lay, output=W("hostile.pdf")) if tool != "pdf_split" else dict(base[tool], path=lay)
                if k in ("width", "height"):
                    args.update(width=v, height=v)
                else:
                    args[k] = v
                r, err, _ = c.call(tool, **args)
                if not err:
                    hostile.append((tool, k, v))
                for f in (W("hostile.pdf"),):
                    if os.path.exists(f):
                        os.remove(f)
    check(not hostile and c.request("ping")["result"] == {}, "page tools reject 1e21, NaN, negative and huge numbers (server alive)", hostile)
    r, err, _ = c.call("pdf_split", path=lay, max_mb=1e14, output_dir=W("imgs"))
    check(err and "between 0.01 and 100000" in r["_error"], "pdf_split max_mb bounded before the byte conversion", r)
    # long range lists: names cut to a valid length, part number kept, all files written
    many = W("many.pdf")
    layout_pdf(many, [(200, 200, txt(b"P%d" % i)) for i in range(200)])
    odd = ",".join(str(i) for i in range(1, 201, 2))
    longparts = W("longparts")
    os.makedirs(longparts)
    r, err, _ = c.call("pdf_split", path=many, ranges=[odd, "2-200"], output_dir=longparts)
    names = [os.path.basename(o["output"]) for o in r.get("outputs", [])] if not err else []
    check(not err and len(odd) > 300 and len(names) == 2 and all(len(n.encode()) <= 255 for n in names) and "part 1" in names[0]
          and names[1] == "many (pages 2-200).pdf" and sorted(os.listdir(longparts)) == sorted(names), "pdf_split cuts long range names", (r, names))
    # hand-made images: absurd 2^32 x 2^32 size (skipped), inline image (counted), soft mask (alpha dropped)
    odd_img = W("oddimg.pdf")
    write_pdf(odd_img, [
        b"<< /Type /Catalog /Pages 2 0 R >>", b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Contents 4 0 R /Resources << /XObject << /Im1 5 0 R /Im2 6 0 R >> >> >>",
        pdf_stream(b"q 20 0 0 20 100 100 cm BI /W 2 /H 2 /CS /G /BPC 8 ID \x00\xff\xff\x00 EI Q q 30 0 0 30 200 200 cm /Im1 Do Q q 10 0 0 10 300 300 cm /Im2 Do Q"),
        pdf_stream(bytes([200, 30, 30] * 4), b"/Type /XObject /Subtype /Image /Width 4294967296 /Height 4294967296 /ColorSpace /DeviceRGB /BitsPerComponent 8 "),
        pdf_stream(bytes([10, 20, 30] * 4), b"/Type /XObject /Subtype /Image /Width 2 /Height 2 /ColorSpace /DeviceRGB /BitsPerComponent 8 /SMask 7 0 R "),
        pdf_stream(bytes([0, 255, 128, 64]), b"/Type /XObject /Subtype /Image /Width 2 /Height 2 /ColorSpace /DeviceGray /BitsPerComponent 8 "),
    ])
    r, err, _ = c.call("pdf_extract_images", path=odd_img, output_dir=W("oddimgs"))
    check(not err and r["count"] == 1 and r["skipped"] == 1 and r["inline_images"] == 1 and r["alpha_dropped"] == 1
          and r["files"][0].get("alpha_dropped") is True, "pdf_extract_images: absurd size skipped, inline counted, alpha reported", r)

    # --- annotations, images, signatures ---
    kinds = [dict(kind="highlight", match="Invoice"), dict(kind="underline", rect=[72, 600, 100, 12]), dict(kind="strikeout", match="customer"),
             dict(kind="note", point=[500, 780], text="Check this"), dict(kind="rectangle", rect=[60, 500, 120, 60], fill="#FFEE0080"),
             dict(kind="ellipse", rect=[200, 500, 80, 60]), dict(kind="line", points=[[60, 480], [300, 480]]),
             dict(kind="arrow", points=[[60, 460], [300, 440]], color="blue"), dict(kind="ink", points=[[60, 400], [90, 420], [120, 400], [150, 430]]),
             dict(kind="text_box", rect=[300, 700, 200, 40], text="Approved", font_size=16, color="green")]
    cur = doc
    for k, spec in enumerate(kinds):
        out = W("ann%d.pdf" % k)
        r, err, _ = c.call("annotate_add", path=cur, page=1, output=out, **spec)
        check(not err and r["added"] >= 1, "annotate_add " + spec["kind"], r)
        cur = out if not err else cur
    i2, _, _ = c.call("pdf_info", path=cur)
    check(i2.get("annotations", 0) >= len(kinds), "annotations survive save", i2.get("annotations"))
    r, err, _ = c.call("compare_pages", path=doc, page=1, other_path=cur)
    check(not err and r["changed_fraction"] > 0.005, "annotations visible in render", r)
    r, err, _ = c.call("image_add", path=doc, image=W("red.png"), page=1, rect=[400, 100, 120, 120], output=W("img.pdf"))
    check(not err and abs(r["rect"][3] - 80) < 1, "image_add keeps aspect", r)
    r, err, _ = c.call("signature_list")
    check(not err and r["count"] == 1, "signature_list", r)
    r, err, _ = c.call("signature_add", path=doc, name="test signature", page=1, center=[300, 150], output=W("sig.pdf"))
    check(not err and r["signature"] == "Test Signature", "signature_add", r)
    r, err, _ = c.call("signature_add", path=doc, name="nobody", page=1, center=[300, 150], output=W("sig2.pdf"))
    check(err and "Test Signature" in r["_error"], "signature_add unknown name lists saved ones", r)

    # --- text edit ---
    r, err, _ = c.call("text_replace", path=doc, page=1, match="2024", text="2025", output=W("rep.pdf"))
    check(not err and "2025" in r["new_text"] and r["original_removed"] is False and "note" in r, "text_replace match", r)
    r2, _, _ = c.call("compare_pages", path=doc, page=1, other_path=W("rep.pdf"))
    check(0 < r2.get("changed_fraction", 0) < 0.02, "text_replace changes only that line", r2)
    r, err, _ = c.call("text_replace", path=doc, page=1, match="SECRETWORD", text="client", redact_original=True, output=W("rep2.pdf"))
    t = text_of(c, W("rep2.pdf"), "1")
    check(not err and "SECRETWORD" not in t and r["original_removed"], "text_replace redact_original removes old text", t[:80])
    r, err, _ = c.call("text_move", path=doc, page=1, line=2, by=[0, -30], output=W("mv.pdf"))
    check(not err and r["to"][1] < r["from"][1], "text_move", r)
    # --- region move (picture stamp from image_add + page text) ---
    r, err, _ = c.call("region_move", path=W("img.pdf"), page=1, rect=[390, 90, 140, 140], dx=0, dy=400, output=W("rm.pdf"))
    check(not err and r["output"] == W("rm.pdf") and r["rect"][1] == 490 and r["original_removed"] is False and "note" in r, "region_move", r)
    r2, _, _ = c.call("compare_pages", path=W("img.pdf"), page=1, other_path=W("rm.pdf"))
    check(0.005 < r2.get("changed_fraction", 0) < 0.2, "region_move changes the page (picture moved)", r2)
    ln = c.call("text_list_lines", path=doc, page=1)[0]["lines"][0]
    lr = [ln["rect"][0] - 4, ln["rect"][1] - 4, ln["rect"][2] + 8, ln["rect"][3] + 8]
    r, err, _ = c.call("region_move", path=doc, page=1, rect=lr, dx=0, dy=-120)
    check(not err and r["output"] == W("notes (edited).pdf") and ln["text"].strip() in text_of(c, r["output"], "1"), "region_move default output, original text stays in the file", r)
    r, err, _ = c.call("region_move", path=doc, page=1, rect=lr, dx=0, dy=-120)
    check(err and "already exists" in r["_error"], "region_move overwrite refusal", r)
    r, err, _ = c.call("region_move", path=W("img.pdf"), page=1, rect=[390, 90, 140, 140], dx=0, dy=0, output=W("rm0.pdf"))
    check(err and "nothing to move" in r["_error"] and not os.path.exists(W("rm0.pdf")), "region_move dx=dy=0 -> isError, nothing written", r)
    r, err, _ = c.call("region_move", path=W("img.pdf"), page=1, rect=[300, 300, 3, 3], dx=10, dy=0, output=W("rm2.pdf"))
    check(err and "at least" in r["_error"], "region_move tiny area -> isError", r)
    r, err, _ = c.call("region_move", path=W("img.pdf"), page=1, rect=[4, 4, 40, 30], dx=10, dy=0, output=W("rm3.pdf"))
    check(not err and r["output"] is None and not os.path.exists(W("rm3.pdf")), "region_move plain paper writes nothing", r)
    r, err, _ = c.call("text_replace", path=doc, page=1, line=2, match="x", text="y")
    check(err and "exactly one" in r["_error"], "text_replace ambiguous target -> isError", r)

    # --- redaction ---
    r, err, _ = c.call("redact", path=doc, query="secretword")
    red = W("notes (redacted).pdf")
    check(not err and r["output"] == red and r["pages_affected"] == "1" and r["verified_gone"], "redact by text", r)
    t = text_of(c, red, ocr="never")
    raw = open(red, "rb").read()
    check("SECRETWORD" not in t.upper() and b"SECRETWORD" not in raw and b"secretword" not in raw.lower(), "redacted word gone from text and bytes")
    check("Invoice" in text_of(c, red, "1"), "rest of the page keeps an OCR text layer")
    r, err, _ = c.call("redact", path=doc, areas=[{"page": 2, "rect": [0, 0, 595, 421]}], output=W("red2.pdf"))
    check(not err and r["pages_affected"] == "2", "redact by area", r)
    r, err, _ = c.call("redact", path=doc, query="nothing-like-this")
    check(not err and r["output"] is None, "redact without matches writes nothing", r)

    # --- forms ---
    form = W("form.pdf")
    form_pdf(form)
    r, err, _ = c.call("form_list", path=form)
    f = {x["name"]: x for x in r.get("fields", [])}
    check(not err and set(f) == {"full_name", "agree", "colour"} and f["agree"]["type"] == "checkbox" and f["colour"]["options"] == ["Red", "Green", "Blue"],
          "form_list", r)
    r, err, _ = c.call("form_fill", path=form, values={"full_name": "Ada Lovelace", "agree": True, "colour": "green"}, output=W("filled.pdf"))
    check(not err and len(r["filled"]) == 3, "form_fill", r)
    r, err, _ = c.call("form_list", path=W("filled.pdf"))
    f = {x["name"]: x for x in r.get("fields", [])}
    check(f.get("full_name", {}).get("value") == "Ada Lovelace" and f["agree"]["value"] is True and f["colour"]["value"] == "Green", "form values persist", f)
    r, err, _ = c.call("form_fill", path=form, values={"nope": "x"})
    check(err and "full_name" in r["_error"], "form_fill unknown field lists fields", r)
    r, err, _ = c.call("form_fill", path=form, values={"colour": "Purple"})
    check(err and "Options" in r["_error"], "form_fill bad option", r)
    r, err, _ = c.call("form_fill", path=form, values={"full_name": "Flat Name"}, flatten=True, output=W("flat.pdf"))
    r2, _, _ = c.call("form_list", path=W("flat.pdf"))
    check(not err and r2.get("count") == 0 and "Flat Name" in text_of(c, W("flat.pdf")), "form_fill flatten", (r, r2))

    # --- protection ---
    r, err, _ = c.call("protect", path=doc, user_password="open sesame", owner_password="owner-pw", permissions={"printing": True, "copying": False}, output=W("prot.pdf"))
    check(not err and r["encryption"] == "AES-256", "protect", r)
    r, err, _ = c.call("pdf_info", path=W("prot.pdf"))
    check(not err and r["encrypted"] and r["locked"], "pdf_info reports encrypted + locked", r)
    r, err, _ = c.call("pdf_get_text", path=W("prot.pdf"))
    check(err and "password" in r["_error"], "locked file needs password", r)
    r, err, _ = c.call("pdf_get_text", path=W("prot.pdf"), password="wrong")
    check(err and "wrong" in r["_error"] and "open sesame" not in r["_error"], "wrong password -> isError, no echo", r)
    check("SECRETWORD" in text_of(c, W("prot.pdf"), "1", password="open sesame"), "get_text with password")
    r, err, _ = c.call("pages_rotate", path=W("prot.pdf"), password="open sesame", degrees=180, output=W("prot-rot.pdf"))
    i2, _, _ = c.call("pdf_info", path=W("prot-rot.pdf"))
    check(not err and r.get("protected") and i2["locked"], "edits keep protection", (r, i2))
    r, err, _ = c.call("unprotect", path=W("prot.pdf"), password="open sesame", output=W("unprot.pdf"))
    i2, _, _ = c.call("pdf_info", path=W("unprot.pdf"))
    check(not err and i2["encrypted"] is False and i2["pages"] == n, "unprotect", (r, i2))
    r, err, _ = c.call("protect", path=doc, user_password="pässwort")
    check(err and "ASCII" in r["_error"], "non-ASCII password rejected", r)
    r, err, _ = c.call("pages_resize", path=W("prot.pdf"), output=W("bad.pdf"))
    check(err and "password" in r["_error"], "pages_resize: protected file needs the password", r)
    r, err, _ = c.call("pages_nup", path=W("prot.pdf"), password="open sesame", per_sheet=2, output=W("prot-nup.pdf"))
    i2, _, _ = c.call("pdf_info", path=W("prot-nup.pdf"))
    check(not err and r.get("protected") and i2["locked"], "pages_nup keeps protection", (r, i2))

    # --- round 2: compare, bookmarks, straighten, colours, flatten, rasterise, overlay, poster ---
    v1, v2 = W("v1.pdf"), W("v2.pdf")
    layout_pdf(v1, [(595, 842, txt(b"Alpha one")), (595, 842, txt(b"Same page"))])
    layout_pdf(v2, [(595, 842, txt(b"Alpha two")), (595, 842, txt(b"Same page"))])
    r, err, _ = c.call("pdf_compare", path=v1, other_path=v2)
    check(not err and r["changed_pages"] == 1 and r["pages"][0]["page"] == 1 and r["pages"][0]["added"] == ["two"] and r["pages"][0]["removed"] == ["one"]
          and r["pages"][0]["regions"] and r["summary"].startswith("1 page changed, 1 words added, 1 removed") and "output" not in r, "pdf_compare report", r)
    r, err, _ = c.call("pdf_compare", path=v1, other_path=v1)
    check(not err and r["identical"] and r["changed_pages"] == 0, "pdf_compare identical", r)
    r, err, _ = c.call("pdf_compare", path=v1, other_path=v2, output=W("cmp.pdf"))
    check(not err and r["overlay"]["output"] == W("cmp.pdf") and r["overlay"]["pages"] == 1 and "Alpha two" in text_of(c, W("cmp.pdf")), "pdf_compare overlay PDF", r)
    r, err, _ = c.call("pdf_compare", path=v1, other_path=v2, output=W("cmp.pdf"))
    check(err and "already exists" in r["_error"], "pdf_compare never overwrites", r)
    r, err, _ = c.call("pdf_compare", path=v1, other_path=v2, output=v2, overwrite=True)
    check(err and "input" in r["_error"], "pdf_compare output may not be an input", r)
    r, err, _ = c.call("compare_pages", path=v1, page=1, other_path=v2)
    check(not err and r["regions"] and r["regions"][0][1] > 480, "compare_pages reports regions", r)

    r, err, _ = c.call("outline_get", path=lay)
    check(not err and [e["title"] for e in r["entries"]] == ["Start", "Later"] and [e["page"] for e in r["entries"]] == [1, 4], "outline_get", r)
    tree = [{"title": "Part", "page": 1, "open": True, "children": [{"title": "Sub", "page": 2, "top": 400}]}, {"title": "Web", "url": "https://example.com/x"}]
    r, err, _ = c.call("outline_set", path=lay, entries=tree, output=W("bm.pdf"))
    check(not err and r["bookmarks"] == 3, "outline_set", r)
    r, err, _ = c.call("outline_get", path=W("bm.pdf"))
    e = r.get("entries", [])
    check(not err and len(e) == 2 and e[0]["open"] and e[0]["children"][0]["title"] == "Sub" and e[0]["children"][0]["page"] == 2
          and abs(e[0]["children"][0]["top"] - 400) < 1 and e[1]["url"] == "https://example.com/x" and r["count"] == 3, "outline_set survives the written file", r)
    r, err, _ = c.call("outline_set", path=lay, entries=tree, output=W("bm.pdf"))
    check(err and "already exists" in r["_error"], "outline_set never overwrites", r)
    for bad, why in [([{"title": "x", "page": 99}], "1 to 6"), ([{"page": 1}], "title"), ([{"title": "x", "page": 1.5}], "whole number"),
                     ([{"title": "x", "bogus": 1}], "unknown key"), ([{"title": "x", "url": "javascript:alert(1)"}], "http")]:
        r, err, _ = c.call("outline_set", path=lay, entries=bad, output=W("bad.pdf"))
        check(err and why in r.get("_error", ""), "outline_set rejects %s" % bad, r)
    r, err, _ = c.call("outline_set", path=W("bm.pdf"), entries=[], output=W("bm-none.pdf"))
    r2, _, _ = c.call("outline_get", path=W("bm-none.pdf"))
    check(not err and r2.get("count") == 0, "outline_set [] removes bookmarks", r2)
    r, err, _ = c.call("outline_set", path=W("prot.pdf"), password="open sesame", entries=tree, output=W("bm-prot.pdf"))
    r2, _, _ = c.call("outline_get", path=W("bm-prot.pdf"), password="open sesame")
    check(not err and r.get("protected") and r2.get("count") == 3, "outline_set on a protected file keeps protection and bookmarks", (r, r2))
    r, err, _ = c.call("outline_generate", path=doc)
    check(not err and r["count"] >= 1 and r["candidates"][0]["title"] == "Report" and r["candidates"][0]["level"] == 0 and r["entries"][0]["title"] == "Report",
          "outline_generate finds the heading", r)

    # Striped "scan" turned by 4 degrees
    sw, sh, ang = 600, 800, math.radians(4)
    rows = []
    for y in range(sh):
        row = bytearray(b"\xff" * sw)
        for x in range(sw):
            dx, dy = x - sw / 2, y - sh / 2
            u, v = dx * math.cos(ang) - dy * math.sin(ang), dx * math.sin(ang) + dy * math.cos(ang)
            if -250 < u < 250 and -330 < v < 330 and int(v + 400) % 28 < 9 and int(u + 400) % 50 < 40:
                row[x] = 20
        rows.append(b"\x00" + bytes(row))
    def chunk(t, d):
        return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xFFFFFFFF)
    open(W("skew.png"), "wb").write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", sw, sh, 8, 0, 0, 0, 0))
                                   + chunk(b"IDAT", zlib.compress(b"".join(rows))) + chunk(b"IEND", b""))
    r, err, _ = c.call("convert_to_pdf", path=W("skew.png"), output=W("skew.pdf"))
    r, err, _ = c.call("pages_deskew", path=W("skew.pdf"), dry_run=True)
    est = r.get("pages", [{}])[0]
    check(not err and abs(abs(est.get("angle", 0)) - 4) < 0.5 and est["straightened"] and r["written"] is False, "pages_deskew dry run finds 4 degrees", r)
    r, err, _ = c.call("pages_deskew", path=W("skew.pdf"))
    check(not err and r["straightened_pages"] == 1 and r["output"] == W("skew (straightened).pdf"), "pages_deskew writes", r)
    r, err, _ = c.call("pages_deskew", path=W("skew (straightened).pdf"), dry_run=True)
    check(not err and abs(r["pages"][0]["angle"]) < 0.5, "pages_deskew result is straight", r)
    r, err, _ = c.call("pages_deskew", path=W("skew.pdf"))
    check(err and "already exists" in r["_error"], "pages_deskew never overwrites", r)
    r, err, _ = c.call("pages_deskew", path=lay, dry_run=True)
    check(not err and r["would_change"] == 0 and r["pages"][1]["skipped"] == "no_image", "pages_deskew skips vector pages", r)

    r, err, _ = c.call("pdf_colors", path=lay, mode="grayscale", dpi=72, text_layer="keep", pages="1-2")
    check(not err and r["changed_pages"] == 2 and r["text_layer_pages"] == [1, 2] and "images" in r["note"] and "Alpha one" in text_of(c, r["output"], "1"),
          "pdf_colors grayscale keeps text", r)
    r, err, _ = c.call("pdf_colors", path=lay, mode="grayscale")
    check(err and "already exists" in r["_error"], "pdf_colors never overwrites", r)
    r, err, _ = c.call("pdf_colors", path=lay, mode="bw", brightness=0.5, output=W("bad.pdf"))
    check(err and "only applies" in r["_error"], "pdf_colors rejects options of another mode", r)
    r, err, _ = c.call("pdf_colors", path=lay, mode="invert", dpi=601, output=W("bad.pdf"))
    check(err and "dpi" in r["_error"], "pdf_colors dpi cap", r)
    r, err, _ = c.call("pdf_rasterize", path=W("filled.pdf"), dpi=72, text_layer="keep", output=W("raster.pdf"))
    r2, _, _ = c.call("form_list", path=W("raster.pdf"))
    check(not err and r["changed_pages"] == 1 and r2.get("count") == 0 and "Form test page" in text_of(c, W("raster.pdf")), "pdf_rasterize burns the form in", (r, r2))

    r, err, _ = c.call("pdf_flatten", path=W("filled.pdf"), output=W("flat2.pdf"))
    r2, _, _ = c.call("form_list", path=W("flat2.pdf"))
    check(not err and r["flattened_pages"] == 1 and r2.get("count") == 0 and "Ada Lovelace" in text_of(c, W("flat2.pdf")), "pdf_flatten burns field values in as text", (r, r2))
    r, err, _ = c.call("pdf_flatten", path=lay, output=W("bad.pdf"))
    check(err and "Nothing to flatten" in r["_error"], "pdf_flatten without annotations", r)
    r, err, _ = c.call("pdf_flatten", path=W("filled.pdf"), output=W("flat2.pdf"))
    check(err and "already exists" in r["_error"], "pdf_flatten never overwrites", r)

    head = W("head.pdf")
    layout_pdf(head, [(595, 842, b"0 0 1 rg 0 742 595 100 re f BT /F1 30 Tf 72 780 Td (LETTERHEAD) Tj ET")])
    r, err, _ = c.call("pdf_overlay", path=lay, overlay_path=head)
    t1 = text_of(c, r.get("output", ""), "1") if not err else ""
    check(not err and r["overlaid_pages"] == 6 and "LETTERHEAD" in t1 and "Alpha one" in t1, "pdf_overlay letterhead", r)
    _, _, im = c.call("pdf_render_page", path=r["output"], page=1, dpi=36) if not err else (None, None, [])
    check(bool(im), "pdf_overlay output renders")
    r, err, _ = c.call("pdf_overlay", path=lay, overlay_path=head, output=head, overwrite=True)
    check(err and "input" in r["_error"], "pdf_overlay never writes over the overlay file", r)
    r, err, _ = c.call("pdf_overlay", path=lay, overlay_path=head, mode="page_by_page", output=W("ov2.pdf"))
    check(not err and r["overlaid_pages"] == 1, "pdf_overlay page by page", r)

    r, err, _ = c.call("pages_poster", path=lay, page=1)
    check(not err and r["sheets"] == 4 and r["pages"] == 4 and r["scale_percent"] > 170 and "Alpha one" in text_of(c, r["output"], "1"), "pages_poster 2 x 2", r)
    r, err, _ = c.call("pages_poster", path=lay, page=1, columns=3, rows=1, keep_document=True, output=W("poster-doc.pdf"))
    check(not err and r["sheets"] == 3 and r["pages"] == 8, "pages_poster keep_document", r)
    r, err, _ = c.call("pages_poster", path=lay, page=1, columns=1, rows=1, output=W("bad.pdf"))
    check(err and "at least 2" in r["_error"], "pages_poster needs 2 sheets", r)
    r, err, _ = c.call("pages_poster", path=lay, page=99, output=W("bad.pdf"))
    check(err and "page" in r["_error"], "pages_poster missing page", r)
    r, err, _ = c.call("pages_poster", path=lay, page=1)
    check(err and "already exists" in r["_error"], "pages_poster never overwrites", r)
    check(not os.path.exists(W("bad.pdf")), "no output written on rejected calls")

    # --- metadata ---
    r, err, _ = c.call("metadata_set", path=doc, title="Quarterly", author="A. Writer", keywords=["alpha", "beta"], output=W("meta.pdf"))
    check(not err and r["metadata"].get("title") == "Quarterly", "metadata_set", r)
    r, err, _ = c.call("metadata_get", path=W("meta.pdf"))
    check(not err and r["metadata"].get("author") == "A. Writer" and r["metadata"].get("keywords") == ["alpha", "beta"], "metadata_get", r)
    r, err, _ = c.call("metadata_strip", path=W("meta.pdf"), output=W("nometa.pdf"))
    check(not err and "title" in r["removed"] and "title" not in r["remaining"] and "author" not in r["remaining"] and not r["xmp_present"], "metadata_strip", r)

    # --- robustness: huge numbers, output safety, annotations, XMP ---
    for bad_args in ({"page": 1e30}, {"page": -1e30}, {"page": 1e300}, {"page": 1.5}):
        r, err, _ = c.call("pdf_render_page", path=doc, **bad_args)
        check(err and "between 1 and" in r.get("_error", "") or err and "whole" in r.get("_error", ""), "huge/odd page %r -> isError" % (bad_args,), r)
    r, err, _ = c.call("pdf_render_page", path=doc, page=1, dpi=1e30)
    check(err, "huge dpi -> isError", r)
    r, err, _ = c.call("pdf_get_text", path=doc, pages=[1e30])
    check(err, "huge page in pages array -> isError", r)
    r, err, _ = c.call("redact", path=doc, areas=[{"page": 1e30, "rect": [0, 0, 10, 10]}], output=W("never.pdf"))
    check(err and not os.path.exists(W("never.pdf")), "huge area page -> isError", r)
    r, err, _ = c.call("annotate_add", path=doc, kind="rectangle", page=1, rect=[0, 0, 1e300, 10], output=W("never.pdf"))
    check(err and not os.path.exists(W("never.pdf")), "huge rect -> isError", r)
    check(c.request("ping")["result"] == {}, "server still answers after huge numbers")

    r, err, _ = c.call("pages_rotate", path=doc, degrees=90, output=doc, overwrite=True)
    check(err and "input" in r["_error"], "output == input refused (overwrite true)", r)
    link = W("link-to-input.pdf")
    os.symlink(doc, link)
    r, err, _ = c.call("pages_rotate", path=doc, degrees=90, output=link, overwrite=True)
    check(err and "input" in r["_error"], "output symlink to input refused", r)
    r, err, _ = c.call("pages_rotate", path=link, degrees=90, output=doc, overwrite=True)
    check(err and "input" in r["_error"], "input via symlink, output real path refused", r)
    r, err, _ = c.call("pages_rotate", path=doc, degrees=90, output=os.path.join(WORK, ".", "sub", "..", os.path.basename(doc)), overwrite=True)
    check(err and "input" in r["_error"], "output via relative form refused", r)
    folder, name = os.path.split(doc)
    swapped = os.path.join(folder, name.swapcase())
    check(os.path.isdir(folder) and swapped != doc, "case-only fixture: real folder, differently-cased file name", swapped)
    r, err, _ = c.call("pages_rotate", path=doc, degrees=90, output=swapped, overwrite=True)
    check(err and "input" in r.get("_error", ""), "output differing only in file-name case refused as the input", r)
    hard = W("hardlink-to-input.pdf")
    os.link(doc, hard)
    r, err, _ = c.call("pages_rotate", path=doc, degrees=90, output=hard, overwrite=True)
    check(err and "input" in r.get("_error", ""), "output hard link to the input refused", r)
    r, err, _ = c.call("pages_merge", inputs=[doc, W("rot.pdf") if os.path.exists(W("rot.pdf")) else doc], output=doc, overwrite=True)
    check(err and "input" in r["_error"], "merge output == an input refused", r)
    r, err, _ = c.call("pages_rotate", path=doc, degrees=90, output=W("out.txt"))
    check(err and ".pdf" in r["_error"], "non-.pdf output refused", r)
    fifo = W("pipe.pdf")
    os.mkfifo(fifo)
    r, err, _ = c.call("pages_rotate", path=doc, degrees=90, output=fifo, overwrite=True)
    check(err and "regular" in r["_error"], "non-regular output refused", r)
    dang = W("dangling.pdf")
    os.symlink(W("nowhere.pdf"), dang)
    r, err, _ = c.call("pages_rotate", path=doc, degrees=90, output=dang, overwrite=True)
    check(err and not os.path.exists(W("nowhere.pdf")), "dangling symlink output refused", r)
    check("SECRETWORD" in text_of(c, doc, "1"), "input intact after refused writes")
    wr = [t for t in tl if not t["annotations"]["readOnlyHint"]]
    check(len(wr) >= 20 and all(t["annotations"]["destructiveHint"] is True for t in wr), "writing tools: destructiveHint true", len(wr))
    check(all(t["annotations"]["destructiveHint"] is False for t in tl if t["annotations"]["readOnlyHint"]), "read-only tools: destructiveHint false")

    xp = W("xmp.pdf")
    xmp_pdf(xp)
    r, err, _ = c.call("metadata_get", path=xp)
    check(not err and r["metadata"]["xmp_present"], "fixture really has XMP", r)
    r, err, _ = c.call("redact", path=xp, query="XMPWORD", output=W("xmp-red.pdf"))
    raw = open(W("xmp-red.pdf"), "rb").read() if not err else b"<x:xmpmeta"
    check(not err and r.get("metadata_cleared") is True and b"<x:xmpmeta" not in raw and b"XMPTITLE" not in raw and b"INFOTITLE" not in raw
          and b"INFOAUTHOR" not in raw, "redact removes XMP and Info bytes", r)
    r, err, _ = c.call("metadata_strip", path=xp, output=W("xmp-strip.pdf"))
    raw = open(W("xmp-strip.pdf"), "rb").read() if not err else b"<x:xmpmeta"
    check(not err and b"<x:xmpmeta" not in raw and b"XMPTITLE" not in raw and not r["xmp_present"], "metadata_strip removes XMP", r)
    check(b"<x:xmpmeta" in open(xp, "rb").read(), "XMP input untouched")
    r, err, _ = c.call("protect", path=xp, user_password="xmp pw", output=W("xmp-prot.pdf"))
    check(not err, "protect XMP fixture", r)
    r, err, _ = c.call("redact", path=W("xmp-prot.pdf"), password="xmp pw", query="XMPWORD", output=W("xmp-prot-red.pdf"))
    check(not err and r.get("protected") and r.get("metadata_cleared") is True, "protected + redact on XMP file verified and written", r)
    r, err, _ = c.call("unprotect", path=W("xmp-prot-red.pdf"), password="xmp pw", output=W("xmp-prot-red-open.pdf"))
    raw = open(W("xmp-prot-red-open.pdf"), "rb").read() if not err else b"<x:xmpmeta"
    m, err2, _ = c.call("metadata_get", path=W("xmp-prot-red-open.pdf"))
    check(not err and not err2 and b"<x:xmpmeta" not in raw and b"XMPTITLE" not in raw and b"INFOTITLE" not in raw
          and not m["metadata"]["xmp_present"], "protected + redact output has no XMP or Info inside the encryption", (r, m))

    # --- input size limit ---
    big = W("big.pdf")
    open(big, "wb").write(open(xp, "rb").read() + b"%" + b"x" * (2 << 20) + b"\n")
    c2 = Client(dict(os.environ, PAPYR_MCP_MAX_MB="1"))
    r, err, _ = c2.call("pdf_info", path=big)
    check(err and "too large" in r["_error"] and "PAPYR_MCP_MAX_MB" in r["_error"], "input over PAPYR_MCP_MAX_MB refused", r)
    biglink = W("big-link.pdf")
    os.symlink(big, biglink)
    r, err, _ = c2.call("pdf_info", path=biglink)
    check(err and "too large" in r.get("_error", ""), "symlink to an input over PAPYR_MCP_MAX_MB refused", r)
    r, err, _ = c2.call("pdf_info", path=xp)
    check(not err, "small input still fine with a low limit", r)
    c2.close()

    # --- input untouched ---
    check(os.path.getsize(doc) > 0 and "SECRETWORD" in text_of(c, doc, "1"), "input file never modified")

    # --- real-world corpus (counts and timings only) ---
    files = sorted(glob.glob(os.path.join(CORPUS, "*.pdf"))) if CORPUS else []
    if files:
        okc, locked, errs, t0 = 0, 0, 0, time.time()
        worst = 0.0
        for p in files:
            s = time.time()
            r, err, _ = c.call("pdf_info", path=p)
            if err:
                errs += 1
                continue
            if r.get("locked"):
                locked += 1
                continue
            a, e1, _ = c.call("pdf_get_text", path=p, pages="1", ocr="never", max_chars=2000)
            b, e2, im = c.call("pdf_render_page", path=p, page=1, dpi=40)
            d, e3, _ = c.call("text_list_lines", path=p, page=1)
            if e1 or e2 or e3 or not im:
                errs += 1
            else:
                okc += 1
            worst = max(worst, time.time() - s)
        print("corpus: %d files, %d ok, %d locked, %d errors, %.1fs total, slowest %.1fs" % (len(files), okc, locked, errs, time.time() - t0, worst))
        check(errs == 0, "corpus files readable via MCP", errs)

    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    sys.dont_write_bytecode = True
    import mcp_skills
    mcp_skills.run(sys.modules[__name__], c)
    code = c.close()
    check(code == 0, "stdin EOF -> clean exit 0", code)
    print("%d checks, %d failed" % (checks, fails))
    print("RESULT: " + ("GREEN" if fails == 0 else "RED"))
    return 0 if fails == 0 else 1


def r_files_first(folder):
    return sorted(glob.glob(os.path.join(folder, "*.png")))[0]


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as e:  # a crash or protocol violation is a red result, not a traceback only
        print("FAIL driver: %r" % (e,))
        print("RESULT: RED")
        sys.exit(1)
