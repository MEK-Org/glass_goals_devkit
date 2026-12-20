// Generates the shared Block-Tree Document v1 fixtures in
// packages/goals_types/test/fixtures/block_tree_document_v1, read by the Dart
// tests (goals_types, goals_core) and the TypeScript tests (goals-core).
//
//   node scripts/generate_block_tree_document_fixtures.mjs [outDir]
//
// Every doc below is written by hand in canonical key order; `canonical` is
// plain JSON.stringify of it, independent of either codec under test.
import {writeFileSync, mkdirSync} from "node:fs";
import {dirname, join} from "node:path";
import {fileURLToPath} from "node:url";

const out =
  process.argv[2] ??
  join(
    dirname(fileURLToPath(import.meta.url)),
    "../packages/goals_types/test/fixtures/block_tree_document_v1",
  );
mkdirSync(out, {recursive: true});

const doc = (blocks) => ({format: "gg-doc", v: 1, blocks});
const p = (s, extra = {}) => ({t: "paragraph", text: {s, ...extra}});
const range = (s, sub, from = 0) => {
  const a = s.indexOf(sub, from);
  if (a < 0) throw new Error(`${sub} not in ${s}`);
  return {a, b: a + sub.length};
};
const at = (s, sub) => {
  const i = s.indexOf(sub);
  if (i < 0) throw new Error(`${sub} not in ${s}`);
  return i;
};

// ---------------------------------------------------------------- valid
const valid = [];
const add = (name, description, d) =>
  valid.push({name, description, doc: d, canonical: JSON.stringify(d)});

add("empty-document", "A document with no blocks.", doc([]));

add("plain-paragraph", "One unstyled paragraph.", doc([p("Hello, world.")]));
add("indented-paragraphs", "Paragraph indentation survives at the root and inside quote and list containers.", doc([
  {...p("Root"), indent: 1},
  {t: "quote", blocks: [{...p("Quoted"), indent: 2}]},
  {t: "list", ordered: false, items: [{blocks: [{...p("Listed"), indent: 3}]}]},
]));

{
  add(
    "every-block-type",
    "Each block type once, with every optional field both present and absent.",
    doc([
      {t: "heading", level: 1, text: {s: "Top heading"}},
      {t: "heading", level: 6, text: {s: "Smallest heading"}},
      p("A paragraph."),
      {t: "quote", blocks: [p("Quoted paragraph.")]},
      {t: "quote", blocks: []},
      {t: "list", ordered: false, items: [{blocks: [p("Bullet")]}, {blocks: []}]},
      {t: "list", ordered: true, items: [{blocks: [p("One")]}]},
      {t: "list", ordered: true, start: 3, items: [{blocks: [p("Three")]}]},
      {t: "list", ordered: false, items: []},
      {t: "code", text: "const x = 1;\nreturn x;", lang: "dart"},
      {t: "code", text: ""},
      {t: "hr"},
      {
        t: "table",
        header: [{s: "Case"}, {s: "Year", marks: [{k: "bold", a: 0, b: 4}]}],
        rows: [
          [{s: "Marbury"}, {s: "1803"}],
          [{s: ""}, {s: "1819"}],
        ],
      },
      {t: "table", header: [{s: "Only header"}], rows: []},
      {t: "image", url: "https://example.com/a.png", alt: "Alt text"},
      {t: "image", url: "gg://a/asset-image"},
      {t: "pdf", url: "gg://a/opinion.pdf", alt: "Opinion", startPage: 3, endPage: 7},
      {t: "pdf", url: "gg://a/opinion.pdf", startPage: 2},
      {t: "pdf", url: "https://example.com/brief.pdf", endPage: 4},
      {t: "pdf", url: "gg://a/single.pdf", startPage: 5, endPage: 5},
      {t: "pdf", url: "gg://a/whole.pdf"},
      {t: "video", url: "gg://a/lecture.mp4", alt: "Lecture", startTime: 34.454, endTime: 69.42},
      {t: "video", url: "gg://a/lecture.mp4", startTime: 0, endTime: 10},
      {t: "video", url: "gg://a/lecture.mp4", startTime: 61},
      {t: "video", url: "gg://a/lecture.mp4", endTime: 0.5},
      {t: "video", url: "https://example.com/clip.webm"},
      {t: "audio", url: "gg://a/argument.mp3", alt: "Oral argument", startTime: 120, endTime: 185.25},
      {t: "audio", url: "gg://a/argument.mp3", startTime: 3600},
      {t: "audio", url: "gg://a/memo.wav"},
      {t: "ref", path: "gg://goal-a/comp"},
      {t: "ref", path: "gg://parent/goal-b/name"},
      {t: "ref", path: "gg://goal-c/item", summary: "Short summary note"},
      {t: "ref", path: "gg://root/mid/goal-d/tree"},
      {t: "ref", path: "gg://case-goal/citation"},
    ]),
  );
}

{
  const s = "Bold italic struck code under external goal";
  add(
    "every-mark",
    "Each mark kind once, plus overlapping marks.",
    doc([
      p(s, {
        marks: [
          {k: "bold", ...range(s, "Bold")},
          {k: "italics", ...range(s, "italic")},
          {k: "strikethrough", ...range(s, "struck")},
          {k: "code", ...range(s, "code")},
          {k: "underline", ...range(s, "under")},
          {k: "link", ...range(s, "external"), href: "https://example.com/x?y=1#z"},
          {k: "link", ...range(s, "goal"), href: "gg://linked-goal"},
          {k: "bold", a: 0, b: s.length},
        ],
      }),
    ]),
  );
}

{
  // Source is a property of the characters: a src mark says which source
  // document (and where in it) the covered text came from. Page chips are
  // never stored; renderers derive them where abutting text changes source.
  const s = "Held. Printed only. Cited. At 1:01. Plain.";
  add(
    "src-every-form",
    "A src mark in each form: asset page with printed page, asset page only, citation page, video time; unsourced text between.",
    doc([
      p(s, {
        marks: [
          {k: "src", ...range(s, "Held."), source: "gg://a/opinion.pdf", pdfPage: 12, page: "154"},
          {k: "src", ...range(s, "Printed only."), source: "gg://a/opinion.pdf", pdfPage: 13},
          {k: "src", ...range(s, "Cited."), source: "Marbury v. Madison, 5 U.S. 137", page: "177"},
          {k: "src", ...range(s, "At 1:01."), source: "gg://a/lecture.mp4", time: 61.5},
        ],
      }),
    ]),
  );
}

{
  const s = "Page one ends here and page two begins.";
  const split = at(s, " and");
  add(
    "src-abutting-and-overlapping-marks",
    "Abutting src marks with different pages, a bold mark crossing the boundary, and src marks in any array order.",
    doc([
      p(s, {
        marks: [
          {k: "src", a: split, b: s.length, source: "gg://a/opinion.pdf", pdfPage: 2, page: "155"},
          {k: "bold", ...range(s, "here and page")},
          {k: "src", a: 0, b: split, source: "gg://a/opinion.pdf", pdfPage: 1, page: "154"},
        ],
      }),
      {t: "heading", level: 2, text: {s: "Sourced heading", marks: [{k: "src", a: 0, b: 15, source: "gg://a/opinion.pdf", pdfPage: 2}]}},
      {
        t: "table",
        header: [{s: "Cell", marks: [{k: "src", a: 0, b: 4, source: "gg://cite", page: "9"}]}],
        rows: [[{s: "Row", marks: [{k: "src", a: 0, b: 3, source: "gg://a/lecture.mp4", time: 0}]}]],
      },
    ]),
  );
}

{
  const s = "Held that the act was void. Marbury had a right.";
  const pdf = "gg://a/casebook.pdf";
  const reporter = "gg://case/marbury/reporter/0";
  const split = at(s, " Marbury");
  const turn = at(s, " was void");
  add(
    "src-overlapping-distinct-sources",
    "Src marks of different sources overlap freely (a casebook PDF page and a reporter's star pages on the same text); each source stays disjoint.",
    doc([
      p(s, {
        marks: [
          {k: "src", a: 0, b: split, source: pdf, pdfPage: 12},
          {k: "src", a: turn, b: s.length, source: reporter, page: "178"},
          {k: "src", a: split, b: s.length, source: pdf, pdfPage: 13},
          {k: "src", a: 0, b: turn, source: reporter, page: "177"},
          {k: "src", ...range(s, "act was"), source: "Marbury v. Madison, 5 U.S. 137", page: "177"},
        ],
      }),
    ]),
  );
}

