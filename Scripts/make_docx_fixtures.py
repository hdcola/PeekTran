"""Writes the Word samples in Tests/PeekTranCoreTests/Fixtures/Docx/ with python-docx (run by make_docx_fixtures.sh)."""
import sys
from docx import Document
from docx.oxml import OxmlElement
from docx.oxml.ns import qn
from docx.opc.constants import RELATIONSHIP_TYPE as RT
from docx.enum.text import WD_BREAK

out = sys.argv[1]


def add_link(paragraph, url, text):
    r_id = paragraph.part.relate_to(url, RT.HYPERLINK, is_external=True)
    link = OxmlElement("w:hyperlink")
    link.set(qn("r:id"), r_id)
    run = OxmlElement("w:r")
    t = OxmlElement("w:t")
    t.text = text
    run.append(t)
    link.append(run)
    paragraph._p.append(link)


def add_bookmark(paragraph, name, ident):
    start = OxmlElement("w:bookmarkStart")
    start.set(qn("w:id"), str(ident))
    start.set(qn("w:name"), name)
    end = OxmlElement("w:bookmarkEnd")
    end.set(qn("w:id"), str(ident))
    paragraph._p.insert(0, start)
    paragraph._p.append(end)


doc = Document()
doc.add_heading("Service Agreement", level=1)
p = doc.add_paragraph("The ")
p.add_run("Supplier").bold = True
p.add_run(" shall deliver the goods within thirty days.")
add_bookmark(p, "delivery_clause", 11)
p = doc.add_paragraph("See ")
add_link(p, "https://example.com/project", "the project page")
p.add_run(" for details.")
doc.add_heading("Obligations", level=2)
doc.add_paragraph("Pay the invoice promptly", style="List Number")
doc.add_paragraph("Keep the records for seven years", style="List Number")
doc.add_paragraph("Notify us of any change", style="List Number")
doc.add_paragraph("Confidential information", style="List Bullet")
doc.add_paragraph("Trade secrets", style="List Bullet")
p = doc.add_paragraph("Page one ends here.")
p.add_run().add_break(WD_BREAK.PAGE)
doc.add_paragraph("This paragraph follows a page break.")
table = doc.add_table(rows=2, cols=2)
table.style = "Table Grid"
table.cell(0, 0).text = "Item"
table.cell(0, 1).text = "Description of the item"
table.cell(1, 0).text = "Widget"
table.cell(1, 1).text = "A small mechanical device."
doc.add_paragraph("The end of the first section.")
section = doc.add_section()
doc.add_paragraph("A second section starts with this sentence.")
doc.sections[0].header.paragraphs[0].text = "Confidential draft"
doc.sections[0].footer.paragraphs[0].text = "Prepared for internal review"
doc.save(out + "/python-docx-contract.docx")
