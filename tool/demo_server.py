"""Loopback-only Calibre-Web-shaped catalog for trying Olson EBooks."""

import io
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit
from xml.sax.saxutils import escape


BOOKS = [
    (1, "Pride and Prejudice", "Jane Austen", "Fiction", "1342"),
    (2, "Alice’s Adventures in Wonderland", "Lewis Carroll", "Fantasy", "11"),
    (3, "The Wonderful Wizard of Oz", "L. Frank Baum", "Fantasy", "55"),
    (4, "Frankenstein", "Mary Shelley", "Gothic", "84"),
]


def feed(entries):
    return f'<feed xmlns="http://www.w3.org/2005/Atom"><title>Olson EBooks · Demo</title>{"".join(entries)}</feed>'


def subsection(path, name):
    return f'<entry><id>{path}</id><title>{name}</title><link type="application/atom+xml" href="{path}"/></entry>'


def book_entry(book):
    number, title, author, tag, gutenberg = book
    return f"""<entry><id>urn:gutenberg:{gutenberg}</id><title>{escape(title)}</title>
      <author><name>{escape(author)}</name></author><category term="{tag}"/>
      <content type="text">A public-domain edition from Project Gutenberg.</content>
      <link rel="http://opds-spec.org/image" href="/opds/cover/{number}" type="image/jpeg"/>
      <link rel="http://opds-spec.org/acquisition" href="/opds/download/{number}/epub/" title="EPUB" type="application/epub+zip"/>
      {f'<link rel="http://opds-spec.org/acquisition" href="/opds/download/{number}/pdf/" title="PDF" type="application/pdf"/>' if number == 1 else ''}
      </entry>"""


def cover(book):
    from PIL import Image, ImageDraw, ImageFont
    from textwrap import wrap
    number, title, author, _, _ = book
    color = ["#2d5548", "#824737", "#445a77", "#52425e"][number - 1]
    image = Image.new("RGB", (320, 480), color)
    draw = ImageDraw.Draw(image)
    serif = ImageFont.truetype("DejaVuSerif.ttf", 32)
    small = ImageFont.truetype("DejaVuSans.ttf", 16)
    draw.rectangle((14, 14, 306, 466), outline="#e1c785", width=2)
    draw.text((160, 64), "THE GUTENBERG LIBRARY", font=small, anchor="mm", fill="#e1c785")
    draw.multiline_text((160, 220), "\n".join(wrap(title, 16)), font=serif,
                        anchor="mm", align="center", spacing=9, fill="#fff5df")
    draw.text((160, 410), author.upper(), font=small, anchor="mm", fill="#e1c785")
    stream = io.BytesIO()
    image.save(stream, "JPEG", quality=88)
    return stream.getvalue()


class Demo(BaseHTTPRequestHandler):
    def reply(self, data, mime="application/atom+xml; charset=utf-8", code=200, **headers):
        if isinstance(data, str):
            data = data.encode()
        self.send_response(code)
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(len(data)))
        for key, value in headers.items():
            self.send_header(key, value)
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        url = urlsplit(self.path)
        path = url.path.rstrip("/")
        if path == "/opds":
            self.reply(feed(subsection(f"/opds/{key}", name) for key, name in [
                ("new", "Recently added"), ("author", "Authors"),
                ("series", "Series"), ("category", "Categories"), ("shelfindex", "Shelves"),
            ]))
        elif path in {"/opds/new", "/opds/search"} or path.startswith("/opds/shelf/"):
            query = parse_qs(url.query).get("query", [""])[0].casefold()
            self.reply(feed(book_entry(b) for b in BOOKS if query in " ".join(b[1:4]).casefold()))
        elif path == "/opds/author":
            self.reply(feed(subsection(f"/opds/author/{b[0]}", b[2]) for b in BOOKS))
        elif path == "/opds/category":
            self.reply(feed(subsection(f"/opds/category/{tag}", tag) for tag in sorted({b[3] for b in BOOKS})))
        elif path == "/opds/shelfindex":
            self.reply(feed([subsection("/opds/shelf/1", "Public-domain favorites")]))
        elif path == "/opds/series":
            self.reply(feed([]))
        elif path.startswith("/opds/author/"):
            self.reply(feed(book_entry(b) for b in BOOKS if str(b[0]) == path.rsplit("/", 1)[-1]))
        elif path.startswith("/opds/category/"):
            self.reply(feed(book_entry(b) for b in BOOKS if b[3] == path.rsplit("/", 1)[-1]))
        elif path.startswith(("/opds/download/", "/opds/cover/")):
            pieces = path.split("/")
            book = next((b for b in BOOKS if str(b[0]) == pieces[3]), None)
            if book is None:
                self.send_error(404)
            elif pieces[2] == "cover":
                self.reply(cover(book), "image/jpeg")
            elif len(pieces) == 5 and pieces[4] in {"epub", "pdf"}:
                kind = pieces[4]
                file = self.server.fixtures / f"{book[4]}.{kind}"
                if file.is_file():
                    mime = "application/epub+zip" if kind == "epub" else "application/pdf"
                    self.reply(file.read_bytes(), mime)
                else:
                    self.send_error(404, "Demo fixture missing")
            else:
                self.send_error(404)
        elif path == "/login":
            self.reply('<input name="csrf_token" value="demo">', "text/html", **{"Set-Cookie": "session=demo"})
        elif path.startswith("/book/"):
            self.reply("<p>Demo book</p>", "text/html")
        else:
            self.send_error(404)

    def do_POST(self):
        form = parse_qs(self.rfile.read(int(self.headers.get("Content-Length", "0"))).decode())
        if form.get("csrf_token") != ["demo"] or "session=demo" not in self.headers.get("Cookie", ""):
            self.send_error(400)
        elif self.path == "/login":
            self.reply("", "text/html", 302, Location="/")
        elif self.path.startswith("/send/"):
            self.reply('{"type":"danger","message":"Please configure the SMTP mail settings first..."}', "application/json")
        else:
            self.send_error(404)


if __name__ == "__main__":
    server = ThreadingHTTPServer(("127.0.0.1", 8083), Demo)
    server.fixtures = Path(sys.argv[1])
    print("Demo catalog at http://127.0.0.1:8083 (leave username and password blank)", flush=True)
    server.serve_forever()