{
  // A PDF src mark may name the block of the page its text came from:
  // [left, top, right, bottom] as fractions of the page from its top left.
  // Two blocks on one page are two marks, so a paragraph can switch blocks
  // partway through; edges may touch 0 and 1.
  const s = "First block. Second block. Next page. No box.";
  const O = "gg://a/te_ch3.pdf";
  add(
    "src-pdf-box",
    "PDF src marks with a block box: two boxes on one page in one paragraph, a box touching the page edges, and a mark without a box.",
    doc([
      p(s, {
        marks: [
          {k: "src", ...range(s, "First block."), source: O, pdfPage: 2, page: "144", box: [0.12, 0.32, 0.88, 0.41]},
          {k: "src", ...range(s, " Second block."), source: O, pdfPage: 2, page: "144", box: [0.12, 0.43, 0.88, 0.6]},
          {k: "src", ...range(s, " Next page."), source: O, pdfPage: 3, box: [0, 0, 1, 1]},
          {k: "src", ...range(s, " No box."), source: O, pdfPage: 3},
        ],
      }),
      {t: "quote", blocks: [p("Quoted", {marks: [{k: "src", a: 0, b: 6, source: O, pdfPage: 4, box: [0.1, 0.05, 0.5, 0.0625]}]})]},
    ]),
  );
}

{
  const s = "Ref hl note range";
  add(
    "every-embed",
    "Each embed kind once, with optional fields present and absent.",
    doc([
      p(s, {
        embeds: [
          {k: "ref", at: 0, path: "gg://goal-r/comp"},
          {k: "ref", at: 3, path: "gg://goal-r/citation", summary: "Summary"},
          {k: "hl-start", at: 4, id: "hl1"},
          {k: "hl-end", at: 6, id: "hl1"},
          {k: "note", at: at(s, "note") + 4, goal: "note-goal"},
          {k: "note-start", at: at(s, "range"), id: "n1", goal: "range-goal"},
          {k: "note-end", at: at(s, "range") + 5, id: "n1", goal: "range-goal"},
        ],
      }),
    ]),
  );
}

{
  const s = "  leading bold, trailing italic  , both   ";
  const bold = range(s, "  leading bold");
  const italic = range(s, "trailing italic  ");
  add(
    "marks-with-leading-and-trailing-spaces",
    "Bold and italic ranges that start or end on spaces keep them exactly.",
    doc([
      p(s, {
        marks: [
          {k: "bold", ...bold},
          {k: "italics", ...italic},
          {k: "bold", a: s.length - 7, b: s.length},
          {k: "italics", a: s.length - 7, b: s.length},
        ],
      }),
    ]),
  );
}

{
  const s = "Holding.";
  const end = s.length;
  add(
    "multi-embed-same-offset-order",
    "Several embeds at one offset keep their array order.",
    doc([
      p(s, {
        embeds: [
          {k: "note-end", at: end, id: "n1", goal: "g-note"},
          {k: "note", at: end, goal: "g-foot"},
          {k: "hl-end", at: end, id: "h"},
        ],
      }),
      p(s, {
        embeds: [
          {k: "hl-end", at: end, id: "h"},
          {k: "note", at: end, goal: "g-foot"},
          {k: "note-end", at: end, id: "n1", goal: "g-note"},
        ],
      }),
    ]),
  );
}

add(
  "literal-markdown-characters",
  "Text that looks like Markdown or a directive is plain text.",
  doc([
    p(
      "**not bold** _not italic_ ~~no~~ `no code` [no link](gg://x) " +
        ":gg-page{v=1 source=\"gg://a/x\" pdfPage=1} \\* | a | b | <b>html</b> &amp;",
    ),
    p("# not a heading"),
    p("- not a list item\n1. not ordered\n> not a quote\n---"),
    {t: "heading", level: 2, text: {s: "## still the heading's text"}},
    {t: "code", text: "**literal** inside code\n```\nfence"},
    {t: "table", header: [{s: "a | b"}], rows: [[{s: "\\|"}]]},
    p("{\"format\":\"gg-doc\",\"v\":1,\"blocks\":[]}"),
  ]),
);

{
  add(
    "nested-containers",
    "Quote inside a list item, list inside a quote, multi-block items, with sourced text at several depths.",
    doc([
      {
        t: "list",
        ordered: true,
        start: 4,
        items: [
          {blocks: [p("First item.")]},
          {
            blocks: [
              p("Second item, first paragraph.", {
                marks: [{k: "src", a: 0, b: 29, source: "gg://a/opinion", pdfPage: 154, page: "154"}],
              }),
              p("Second item, second paragraph."),
              {
                t: "quote",
                blocks: [
                  p("Quoted inside the item."),
                  {
                    t: "list",
                    ordered: false,
                    items: [
                      {
                        blocks: [
                          p("Bullet in a quote in an item.", {
                            marks: [{k: "src", a: 0, b: 6, source: "gg://cite", page: "155"}],
                          }),
                        ],
                      },
                      {blocks: [{t: "ref", path: "gg://g-bullet/comp"}]},
                    ],
                  },
                ],
              },
              {t: "ref", path: "gg://g-item/tree"},
            ],
          },
          {
            blocks: [
              p("Third item.", {marks: [{k: "src", a: 0, b: 11, source: "gg://a/lecture", time: 61}]}),
              {
                t: "list",
                ordered: true,
                items: [{blocks: [p("Nested ordered.")]}],
              },
            ],
          },
        ],
      },
      {
        t: "quote",
        blocks: [
          p("A quote holding a list.", {marks: [{k: "src", a: 2, b: 7, source: "gg://a/opinion", pdfPage: 155}]}),
          {
            t: "list",
            ordered: false,
            items: [
              {blocks: [{t: "quote", blocks: [p("Quote in a list in a quote.")]}]},
            ],
          },
          {t: "quote", blocks: [{t: "quote", blocks: [p("Three quotes deep.")]}]},
        ],
      },
    ]),
  );
}

{
  const s = "Emoji 😀 and 👩‍⚖️ judge, café́.";
  const grin = range(s, "😀");
  const judge = range(s, "👩‍⚖️");
  add(
    "utf16-offsets",
    "Offsets count UTF-16 code units: surrogate pairs, ZWJ sequences and combining marks.",
    doc([
      p(s, {
        marks: [
          {k: "bold", ...grin},
          {k: "italics", ...judge},
          {k: "underline", a: grin.a, b: s.length},
        ],
        embeds: [
          {k: "note", at: grin.b, goal: "g-emoji"},
          {k: "ref", at: s.length, path: "gg://g-end/comp"},
        ],
      }),
      p("Line one\nline two\ttabbed \u0001 control \u001f end \"quoted\" back\\slash"),
      {t: "code", text: "\t\u0000\b\f\r\n\u007f  /"},
    ]),
  );
}

add(
  "unpaired-note-start",
  "A note-start whose note-end is not in the document is still valid; it tints nothing.",
  doc([
    p("Cut here", {embeds: [{k: "note-start", at: 4, id: "n-open", goal: "g-open"}]}),
    p("Ends alone", {embeds: [{k: "note-end", at: 4, id: "n-other", goal: "g-other"}]}),
  ]),
);

const rawCases = [];
const addRaw = (name, description, raw, canonicalDoc) =>
  rawCases.push({name, description, raw, canonical: JSON.stringify(canonicalDoc)});

