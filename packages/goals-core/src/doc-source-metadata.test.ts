import { describe, expect, it } from "vitest";
import {
  DOC_SHOWN_SOURCES_ENTRY_TYPE,
  docShownSourcesLogEntryFromWire,
  docShownSourcesLogEntryToWire,
  getDocShownSources,
} from "./doc-source-metadata";

describe("DocShownSourcesLogEntry", () => {
  it("converts the shown sources between wire and pretty format", () => {
    const wire = {
      i: "shown-1",
      cT: 1700000000000,
      t: DOC_SHOWN_SOURCES_ENTRY_TYPE,
      src: ["gg://a/opinion.pdf", "Marbury v. Madison, 5 U.S. 137"],
    };
    expect(DOC_SHOWN_SOURCES_ENTRY_TYPE).toBe("dSS");
    const pretty = docShownSourcesLogEntryFromWire(wire);
    expect(pretty).toEqual({
      id: "shown-1",
      creationTime: 1700000000000,
      path: undefined,
      type: "dSS",
      sources: ["gg://a/opinion.pdf", "Marbury v. Madison, 5 U.S. 137"],
    });
    expect(docShownSourcesLogEntryToWire(pretty!)).toEqual(wire);
  });

  it("round-trips an entry that shows no sources", () => {
    const wire = { i: "shown-2", cT: 1700000000001, t: "dSS", p: ["parent", "doc"], src: [] };
    const pretty = docShownSourcesLogEntryFromWire(wire);
    expect(pretty?.sources).toEqual([]);
    expect(pretty?.path).toEqual(["parent", "doc"]);
    expect(docShownSourcesLogEntryToWire(pretty!)).toEqual(wire);
    // A malformed list reads as showing nothing rather than throwing.
    expect(docShownSourcesLogEntryFromWire({ i: "x", cT: 0, t: "dSS" })?.sources).toEqual([]);
    expect(docShownSourcesLogEntryFromWire({ i: "x", cT: 0, t: "dSS", src: ["ok", 7, ""] })?.sources).toEqual(["ok"]);
  });

  it("ignores other entry types", () => {
    expect(docShownSourcesLogEntryFromWire({ i: "x", cT: 0, t: "docNote", k: "footnote" })).toBeNull();
  });

  it("reads the newest entry of a newest-first log; default shows none", () => {
    const first = { id: "first", creationTime: 2, type: "dSS", sources: ["gg://a/opinion.pdf"] };
    const both = { id: "both", creationTime: 3, type: "dSS", sources: ["gg://a/opinion.pdf", "gg://a/brief.pdf"] };
    const none = { id: "none", creationTime: 4, type: "dSS", sources: [] };
    const note = { id: "note", creationTime: 1, type: "docNote", kind: "footnote" };
    expect(getDocShownSources([])).toEqual(new Set());
    expect(getDocShownSources([note])).toEqual(new Set());
    expect(getDocShownSources([first, note])).toEqual(new Set(["gg://a/opinion.pdf"]));
    expect(getDocShownSources([both, first, note])).toEqual(new Set(["gg://a/opinion.pdf", "gg://a/brief.pdf"]));
    expect(getDocShownSources([none, both, first])).toEqual(new Set());
  });
});
