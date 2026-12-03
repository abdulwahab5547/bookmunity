"""Builds the Gutenberg catalogue bundled with the app.

The Discover tab used Gutendex (a free third-party API) for Project
Gutenberg, which is often slow or down. The app now searches this
catalogue on the phone instead: instant, and it works while gutenberg.org
or Gutendex are unreachable. Files and covers still come from Gutenberg.

Usage (about 2 minutes; the dump is about 130 MB):

    curl -o /tmp/rdf-files.tar.bz2 \\
      https://gutenberg.pglaf.org/cache/epub/feeds/rdf-files.tar.bz2
    python3 tools/gutenberg_index/build_index.py /tmp/rdf-files.tar.bz2

Writes assets/gutenberg/catalog.json.gz. Rebuild it before a release to
pick up new books and fresh download counts.

Format: {"version": 1, "built": "YYYY-MM-DD", "topics": [...], "books":
[[id, title, authors, languages, downloads, topicMask, issuedYear], ...]}
sorted by downloads (most first). authors are "First Last" names joined
with "; ", languages ISO codes joined with ",". Bit i of topicMask is set
when topics[i] appears in a subject or bookshelf, the same rule Gutendex
uses for its topic filter.
"""

import datetime
import gzip
import json
import os
import re
import sys
import tarfile
import xml.etree.ElementTree as ET

NS = {
    'rdf': 'http://www.w3.org/1999/02/22-rdf-syntax-ns#',
    'dcterms': 'http://purl.org/dc/terms/',
    'pgterms': 'http://www.gutenberg.org/2009/pgterms/',
    'dcam': 'http://purl.org/dc/dcam/',
}

# Keep in sync with GutenbergCatalog.topics in the app.
TOPICS = ['adventure', 'science fiction', 'detective', 'love stories',
          'horror', 'children', 'poetry', 'philosophy', 'history', 'humor']

RDF_ABOUT = '{%s}about' % NS['rdf']
RDF_RESOURCE = '{%s}resource' % NS['rdf']


def display_name(name):
    """'Austen, Jane, 1775-1817' -> 'Jane Austen' (as the app does)."""
    name = re.sub(r'\(.*?\)', '', name)
    parts = [p.strip() for p in re.sub(r'\s+', ' ', name).split(',')]
    parts = [p for p in parts if p and not re.fullmatch(r'[\d\s?\-–BCE.]+', p)]
    if len(parts) == 2:
        return '%s %s' % (parts[1], parts[0])
    return ', '.join(parts)


def parse(data):
    root = ET.fromstring(data)
    ebook = root.find('pgterms:ebook', NS)
    if ebook is None:
        return None
    about = ebook.get(RDF_ABOUT, '')
    match = re.search(r'(\d+)$', about)
    if not match:
        return None
    book_id = int(match.group(1))
    kind = ebook.find('dcterms:type/rdf:Description/rdf:value', NS)
    if kind is None or kind.text != 'Text':
        return None
    if (ebook.findtext('dcterms:rights', '', NS) or '').lower().startswith('copyrighted'):
        return None
    has_epub = any(
        'epub' in (f.findtext('.//rdf:value', '', NS) or '')
        for f in ebook.findall('dcterms:hasFormat/pgterms:file/dcterms:format/rdf:Description', NS)
    )
    if not has_epub:
        return None
    title = ebook.findtext('dcterms:title', '', NS) or ''
    # MARC subfield markers ("Title : $b subtitle") and line breaks.
    title = re.sub(r'\s*\$[a-z]\s*', ' ', title)
    title = re.sub(r'\s+', ' ', title).strip()
    title = re.sub(r'\s+([:;,])', r'\1', title)
    if not title:
        return None
    authors = []
    for agent in ebook.findall('dcterms:creator/pgterms:agent', NS):
        name = agent.findtext('pgterms:name', '', NS)
        if name:
            authors.append(display_name(name))
    languages = [
        v.text for v in ebook.findall('dcterms:language/rdf:Description/rdf:value', NS) if v.text
    ]
    downloads = int(ebook.findtext('pgterms:downloads', '0', NS) or 0)
    labels = [
        v.text or '' for v in ebook.findall('dcterms:subject/rdf:Description/rdf:value', NS)
    ] + [
        v.text or '' for v in ebook.findall('pgterms:bookshelf/rdf:Description/rdf:value', NS)
    ]
    text = ' | '.join(labels).lower()
    mask = 0
    for i, topic in enumerate(TOPICS):
        if topic in text:
            mask |= 1 << i
    issued = ebook.findtext('dcterms:issued', '', NS) or ''
    year = int(issued[:4]) if issued[:4].isdigit() else 0
    return [book_id, title, '; '.join(authors), ','.join(languages), downloads, mask, year]


def main(path):
    books = []
    with tarfile.open(path, 'r:bz2') as archive:
        for member in archive:
            if not member.isfile() or not member.name.endswith('.rdf'):
                continue
            book = parse(archive.extractfile(member).read())
            if book:
                books.append(book)
    books.sort(key=lambda b: (-b[4], b[0]))
    out = os.path.join(os.path.dirname(__file__), '..', '..', 'assets', 'gutenberg', 'catalog.json.gz')
    os.makedirs(os.path.dirname(out), exist_ok=True)
    payload = {
        'version': 1,
        'built': datetime.date.today().isoformat(),
        'topics': TOPICS,
        'books': books,
    }
    with gzip.GzipFile(out, 'wb', compresslevel=9, mtime=0) as f:
        f.write(json.dumps(payload, ensure_ascii=False, separators=(',', ':')).encode('utf-8'))
    print('%d books -> %s (%d bytes)' % (len(books), os.path.normpath(out), os.path.getsize(out)))


if __name__ == '__main__':
    main(sys.argv[1])