addRaw(
  "whitespace-and-key-order",
  "Insignificant whitespace and key order do not matter; output is canonical.",
  '\n  {"blocks": [ {"text": {"marks": [{"b": 4, "k": "bold", "a": 0}], "s": "Bold text"}, "t": "paragraph"} ],\n "v": 1, "format": "gg-doc"}\n',
  doc([p("Bold text", {marks: [{k: "bold", a: 0, b: 4}]})]),
);
addRaw(
  "empty-marks-and-embeds-omitted",
  "Empty marks and embeds arrays are dropped from the canonical form.",
  '{"format":"gg-doc","v":1,"blocks":[{"t":"paragraph","text":{"s":"x","marks":[],"embeds":[]}}]}',
  doc([p("x")]),
);
addRaw(
  "whole-number-floats",
  "Whole numbers written with a fraction or exponent are integers.",
  '{"format":"gg-doc","v":1.0,"blocks":[{"t":"heading","level":2.0,"text":{"s":"Title","marks":[{"k":"bold","a":0.0,"b":5e0}]}},' +
    '{"t":"paragraph","text":{"s":"At","marks":[{"k":"src","a":0,"b":2,"source":"gg://a/v","time":12.0},{"k":"bold","a":0,"b":2e0}]}},' +
    '{"t":"paragraph","text":{"s":"Pg","marks":[{"k":"src","a":0,"b":2,"source":"gg://a/p","pdfPage":3.0}]}},' +
    '{"t":"list","ordered":true,"start":1E1,"items":[]},' +
    '{"t":"pdf","url":"gg://a/p.pdf","startPage":2.0,"endPage":3e0},{"t":"video","url":"gg://a/v.mp4","startTime":1.0,"endTime":2E0}]}',
  doc([
    {t: "heading", level: 2, text: {s: "Title", marks: [{k: "bold", a: 0, b: 5}]}},
    p("At", {marks: [{k: "src", a: 0, b: 2, source: "gg://a/v", time: 12}, {k: "bold", a: 0, b: 2}]}),
    p("Pg", {marks: [{k: "src", a: 0, b: 2, source: "gg://a/p", pdfPage: 3}]}),
    {t: "list", ordered: true, start: 10, items: []},
    {t: "pdf", url: "gg://a/p.pdf", startPage: 2, endPage: 3},
    {t: "video", url: "gg://a/v.mp4", startTime: 1, endTime: 2},
  ]),
);
addRaw(
  "fractional-seconds",
  "Fractional seconds keep the shortest round-trip decimal.",
  '{"format":"gg-doc","v":1,"blocks":[{"t":"paragraph","text":{"s":"abc","marks":[' +
    '{"k":"src","a":0,"b":1,"source":"gg://a/v","time":0.1},{"k":"src","a":1,"b":2,"source":"gg://a/v","time":12.50},' +
    '{"k":"src","a":2,"b":3,"source":"gg://a/v","time":-0}]}},' +
    '{"t":"audio","url":"gg://a/a.mp3","startTime":-0,"endTime":0.30},{"t":"video","url":"gg://a/v.mp4","startTime":34.4540}]}',
  doc([
    p("abc", {
      marks: [
        {k: "src", a: 0, b: 1, source: "gg://a/v", time: 0.1},
        {k: "src", a: 1, b: 2, source: "gg://a/v", time: 12.5},
        {k: "src", a: 2, b: 3, source: "gg://a/v", time: 0},
      ],
    }),
    {t: "audio", url: "gg://a/a.mp3", startTime: 0, endTime: 0.3},
    {t: "video", url: "gg://a/v.mp4", startTime: 34.454},
  ]),
);
addRaw(
  "escaped-strings",
  "JSON string escapes decode to the same text.",
  '{"format":"gg-doc","v":1,"blocks":[{"t":"paragraph","text":{"s":"\\u0041\\ud83d\\ude00\\/x","marks":[{"k":"bold","a":1,"b":3}]}}]}',
  doc([p("A😀/x", {marks: [{k: "bold", a: 1, b: 3}]})]),
);

addRaw(
  "key-order-src",
  "src mark keys in any order encode as k, a, b, source, pdfPage, page.",
  '{"format":"gg-doc","v":1,"blocks":[{"t":"paragraph","text":{"s":"x","marks":[{"page":"7","pdfPage":2,"source":"gg://a/o","b":1,"a":0,"k":"src"}]}}]}',
  doc([p("x", {marks: [{k: "src", a: 0, b: 1, source: "gg://a/o", pdfPage: 2, page: "7"}]})]),
);
addRaw(
  "key-order-src-box",
  "A box comes last, after page; whole and negative-zero fractions encode as integers.",
  '{"format":"gg-doc","v":1,"blocks":[{"t":"paragraph","text":{"s":"x","marks":[{"box":[-0,0.25e0,1.0,1],"page":"7","pdfPage":2,"source":"gg://a/o","b":1,"a":0,"k":"src"}]}}]}',
  doc([p("x", {marks: [{k: "src", a: 0, b: 1, source: "gg://a/o", pdfPage: 2, page: "7", box: [0, 0.25, 1, 1]}]})]),
);
addRaw(
  "key-order-media",
  "Media block keys in any order encode in schema order.",
  '{"format":"gg-doc","v":1,"blocks":[{"endPage":9,"alt":"Brief","startPage":1,"url":"gg://a/b.pdf","t":"pdf"},' +
    '{"endTime":5,"t":"audio","url":"gg://a/a.mp3"}]}',
  doc([
    {t: "pdf", url: "gg://a/b.pdf", alt: "Brief", startPage: 1, endPage: 9},
    {t: "audio", url: "gg://a/a.mp3", endTime: 5},
  ]),
);

// -------------------------------------------------------------- invalid
const invalidCases = [];
const bad = (name, raw, error, path) =>
  invalidCases.push({name, raw, error, ...(path === undefined ? {} : {path})});
const env = (blocks) => JSON.stringify(doc(blocks));
const para = (text) => env([{t: "paragraph", text}]);

// Not a gg-doc: read as legacy Markdown.
bad("empty-string", "", "notGgDoc");
bad("plain-markdown", "# Heading\n\nSome **bold** text.", "notGgDoc");
bad("prose-starting-with-brace", "{curly} braces in prose", "notGgDoc");
bad("malformed-json", '{"format":"gg-doc","v":1,"blocks":[', "notGgDoc");
bad("json-then-text", env([]) + "\n\nMore Markdown after the JSON.", "notGgDoc");
bad("empty-object", "{}", "notGgDoc");
bad("literal-json-snippet", '{"name": "example", "v": 1, "blocks": []}', "notGgDoc");
bad("missing-format", '{"v":1,"blocks":[]}', "notGgDoc");
bad("other-format", '{"format":"markdown","v":1,"blocks":[]}', "notGgDoc");
bad("format-case-differs", '{"format":"GG-DOC","v":1,"blocks":[]}', "notGgDoc");
bad("format-not-string", '{"format":1,"v":1,"blocks":[]}', "notGgDoc");
bad("json-array", '[{"format":"gg-doc","v":1,"blocks":[]}]', "notGgDoc");
bad("json-string", '"{\\"format\\":\\"gg-doc\\"}"', "notGgDoc");
bad("leading-text", 'x{"format":"gg-doc","v":1,"blocks":[]}', "notGgDoc");

// A newer gg-doc: a typed error, never Markdown.
bad("version-2", '{"format":"gg-doc","v":2,"blocks":[]}', "unsupportedVersion");
bad("version-2-new-shape", '{"format":"gg-doc","v":2,"sections":[{"x":1}]}', "unsupportedVersion");
bad("version-2-whole-float", '{"format":"gg-doc","v":2.0,"blocks":[]}', "unsupportedVersion");
bad("version-99", '{"format":"gg-doc","v":99,"blocks":[{"t":"future"}]}', "unsupportedVersion");

