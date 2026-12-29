# README picture of an MCP session: runs real papyr-mcp calls on a generated invoice and writes what was sent and
# returned to <work>/transcript.json (drawn by scripts/compose.swift --panel). Usage: python3 -I mcp_panel.py <binary> <work dir>
import base64, json, os, sys

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import mcp_driver as m  # reads <binary> <work dir> from the same arguments

NUMBER = "0012 3456 7890"
work = os.path.abspath(m.WORK)
doc = os.path.join(work, "invoice.pdf")

lines = [(24, 780, "Acme Corporation"), (14, 740, "Invoice 2026-0412"), (12, 712, "Contact: Alex Sample"),
         (12, 690, "Total: 3,575.00"), (12, 668, "Account: " + NUMBER), (12, 646, "Payment is due within 30 days.")]
m.layout_pdf(doc, [(595, 842, b"".join(b"BT /F1 %d Tf 56 %d Td (%s) Tj ET\n" % (s, y, t.encode()) for s, y, t in lines))])

c = m.Client()
c.request("initialize", {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "readme", "version": "1"}})
c.send_raw(json.dumps({"jsonrpc": "2.0", "method": "notifications/initialized"}))


def short(value):
    """File names instead of the work folder's paths."""
    return json.loads(json.dumps(value).replace(work.replace("/", "\\/") + "\\/", "").replace(work + "/", ""))


steps = []


def step(tool, **args):
    result, error, images = c.call(tool, **args)
    if error:
        sys.exit("mcp_panel: %s failed: %s" % (tool, result))
    steps.append({"tool": tool, "args": short(args), "result": short(result)})
    return result, images


found, _ = step("pdf_search", path=doc, query=NUMBER)
done, _ = step("redact", path=doc, query=NUMBER)
after, _ = step("pdf_search", path=done["output"], query=NUMBER)
_, images = step("pdf_render_page", path=done["output"], page=1, dpi=144, crop=[40, 625, 300, 185])
c.close()
if found["count"] != 1 or after["count"] != 0 or not images:
    sys.exit("mcp_panel: unexpected results, no picture")
open(os.path.join(work, "page.png"), "wb").write(base64.b64decode(images[0]["data"]))
json.dump({"request": "Black out the account number %s in invoice.pdf and check that it is gone." % NUMBER, "steps": steps},
          open(os.path.join(work, "transcript.json"), "w"), indent=1)
print(json.dumps(steps))