// A gg-doc that breaks the v1 schema.
bad("version-missing", '{"format":"gg-doc","blocks":[]}', "invalid", "/v");
bad("version-zero", '{"format":"gg-doc","v":0,"blocks":[]}', "invalid", "/v");
bad("version-negative", '{"format":"gg-doc","v":-1,"blocks":[]}', "invalid", "/v");
bad("version-string", '{"format":"gg-doc","v":"1","blocks":[]}', "invalid", "/v");
bad("version-fraction", '{"format":"gg-doc","v":1.5,"blocks":[]}', "invalid", "/v");
bad("version-null", '{"format":"gg-doc","v":null,"blocks":[]}', "invalid", "/v");
bad("blocks-missing", '{"format":"gg-doc","v":1}', "invalid", "/blocks");
bad("blocks-not-array", '{"format":"gg-doc","v":1,"blocks":{}}', "invalid", "/blocks");
bad("envelope-unknown-key", '{"format":"gg-doc","v":1,"blocks":[],"meta":{}}', "invalid", "");
bad("block-not-object", env(["text"]), "invalid", "/blocks/0");
bad("block-missing-type", env([{text: {s: "x"}}]), "invalid", "/blocks/0/t");
bad("block-unknown-type", env([p("ok"), {t: "callout", text: {s: "x"}}]), "invalid", "/blocks/1/t");
bad("block-unknown-key", env([{t: "paragraph", text: {s: "x"}, style: "x"}]), "invalid", "/blocks/0");
bad("paragraph-missing-text", env([{t: "paragraph"}]), "invalid", "/blocks/0/text");
for (const [name, indent] of [["zero", 0], ["negative", -1], ["fraction", 1.5], ["string", "1"], ["unsafe", 9007199254740992]]) {
  bad(`paragraph-indent-${name}`, env([{...p("x"), indent}]), "invalid", "/blocks/0/indent");
}
bad("paragraph-indent-nested-zero", env([{t: "quote", blocks: [{...p("x"), indent: 0}]}]), "invalid", "/blocks/0/blocks/0/indent");
bad("text-missing-s", para({marks: []}), "invalid", "/blocks/0/text/s");
bad("text-unknown-key", para({s: "x", style: {}}), "invalid", "/blocks/0/text");
bad("heading-level-zero", env([{t: "heading", level: 0, text: {s: "x"}}]), "invalid", "/blocks/0/level");
bad("heading-level-seven", env([{t: "heading", level: 7, text: {s: "x"}}]), "invalid", "/blocks/0/level");
bad("heading-level-fraction", '{"format":"gg-doc","v":1,"blocks":[{"t":"heading","level":2.5,"text":{"s":"x"}}]}', "invalid", "/blocks/0/level");
bad("mark-end-past-text", para({s: "abc", marks: [{k: "bold", a: 1, b: 4}]}), "invalid", "/blocks/0/text/marks/0/b");
bad("mark-empty-range", para({s: "abc", marks: [{k: "bold", a: 2, b: 2}]}), "invalid", "/blocks/0/text/marks/0/b");
bad("mark-reversed", para({s: "abc", marks: [{k: "bold", a: 2, b: 1}]}), "invalid", "/blocks/0/text/marks/0/b");
bad("mark-negative-start", para({s: "abc", marks: [{k: "italics", a: -1, b: 1}]}), "invalid", "/blocks/0/text/marks/0/a");
bad("mark-fractional-offset", '{"format":"gg-doc","v":1,"blocks":[{"t":"paragraph","text":{"s":"abc","marks":[{"k":"bold","a":0.5,"b":2}]}}]}', "invalid", "/blocks/0/text/marks/0/a");
bad("mark-unknown-kind", para({s: "abc", marks: [{k: "highlight", a: 0, b: 1}]}), "invalid", "/blocks/0/text/marks/0/k");
bad("mark-link-without-href", para({s: "abc", marks: [{k: "link", a: 0, b: 1}]}), "invalid", "/blocks/0/text/marks/0/href");
bad("mark-link-empty-href", para({s: "abc", marks: [{k: "link", a: 0, b: 1, href: ""}]}), "invalid", "/blocks/0/text/marks/0/href");
bad("mark-bold-with-href", para({s: "abc", marks: [{k: "bold", a: 0, b: 1, href: "x"}]}), "invalid", "/blocks/0/text/marks/0");
bad("mark-splits-surrogate-pair", para({s: "a😀b", marks: [{k: "bold", a: 0, b: 2}]}), "invalid", "/blocks/0/text/marks/0/b");
bad("marks-not-array", para({s: "abc", marks: {}}), "invalid", "/blocks/0/text/marks");
bad("text-unpaired-surrogate", '{"format":"gg-doc","v":1,"blocks":[{"t":"paragraph","text":{"s":"a\\ud83db"}}]}', "invalid", "/blocks/0/text/s");
bad("embed-past-text", para({s: "abc", embeds: [{k: "hl-start", at: 4, id: "h"}]}), "invalid", "/blocks/0/text/embeds/0/at");
bad("embed-negative", para({s: "abc", embeds: [{k: "hl-start", at: -1, id: "h"}]}), "invalid", "/blocks/0/text/embeds/0/at");
bad("embed-unknown-kind", para({s: "abc", embeds: [{k: "widget", at: 0}]}), "invalid", "/blocks/0/text/embeds/0/k");
bad("embed-out-of-order", para({s: "abc", embeds: [{k: "hl-start", at: 2, id: "h"}, {k: "hl-end", at: 1, id: "h"}]}), "invalid", "/blocks/0/text/embeds/1/at");
bad("embed-splits-surrogate-pair", para({s: "😀", embeds: [{k: "note", at: 1, goal: "g"}]}), "invalid", "/blocks/0/text/embeds/0/at");
bad("embed-unknown-key", para({s: "abc", embeds: [{k: "hl-end", at: 0, id: "x", goal: "g"}]}), "invalid", "/blocks/0/text/embeds/0");
// Underline is only the underline mark; a footnote is a note whose kind and
// label live on the note goal (DocNoteLogEntry), not in the document.
bad("embed-ul-start-removed", para({s: "abc", embeds: [{k: "ul-start", at: 0}]}), "invalid", "/blocks/0/text/embeds/0/k");
bad("embed-ul-end-removed", para({s: "abc", embeds: [{k: "ul-end", at: 3}]}), "invalid", "/blocks/0/text/embeds/0/k");
bad("embed-footnote-removed", para({s: "abc", embeds: [{k: "footnote", at: 3, goal: "g", label: "1"}]}), "invalid", "/blocks/0/text/embeds/0/k");
bad("embed-note-stop-removed", para({s: "abc", embeds: [{k: "note-stop", at: 3, id: "n"}]}), "invalid", "/blocks/0/text/embeds/0/k");
bad("embed-note-with-label", para({s: "abc", embeds: [{k: "note", at: 3, goal: "g", label: "1"}]}), "invalid", "/blocks/0/text/embeds/0");
bad("embed-ref-legacy-path", para({s: "abc", embeds: [{k: "ref", at: 0, path: "gg://goal"}]}), "invalid", "/blocks/0/text/embeds/0/path");
bad("embed-highlight-empty-id", para({s: "abc", embeds: [{k: "hl-start", at: 0, id: ""}]}), "invalid", "/blocks/0/text/embeds/0/id");
bad("embed-note-goal-url", para({s: "abc", embeds: [{k: "note", at: 0, goal: "gg://g"}]}), "invalid", "/blocks/0/text/embeds/0/goal");
bad("embed-note-start-missing-goal", para({s: "abc", embeds: [{k: "note-start", at: 0, id: "n"}]}), "invalid", "/blocks/0/text/embeds/0/goal");
// Page and timestamp chips are never stored: the source is a src mark on the
// text, and renderers derive the chips (deriveDocSeams).
bad("embed-page-removed", para({s: "abc", embeds: [{k: "page", at: 0, source: "gg://a/x", pdfPage: 1}]}), "invalid", "/blocks/0/text/embeds/0/k");
bad("embed-timestamp-removed", para({s: "abc", embeds: [{k: "timestamp", at: 0, source: "gg://a/v", time: 1}]}), "invalid", "/blocks/0/text/embeds/0/k");
bad("block-page-removed", env([{t: "page", source: "gg://a/x", pdfPage: 1}]), "invalid", "/blocks/0/t");
bad("block-timestamp-removed", env([{t: "timestamp", source: "gg://a/v", time: 1}]), "invalid", "/blocks/0/t");
bad("list-page-boundary-removed", env([{t: "list", ordered: false, items: [{t: "page", source: "gg://cite", page: "3"}]}]), "invalid", "/blocks/0/items/0/blocks");
const src = (fields, s = "abc", extra = []) => para({s, marks: [...extra, {k: "src", a: 0, b: s.length, ...fields}]});
const srcPath = (field, i = 0) => `/blocks/0/text/marks/${i}${field === "" ? "" : `/${field}`}`;
bad("src-missing-source", src({pdfPage: 1}), "invalid", srcPath("source"));
bad("src-empty-source", src({source: "", page: "1"}), "invalid", srcPath("source"));
bad("src-source-not-string", src({source: 7, page: "1"}), "invalid", srcPath("source"));
bad("src-asset-empty-id", src({source: "gg://a/", pdfPage: 1}), "invalid", srcPath("source"));
bad("src-asset-missing-locator", src({source: "gg://a/opinion.pdf", page: "3"}), "invalid", srcPath("pdfPage"));
bad("src-asset-pdf-page-and-time", src({source: "gg://a/opinion.pdf", pdfPage: 1, time: 2}), "invalid", srcPath("time"));
bad("src-asset-time-with-page", src({source: "gg://a/lecture.mp4", page: "3", time: 2}), "invalid", srcPath("page"));
bad("src-asset-pdf-page-zero", src({source: "gg://a/opinion.pdf", pdfPage: 0}), "invalid", srcPath("pdfPage"));
bad("src-asset-pdf-page-fraction", '{"format":"gg-doc","v":1,"blocks":[{"t":"paragraph","text":{"s":"abc","marks":[{"k":"src","a":0,"b":3,"source":"gg://a/o","pdfPage":1.5}]}}]}', "invalid", srcPath("pdfPage"));
bad("src-asset-pdf-page-string", src({source: "gg://a/opinion.pdf", pdfPage: "2"}), "invalid", srcPath("pdfPage"));
bad("src-citation-with-pdf-page", src({source: "gg://cite", pdfPage: 3, page: "3"}), "invalid", srcPath("pdfPage"));
bad("src-citation-with-time", src({source: "gg://cite", page: "3", time: 4}), "invalid", srcPath("time"));
bad("src-citation-missing-page", src({source: "gg://cite"}), "invalid", srcPath("page"));
bad("src-empty-printed-page", src({source: "gg://a/opinion.pdf", pdfPage: 1, page: ""}), "invalid", srcPath("page"));
bad("src-negative-time", src({source: "gg://a/lecture.mp4", time: -0.5}), "invalid", srcPath("time"));
bad("src-string-time", src({source: "gg://a/lecture.mp4", time: "1"}), "invalid", srcPath("time"));
bad("src-time-too-large", '{"format":"gg-doc","v":1,"blocks":[{"t":"paragraph","text":{"s":"abc","marks":[{"k":"src","a":0,"b":3,"source":"gg://a/v","time":1e300}]}}]}', "invalid", srcPath("time"));
bad("src-unknown-key", src({source: "gg://cite", page: "3", chip: true}), "invalid", srcPath(""));
bad("src-with-href", src({source: "gg://cite", page: "3", href: "https://x"}), "invalid", srcPath(""));
bad("bold-with-source", para({s: "abc", marks: [{k: "bold", a: 0, b: 1, source: "gg://cite"}]}), "invalid", srcPath(""));
bad("src-empty-range", para({s: "abc", marks: [{k: "src", a: 1, b: 1, source: "gg://cite", page: "1"}]}), "invalid", srcPath("b"));
bad("src-past-text", para({s: "abc", marks: [{k: "src", a: 0, b: 4, source: "gg://cite", page: "1"}]}), "invalid", srcPath("b"));
bad("src-splits-surrogate-pair", para({s: "a😀b", marks: [{k: "src", a: 2, b: 4, source: "gg://cite", page: "1"}]}), "invalid", srcPath("a"));
// Src marks of one source never overlap each other; different sources may.
bad("src-overlap", src({source: "gg://cite", page: "2"}, "abcdef", [{k: "src", a: 0, b: 3, source: "gg://cite", page: "1"}]), "invalid", srcPath("a", 1));
bad("src-overlap-same-source", para({s: "abcdef", marks: [
  {k: "src", a: 2, b: 6, source: "gg://cite", page: "1"},
  {k: "bold", a: 0, b: 6},
  {k: "src", a: 0, b: 3, source: "gg://cite", page: "1"},
]}), "invalid", srcPath("a", 2));
bad("src-overlap-same-source-across-other-source", para({s: "abcdef", marks: [
  {k: "src", a: 0, b: 4, source: "gg://a/casebook.pdf", pdfPage: 1},
  {k: "src", a: 0, b: 6, source: "gg://case/marbury/reporter/0", page: "177"},
  {k: "src", a: 3, b: 6, source: "gg://a/casebook.pdf", pdfPage: 2},
]}), "invalid", srcPath("a", 2));
// A box belongs to a PDF page source only: [left, top, right, bottom],
// fractions in [0, 1], left < right and top < bottom.
const boxed = (box, fields = {source: "gg://a/opinion.pdf", pdfPage: 1}) => src({...fields, box});
bad("src-box-on-time", boxed([0, 0, 1, 1], {source: "gg://a/lecture.mp4", time: 2}), "invalid", srcPath("box"));
bad("src-box-on-citation", boxed([0, 0, 1, 1], {source: "gg://cite", page: "3"}), "invalid", srcPath("box"));
bad("src-box-not-array", boxed("0,0,1,1"), "invalid", srcPath("box"));
bad("src-box-object", boxed({left: 0, top: 0, right: 1, bottom: 1}), "invalid", srcPath("box"));
bad("src-box-too-short", boxed([0, 0, 1]), "invalid", srcPath("box"));
bad("src-box-too-long", boxed([0, 0, 1, 1, 1]), "invalid", srcPath("box"));
bad("src-box-null", boxed(null), "invalid", srcPath("box"));
bad("src-box-string-edge", boxed([0, "0", 1, 1]), "invalid", srcPath("box/1"));
bad("src-box-above-one", boxed([0, 0, 1.5, 1]), "invalid", srcPath("box/2"));
bad("src-box-negative", boxed([-0.1, 0, 1, 1]), "invalid", srcPath("box/0"));
bad("src-box-left-equals-right", boxed([0.5, 0, 0.5, 1]), "invalid", srcPath("box"));
bad("src-box-left-after-right", boxed([0.6, 0, 0.4, 1]), "invalid", srcPath("box"));
bad("src-box-top-equals-bottom", boxed([0, 0.3, 1, 0.3]), "invalid", srcPath("box"));
bad("src-box-top-after-bottom", boxed([0, 0.7, 1, 0.2]), "invalid", srcPath("box"));
bad("bold-with-box", para({s: "abc", marks: [{k: "bold", a: 0, b: 1, box: [0, 0, 1, 1]}]}), "invalid", srcPath(""));
bad("list-start-on-unordered", env([{t: "list", ordered: false, start: 2, items: []}]), "invalid", "/blocks/0/start");
bad("list-start-zero", env([{t: "list", ordered: true, start: 0, items: []}]), "invalid", "/blocks/0/start");
bad("list-missing-ordered", env([{t: "list", items: []}]), "invalid", "/blocks/0/ordered");
bad("list-child-paragraph", env([{t: "list", ordered: false, items: [p("not an item")]}]), "invalid", "/blocks/0/items/0/blocks");
bad("list-item-unknown-key", env([{t: "list", ordered: false, items: [{blocks: [], checked: true}]}]), "invalid", "/blocks/0/items/0");
bad("list-item-missing-blocks", env([{t: "list", ordered: false, items: [{}]}]), "invalid", "/blocks/0/items/0/blocks");
bad("ref-without-kind", env([{t: "ref", path: "gg://goal"}]), "invalid", "/blocks/0/path");
bad("ref-unknown-kind", env([{t: "ref", path: "gg://goal/contents"}]), "invalid", "/blocks/0/path");
bad("ref-not-goal-url", env([{t: "ref", path: "https://example.com/comp"}]), "invalid", "/blocks/0/path");
bad("ref-empty-segment", env([{t: "ref", path: "gg://a//comp"}]), "invalid", "/blocks/0/path");
bad("ref-empty-summary", env([{t: "ref", path: "gg://g/comp", summary: ""}]), "invalid", "/blocks/0/summary");
bad("code-empty-lang", env([{t: "code", text: "x", lang: ""}]), "invalid", "/blocks/0/lang");
bad("code-null-lang", env([{t: "code", text: "x", lang: null}]), "invalid", "/blocks/0/lang");
bad("hr-unknown-key", env([{t: "hr", style: "dashed"}]), "invalid", "/blocks/0");
bad("image-empty-alt", env([{t: "image", url: "https://x/y.png", alt: ""}]), "invalid", "/blocks/0/alt");
bad("image-missing-url", env([{t: "image"}]), "invalid", "/blocks/0/url");
bad("image-with-page-range", env([{t: "image", url: "gg://a/x.png", startPage: 1}]), "invalid", "/blocks/0");
bad("pdf-missing-url", env([{t: "pdf", startPage: 1}]), "invalid", "/blocks/0/url");
bad("pdf-empty-url", env([{t: "pdf", url: ""}]), "invalid", "/blocks/0/url");
bad("pdf-empty-alt", env([{t: "pdf", url: "gg://a/x.pdf", alt: ""}]), "invalid", "/blocks/0/alt");
bad("pdf-start-page-zero", env([{t: "pdf", url: "gg://a/x.pdf", startPage: 0}]), "invalid", "/blocks/0/startPage");
bad("pdf-end-page-zero", env([{t: "pdf", url: "gg://a/x.pdf", endPage: 0}]), "invalid", "/blocks/0/endPage");
bad("pdf-start-page-fraction", '{"format":"gg-doc","v":1,"blocks":[{"t":"pdf","url":"gg://a/x.pdf","startPage":1.5}]}', "invalid", "/blocks/0/startPage");
bad("pdf-start-page-string", env([{t: "pdf", url: "gg://a/x.pdf", startPage: "2"}]), "invalid", "/blocks/0/startPage");
bad("pdf-end-before-start", env([{t: "pdf", url: "gg://a/x.pdf", startPage: 5, endPage: 4}]), "invalid", "/blocks/0/endPage");
bad("pdf-with-time-range", env([{t: "pdf", url: "gg://a/x.pdf", startTime: 1}]), "invalid", "/blocks/0");
bad("video-missing-url", env([{t: "video"}]), "invalid", "/blocks/0/url");
bad("video-empty-alt", env([{t: "video", url: "gg://a/v.mp4", alt: ""}]), "invalid", "/blocks/0/alt");
bad("video-negative-start", env([{t: "video", url: "gg://a/v.mp4", startTime: -1}]), "invalid", "/blocks/0/startTime");
bad("video-string-end", env([{t: "video", url: "gg://a/v.mp4", endTime: "9"}]), "invalid", "/blocks/0/endTime");
bad("video-end-equals-start", env([{t: "video", url: "gg://a/v.mp4", startTime: 4, endTime: 4}]), "invalid", "/blocks/0/endTime");
bad("video-end-before-start", env([{t: "video", url: "gg://a/v.mp4", startTime: 4, endTime: 3.5}]), "invalid", "/blocks/0/endTime");
bad("video-end-zero", env([{t: "video", url: "gg://a/v.mp4", endTime: 0}]), "invalid", "/blocks/0/endTime");
bad("video-start-too-large", '{"format":"gg-doc","v":1,"blocks":[{"t":"video","url":"gg://a/v.mp4","startTime":1e300}]}', "invalid", "/blocks/0/startTime");
bad("video-with-page-range", env([{t: "video", url: "gg://a/v.mp4", startPage: 1}]), "invalid", "/blocks/0");
bad("audio-missing-url", env([{t: "audio", alt: "x"}]), "invalid", "/blocks/0/url");
bad("audio-null-alt", env([{t: "audio", url: "gg://a/a.mp3", alt: null}]), "invalid", "/blocks/0/alt");
bad("audio-end-before-start", env([{t: "audio", url: "gg://a/a.mp3", startTime: 10, endTime: 2}]), "invalid", "/blocks/0/endTime");
bad("audio-with-page-range", env([{t: "audio", url: "gg://a/a.mp3", endPage: 2}]), "invalid", "/blocks/0");
bad("media-in-list-items", env([{t: "list", ordered: false, items: [{t: "video", url: "gg://a/v.mp4"}]}]), "invalid", "/blocks/0/items/0/blocks");
bad("table-empty-header", env([{t: "table", header: [], rows: []}]), "invalid", "/blocks/0/header");
bad("table-ragged-row", env([{t: "table", header: [{s: "a"}, {s: "b"}], rows: [[{s: "1"}]]}]), "invalid", "/blocks/0/rows/0");
bad("table-bad-cell", env([{t: "table", header: [{s: "a"}], rows: [[{s: "1", marks: [{k: "bold", a: 0, b: 2}]}]]}]), "invalid", "/blocks/0/rows/0/0/marks/0/b");
bad(
  "deeply-nested-mark",
  env([
    {
      t: "quote",
      blocks: [
        {
          t: "list",
          ordered: false,
          items: [
            {blocks: [p("fine")]},
            {blocks: [p("bad", {marks: [{k: "bold", a: 0, b: 9}]})]},
          ],
        },
      ],
    },
  ]),
  "invalid",
  "/blocks/0/blocks/0/items/1/blocks/0/text/marks/0/b",
);

// ---------------------------------------------------------------- merge
const mergeCases = [];
const merge = (name, description, docs, expected, extra = {}) =>
  mergeCases.push({name, description, docs, ...extra, ...(expected === undefined ? {} : {expected})});

const jsonA = env([p("From A.", {marks: [{k: "bold", a: 5, b: 6}]})]);
const jsonB = env([
  {t: "heading", level: 2, text: {s: "From B"}},
  {t: "list", ordered: true, items: [{blocks: [p("B item")]}]},
]);
const jsonEmpty = env([]);

merge("markdown-markdown", "All legacy Markdown keeps the existing trim and blank-line join.",
  ["First doc  ", "  Second doc"], "First doc\n\nSecond doc");
merge("markdown-three-with-gap", "Goals without a document are skipped.",
  ["Old", null, "New"], "Old\n\nNew");
merge("markdown-whitespace-only-member", "A whitespace-only Markdown document still joins as before.",
  ["a", "   ", "b"], "a\n\n\n\nb");
merge("markdown-json-snippet", "Markdown that starts with a JSON object is not a gg-doc.",
  ['{"a": 1}', "text"], '{"a": 1}\n\ntext');
merge("json-json", "Two gg-docs concatenate their blocks into one gg-doc.",
  [jsonA, jsonB],
  env([
    p("From A.", {marks: [{k: "bold", a: 5, b: 6}]}),
    {t: "heading", level: 2, text: {s: "From B"}},
    {t: "list", ordered: true, items: [{blocks: [p("B item")]}]},
  ]));
merge("json-json-empty-and-noncanonical", "An empty gg-doc adds no blocks; output is canonical.",
  ['  {"blocks":[{"text":{"s":"Only"},"t":"paragraph"}],"v":1,"format":"gg-doc"}\n', jsonEmpty],
  env([p("Only")]));
merge("json-only-empties", "Combining empty gg-docs gives an empty gg-doc.",
  [jsonEmpty, jsonEmpty], jsonEmpty, {delta: false});
merge("json-then-markdown-fallback", "Mixed: Markdown becomes literal paragraphs split on blank lines.",
  [jsonA, "Para one\nline two\n\n\n  Indented para\r\n\r\nThird **not bold**  "],
  env([
    p("From A.", {marks: [{k: "bold", a: 5, b: 6}]}),
    p("Para one\nline two"),
    p("  Indented para"),
    p("Third **not bold**"),
  ]));
merge("markdown-then-json-fallback", "Mixed with the Markdown survivor first.",
  ["# Old heading\n\n- item", null, jsonB],
  env([
    p("# Old heading"),
    p("- item"),
    {t: "heading", level: 2, text: {s: "From B"}},
    {t: "list", ordered: true, items: [{blocks: [p("B item")]}]},
  ]));
merge("mixed-whitespace-markdown-skipped", "A whitespace-only Markdown document adds no blocks to a gg-doc.",
  [jsonA, " \n\t "],
  env([p("From A.", {marks: [{k: "bold", a: 5, b: 6}]})]),
  {delta: false});
merge("mixed-with-converter", "A legacyToBlocks converter supplies rich blocks for Markdown.",
  ["# Old heading\n\n- item  ", jsonA],
  env([
    {t: "heading", level: 1, text: {s: "Old heading"}},
    {t: "list", ordered: false, items: [{blocks: [p("item")]}]},
    p("From A.", {marks: [{k: "bold", a: 5, b: 6}]}),
  ]),
  {
    legacyBlocks: {
      "# Old heading\n\n- item": [
        {t: "heading", level: 1, text: {s: "Old heading"}},
        {t: "list", ordered: false, items: [{blocks: [p("item")]}]},
      ],
    },
  });
merge("mixed-converter-invalid-output", "Blocks from a converter are validated before storing.",
  [jsonA, "Markdown"], undefined,
  {error: "invalid", legacyBlocks: {Markdown: [{t: "heading", level: 9, text: {s: "x"}}]}});
{
  const sourced = env([
    p("Held. Then", {
      marks: [
        {k: "src", a: 0, b: 5, source: "gg://a/opinion.pdf", pdfPage: 12, page: "154"},
        {k: "src", a: 5, b: 10, source: "gg://a/opinion.pdf", pdfPage: 13, page: "155"},
      ],
    }),
  ]);
  merge("json-json-keeps-src-marks", "Combining gg-docs keeps each character's src mark.",
    [sourced, jsonA],
    env([
      p("Held. Then", {
        marks: [
          {k: "src", a: 0, b: 5, source: "gg://a/opinion.pdf", pdfPage: 12, page: "154"},
          {k: "src", a: 5, b: 10, source: "gg://a/opinion.pdf", pdfPage: 13, page: "155"},
        ],
      }),
      p("From A.", {marks: [{k: "bold", a: 5, b: 6}]}),
    ]));
}
{
  const overlapping = env([
    p("Held. Then", {
      marks: [
        {k: "src", a: 0, b: 10, source: "gg://a/casebook.pdf", pdfPage: 12},
        {k: "src", a: 0, b: 5, source: "gg://case/marbury/reporter/0", page: "177"},
        {k: "src", a: 5, b: 10, source: "gg://case/marbury/reporter/0", page: "178"},
      ],
    }),
  ]);
  merge("json-json-keeps-overlapping-src-marks", "Combining gg-docs keeps overlapping src marks of different sources.",
    [jsonA, overlapping],
    env([
      p("From A.", {marks: [{k: "bold", a: 5, b: 6}]}),
      p("Held. Then", {
        marks: [
          {k: "src", a: 0, b: 10, source: "gg://a/casebook.pdf", pdfPage: 12},
          {k: "src", a: 0, b: 5, source: "gg://case/marbury/reporter/0", page: "177"},
          {k: "src", a: 5, b: 10, source: "gg://case/marbury/reporter/0", page: "178"},
        ],
      }),
    ]));
}
{
  const boxedDoc = env([
    p("Held. Then", {
      marks: [
        {k: "src", a: 0, b: 5, source: "gg://a/opinion.pdf", pdfPage: 12, box: [0.1, 0.2, 0.9, 0.3]},
        {k: "src", a: 5, b: 10, source: "gg://a/opinion.pdf", pdfPage: 12, box: [0.1, 0.35, 0.9, 0.5]},
      ],
    }),
  ]);
  merge("json-json-keeps-src-boxes", "Combining gg-docs keeps each character's block box.",
    [jsonA, boxedDoc],
    env([
      p("From A.", {marks: [{k: "bold", a: 5, b: 6}]}),
      p("Held. Then", {
        marks: [
          {k: "src", a: 0, b: 5, source: "gg://a/opinion.pdf", pdfPage: 12, box: [0.1, 0.2, 0.9, 0.3]},
          {k: "src", a: 5, b: 10, source: "gg://a/opinion.pdf", pdfPage: 12, box: [0.1, 0.35, 0.9, 0.5]},
        ],
      }),
    ]));
}
merge("json-unsupported-version", "A newer gg-doc stops the merge rather than corrupt it.",
  [jsonA, '{"format":"gg-doc","v":2,"blocks":[]}'], undefined, {error: "unsupportedVersion"});
merge("json-invalid", "A malformed gg-doc stops the merge rather than corrupt it.",
  ['{"format":"gg-doc","v":1,"blocks":[{"t":"nope"}]}', "Markdown"], undefined, {error: "invalid"});

// ---------------------------------------------------------------- seams
// deriveDocSeams(document, shownSources): where renderers draw page and time
// chips. Reading order walks paragraph and heading text, quote and list item
// blocks, then table header cells and rows row-major. Src marks of different
// sources may overlap, so each source keeps its own current attribution,
// carried across blocks. Text covered by no shown source neither starts nor
// resets a run. Elsewhere, a shown source absent from the covered text stops
// being current, and each covering source whose attribution differs from its
// current one starts a seam, in shownSources order (first occurrence wins).
// Seams where a text's first character starts are that text's lead list; any
// other seam is inline at the UTF-16 offset where it starts, ordered by offset
// then shownSources order. Texts with no seam are omitted.
const seamCases = [];
const seam = (name, description, d, shown, seams) =>
  seamCases.push({name, description, doc: d, shown, seams});
const O = "gg://a/opinion.pdf";
const B = "gg://a/brief.pdf";
const C = "Marbury v. Madison, 5 U.S. 137";
const V = "gg://a/lecture.mp4";
const pg = (pdfPage, page) => ({source: O, pdfPage, ...(page === undefined ? {} : {page})});
// sp("One two", ["One", pg(1)], [" two", pg(2)]) marks each listed piece.
const sp = (s, ...pieces) => {
  let from = 0;
  const marks = [];
  for (const [sub, source] of pieces) {
    const r = range(s, sub, from);
    from = r.b;
    marks.push({k: "src", ...r, ...source});
  }
  return {s, marks};
};
const sourcedP = (...args) => ({t: "paragraph", text: sp(...args)});

seam("none-shown", "The default setting shows no sources, so no chips are drawn.",
  doc([sourcedP("One. Two.", ["One.", pg(1, "154")], [" Two.", pg(2, "155")])]), [], []);
seam("lead-at-document-start", "The first sourced character of the document starts a run.",
  doc([sourcedP("Held.", ["Held.", pg(1, "154")])]), [O],
  [{path: "/blocks/0/text", lead: [pg(1, "154")]}]);
seam("inline-page-change", "A page change inside a block is an inline seam at its offset.",
  doc([sourcedP("Page one. Page two.", ["Page one.", pg(1, "154")], [" Page two.", pg(2, "155")])]), [O],
  [{path: "/blocks/0/text", lead: [pg(1, "154")], inline: [{at: 9, ...pg(2, "155")}]}]);
seam("same-attribution-abutting", "Abutting src marks with the same source and page make no seam.",
  doc([sourcedP("One two", ["One", pg(1)], [" two", pg(1)])]), [O],
  [{path: "/blocks/0/text", lead: [pg(1)]}]);
seam("continuation-across-blocks", "A page that runs on into the next block draws no chip there.",
  doc([sourcedP("First.", ["First.", pg(1)]), sourcedP("Still page one.", ["Still page one.", pg(1)])]), [O],
  [{path: "/blocks/0/text", lead: [pg(1)]}]);
seam("page-change-at-block-start", "A new page starting a block is that block's lead seam.",
  doc([sourcedP("First.", ["First.", pg(1)]), sourcedP("Second.", ["Second.", pg(2)])]), [O],
  [{path: "/blocks/0/text", lead: [pg(1)]}, {path: "/blocks/1/text", lead: [pg(2)]}]);
seam("unsourced-does-not-reset", "Typed text between two runs of one page does not break the run.",
  doc([sourcedP("Quoted, my note, quoted.", ["Quoted,", pg(1)], [" quoted.", pg(1)])]), [O],
  [{path: "/blocks/0/text", lead: [pg(1)]}]);
seam("unsourced-then-new-page", "A page change after unsourced text is an inline seam where the new page starts.",
  doc([sourcedP("Quoted, my note, next.", ["Quoted,", pg(1)], [" next.", pg(2)])]), [O],
  [{path: "/blocks/0/text", lead: [pg(1)], inline: [{at: 16, ...pg(2)}]}]);
seam("unsourced-block-between", "A wholly unsourced block between two runs of one page makes no seam.",
  doc([sourcedP("Before.", ["Before.", pg(1)]), p("My own paragraph."), sourcedP("After.", ["After.", pg(1)])]), [O],
  [{path: "/blocks/0/text", lead: [pg(1)]}]);
seam("unsourced-start-then-sourced", "A block that starts with typed text gets an inline seam, not a lead.",
  doc([sourcedP("Intro: quoted", ["quoted", pg(3, "156")])]), [O],
  [{path: "/blocks/0/text", inline: [{at: 7, ...pg(3, "156")}]}]);
{
  const d = doc([sourcedP("O1 B1 O2", ["O1", pg(1)], ["B1", {source: B, pdfPage: 1}], ["O2", pg(1)])]);
  seam("shown-filter-one", "Text from a source not shown is treated as unsourced.", d, [O],
    [{path: "/blocks/0/text", lead: [pg(1)]}]);
  seam("shown-filter-other", "Only the shown source draws a chip, where its run starts.", d, [B],
    [{path: "/blocks/0/text", inline: [{at: 3, source: B, pdfPage: 1}]}]);
  seam("shown-filter-both", "The same page number in a different source is a seam.", d, [B, O],
    [{path: "/blocks/0/text", lead: [pg(1)], inline: [{at: 3, source: B, pdfPage: 1}, {at: 6, ...pg(1)}]}]);
  seam("shown-filter-unknown", "Shown sources that the document never uses draw nothing.", d, ["gg://a/other.pdf"], []);
}
seam("citation-series", "A citation series seams on its printed page.",
  doc([sourcedP("At 177, then 178.", ["At 177,", {source: C, page: "177"}], [" then 178.", {source: C, page: "178"}])]), [C],
  [{path: "/blocks/0/text", lead: [{source: C, page: "177"}], inline: [{at: 7, source: C, page: "178"}]}]);
seam("video-time", "A video source seams on its time.",
  doc([sourcedP("Opening. Later.", ["Opening.", {source: V, time: 0}], [" Later.", {source: V, time: 61.5}])]), [V],
  [{path: "/blocks/0/text", lead: [{source: V, time: 0}], inline: [{at: 8, source: V, time: 61.5}]}]);
seam("marks-in-any-order", "Seams follow the text, not the order of the marks array.",
  doc([p("One two", {marks: [{k: "src", a: 3, b: 7, ...pg(2)}, {k: "bold", a: 0, b: 7}, {k: "src", a: 0, b: 3, ...pg(1)}]})]), [O],
  [{path: "/blocks/0/text", lead: [pg(1)], inline: [{at: 3, ...pg(2)}]}]);
{
  const s = "😀 one 👩‍⚖️ two";
  const two = range(s, " two");
  seam("utf16-offsets", "Inline seam offsets count UTF-16 code units.",
    doc([p(s, {marks: [{k: "src", a: 0, b: two.a, ...pg(1)}, {k: "src", ...two, ...pg(2)}]})]), [O],
    [{path: "/blocks/0/text", lead: [pg(1)], inline: [{at: two.a, ...pg(2)}]}]);
}
seam("reading-order", "Headings, quotes, list items and table cells are walked in reading order; other blocks are skipped.",
  doc([
    {t: "heading", level: 1, text: sp("Title", ["Title", pg(1)])},
    {t: "quote", blocks: [sourcedP("Quoted", ["Quoted", pg(1)]), sourcedP("Turns", ["Turns", pg(2)])]},
    {t: "code", text: "not text"},
    {t: "pdf", url: O, startPage: 9},
    {
      t: "list",
      ordered: false,
      items: [
        {blocks: [sourcedP("Item", ["Item", pg(2)])]},
        {blocks: [{t: "quote", blocks: [sourcedP("Deep", ["Deep", pg(3)])]}]},
      ],
    },
    {
      t: "table",
      header: [{s: "H1"}, sp("H2", ["H2", pg(4)])],
      rows: [
        [sp("R1", ["R1", pg(4)]), sp("R2", ["R2", pg(5)])],
        [{s: "plain"}, sp("R4", ["R4", pg(4)])],
      ],
    },
    sourcedP("Back to two.", ["Back", pg(2)]),
  ]),
  [O],
  [
    {path: "/blocks/0/text", lead: [pg(1)]},
    {path: "/blocks/1/blocks/1/text", lead: [pg(2)]},
    {path: "/blocks/4/items/1/blocks/0/blocks/0/text", lead: [pg(3)]},
    {path: "/blocks/5/header/1", lead: [pg(4)]},
    {path: "/blocks/5/rows/0/1", lead: [pg(5)]},
    {path: "/blocks/5/rows/1/1", lead: [pg(4)]},
    {path: "/blocks/6/text", lead: [pg(2)]},
  ]);

// A block box is where on the page the text came from; chips mark only page
// and time changes, so a box change alone draws nothing and seams never
// carry a box.
const bx = (pdfPage, box, page) => ({...pg(pdfPage, page), box});
seam("box-change-same-page", "Two blocks on one page inside one paragraph draw one chip.",
  doc([sourcedP("Block one. Block two.", ["Block one.", bx(2, [0.1, 0.1, 0.9, 0.3], "144")], [" Block two.", bx(2, [0.1, 0.35, 0.9, 0.6], "144")])]), [O],
  [{path: "/blocks/0/text", lead: [pg(2, "144")]}]);
seam("box-change-across-blocks", "A new block box on the same page at a block start draws no chip.",
  doc([sourcedP("One.", ["One.", bx(2, [0.1, 0.1, 0.9, 0.3])]), sourcedP("Two.", ["Two.", bx(2, [0.1, 0.4, 0.9, 0.6])])]), [O],
  [{path: "/blocks/0/text", lead: [pg(2)]}]);
seam("box-and-no-box-same-page", "Text with and without a box on one page is one run.",
  doc([sourcedP("Boxed. Plain.", ["Boxed.", bx(2, [0, 0, 1, 0.5])], [" Plain.", pg(2)])]), [O],
  [{path: "/blocks/0/text", lead: [pg(2)]}]);
seam("box-page-change", "A page change between boxed marks is an inline seam without the box.",
  doc([sourcedP("End of two. Top of three.", ["End of two.", bx(2, [0.1, 0.8, 0.9, 0.95], "144")], [" Top of three.", bx(3, [0.1, 0.05, 0.9, 0.2], "145")])]), [O],
  [{path: "/blocks/0/text", lead: [pg(2, "144")], inline: [{at: 11, ...pg(3, "145")}]}]);

// Overlapping src marks of different sources: a casebook PDF (P) and a
// reporter's star pages (R) on the same text.
const P = "gg://a/casebook.pdf";
const R = "gg://case/marbury/reporter/0";
const pp = (pdfPage) => ({source: P, pdfPage});
const rp = (page) => ({source: R, page});
// ov(s, [from, to, source]...) marks each [from, to) of s, in array order.
const ov = (s, ...spans) => ({
  s,
  marks: spans.map(([a, b, source]) => ({k: "src", a, b, ...source})),
});
{
  const s = "Held that the act was void.";
  const d = doc([{t: "paragraph", text: ov(s, [0, s.length, pp(12)], [0, s.length, rp("177")])}]);
  seam("overlap-lead-pdf", "Only the shown PDF draws a chip where both sources start.", d, [P],
    [{path: "/blocks/0/text", lead: [pp(12)]}]);
  seam("overlap-lead-reporter", "Only the shown reporter draws a chip where both sources start.", d, [R],
    [{path: "/blocks/0/text", lead: [rp("177")]}]);
  seam("overlap-lead-both", "Both shown sources starting at offset 0 are both leads, in shownSources order.", d, [P, R],
    [{path: "/blocks/0/text", lead: [pp(12), rp("177")]}]);
  seam("overlap-lead-both-reversed", "The lead order follows shownSources, not the marks array.", d, [R, P],
    [{path: "/blocks/0/text", lead: [rp("177"), pp(12)]}]);
  seam("overlap-shown-duplicates", "Repeated shown sources count once, at their first position.", d, [R, P, R, P],
    [{path: "/blocks/0/text", lead: [rp("177"), pp(12)]}]);
}
{
  const s = "Held that the act was void. Marbury had a right.";
  const r = at(s, " was void");
  const q = at(s, " Marbury");
  const t = "And the remedy followed.";
  const u = "The writ issued.";
  seam("overlap-interleaved-page-changes",
    "Each source seams only where its own page changes; the other source's run continues, within and across blocks.",
    doc([
      {t: "paragraph", text: ov(s, [0, q, pp(12)], [q, s.length, pp(13)], [0, r, rp("177")], [r, s.length, rp("178")])},
      {t: "paragraph", text: ov(t, [0, t.length, pp(13)], [0, t.length, rp("178")])},
      {t: "paragraph", text: ov(u, [0, u.length, pp(13)], [0, u.length, rp("179")])},
    ]),
    [P, R],
    [
      {path: "/blocks/0/text", lead: [pp(12), rp("177")], inline: [{at: r, ...rp("178")}, {at: q, ...pp(13)}]},
      {path: "/blocks/2/text", lead: [rp("179")]},
    ]);
}
{
  const s = "Page ends. Next page.";
  const q = at(s, " Next");
  seam("overlap-same-offset-changes", "Seams at one offset are ordered by shownSources.",
    doc([{t: "paragraph", text: ov(s, [0, q, pp(12)], [q, s.length, pp(13)], [0, q, rp("177")], [q, s.length, rp("178")])}]),
    [R, P],
    [{path: "/blocks/0/text", lead: [rp("177"), pp(12)], inline: [{at: q, ...rp("178")}, {at: q, ...pp(13)}]}]);
}
{
  const s = "Quoted, my note, quoted.";
  const g = range(s, ", my note,");
  seam("overlap-unsourced-gap", "Unsourced text between overlapping runs resets neither source.",
    doc([{t: "paragraph", text: ov(s, [0, g.a, pp(12)], [0, g.a, rp("177")], [g.b, s.length, pp(12)], [g.b, s.length, rp("177")])}]),
    [P, R],
    [{path: "/blocks/0/text", lead: [pp(12), rp("177")]}]);
}
{
  const s = "Op. Br. Op.";
  const d = doc([{t: "paragraph", text: ov(s, [0, 3, pp(12)], [0, 3, rp("177")], [4, 7, {source: B, pdfPage: 1}], [8, 11, pp(12)], [8, 11, rp("177")])}]);
  seam("overlap-third-source-interrupts", "A third shown source between overlapping runs ends both; both re-announce when they resume.", d, [P, R, B],
    [{path: "/blocks/0/text", lead: [pp(12), rp("177")], inline: [{at: 4, source: B, pdfPage: 1}, {at: 8, ...pp(12)}, {at: 8, ...rp("177")}]}]);
  seam("overlap-third-source-hidden", "A third source that is not shown is unsourced text, so neither run is interrupted.", d, [P, R],
    [{path: "/blocks/0/text", lead: [pp(12), rp("177")]}]);
}
{
  const s = "Both. Pdf only. Both again.";
  const a = at(s, " Pdf");
  const b = at(s, " Both again");
  seam("overlap-one-drops-out", "The continuing source draws no new chip; the source that dropped out re-announces when it resumes.",
    doc([{t: "paragraph", text: ov(s, [0, s.length, pp(12)], [0, a, rp("177")], [b, s.length, rp("177")])}]),
    [P, R],
    [{path: "/blocks/0/text", lead: [pp(12), rp("177")], inline: [{at: b, ...rp("177")}]}]);
}

const write = (file, value) =>
  writeFileSync(join(out, file), JSON.stringify(value, null, 2) + "\n");
write("valid.json", {cases: valid, rawCases});
write("invalid.json", {cases: invalidCases});
write("merge.json", {cases: mergeCases});
write("seams.json", {cases: seamCases});
console.log(valid.length, rawCases.length, invalidCases.length, mergeCases.length, seamCases.length);
