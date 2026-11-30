import { describe, expect, it } from "vitest";
import {
  CASE_ENTRY_TYPE,
  CITATION_SHORT_NAME_ENTRY_TYPE,
  REPORTER_ENTRY_TYPE,
  caseGoalLogEntryFromWire,
  citationShortNameLogEntryFromWire,
  citationShortNameLogEntryToWire,
  getCitationShortName,
  caseGoalLogEntryToWire,
  reporterGoalLogEntryFromWire,
  reporterGoalLogEntryToWire,
} from "./case-metadata";

describe("CaseGoalLogEntry", () => {
  it("converts between wire and pretty format", () => {
    const wire = {
      i: "case-goal-1",
      cT: 1700000000000,
      t: CASE_ENTRY_TYPE,
      n: "Authors Guild v. Google, Inc.",
      c: "2d Cir.",
      y: 2015,
      dD: "October 16, 2015",
    };
    const pretty = caseGoalLogEntryFromWire(wire);
    expect(pretty).toEqual({
      id: "case-goal-1",
      creationTime: 1700000000000,
      path: undefined,
      type: "case",
      name: "Authors Guild v. Google, Inc.",
      court: "2d Cir.",
      year: 2015,
      decisionDate: "October 16, 2015",
    });

    const roundTripWire = caseGoalLogEntryToWire(pretty!);
    expect(roundTripWire).toEqual(wire);
  });

  it("handles string year in wire format", () => {
    const wire = {
      i: "case-goal-2",
      cT: 1700000000000,
      t: CASE_ENTRY_TYPE,
      n: "Brown v. Board of Education",
      c: null,
      y: "1954",
    };
    const pretty = caseGoalLogEntryFromWire(wire);
    expect(pretty?.year).toBe(1954);
    expect(pretty?.court).toBeNull();
  });
});

describe("ReporterGoalLogEntry", () => {
  it("converts between wire and pretty format", () => {
    const wire = {
      i: "reporter-goal-1",
      cT: 1700000000000,
      t: REPORTER_ENTRY_TYPE,
      r: "804 F.3d",
      sP: 202,
      rI: 0,
      cGI: "case-goal-1",
    };
    const pretty = reporterGoalLogEntryFromWire(wire);
    expect(pretty).toEqual({
      id: "reporter-goal-1",
      creationTime: 1700000000000,
      path: undefined,
      type: "rep",
      reporter: "804 F.3d",
      startPage: 202,
      reporterIndex: 0,
      caseGoalId: "case-goal-1",
    });

    const roundTripWire = reporterGoalLogEntryToWire(pretty!);
    expect(roundTripWire).toEqual(wire);
  });

  it("handles string startPage and reporterIndex in wire format", () => {
    const wire = {
      i: "reporter-goal-2",
      cT: 1700000000000,
      t: REPORTER_ENTRY_TYPE,
      r: "2015 U.S. App. LEXIS 17988",
      sP: "1",
      rI: "1",
    };
    const pretty = reporterGoalLogEntryFromWire(wire);
    expect(pretty?.startPage).toBe(1);
    expect(pretty?.reporterIndex).toBe(1);
    expect(pretty?.caseGoalId).toBeNull();
  });
});

describe("CitationShortNameLogEntry (#447)", () => {
  it("converts a set name between wire and pretty format", () => {
    const wire = {
      i: "short-name-1",
      cT: 1700000000000,
      t: CITATION_SHORT_NAME_ENTRY_TYPE,
      sN: "Google Books",
    };
    expect(CITATION_SHORT_NAME_ENTRY_TYPE).toBe("cSN");
    const pretty = citationShortNameLogEntryFromWire(wire);
    expect(pretty).toEqual({
      id: "short-name-1",
      creationTime: 1700000000000,
      path: undefined,
      type: "cSN",
      shortName: "Google Books",
    });
    expect(citationShortNameLogEntryToWire(pretty!)).toEqual(wire);
  });

  it("round-trips a cleared entry without a name", () => {
    const wire = { i: "short-name-2", cT: 1700000000001, t: "cSN", p: ["parent", "case"] };
    const pretty = citationShortNameLogEntryFromWire(wire);
    expect(pretty?.shortName).toBeNull();
    expect(pretty?.path).toEqual(["parent", "case"]);
    expect(citationShortNameLogEntryToWire(pretty!)).toEqual(wire);
    expect(citationShortNameLogEntryFromWire({ ...wire, sN: null })?.shortName).toBeNull();
  });

  it("ignores other entry types", () => {
    expect(citationShortNameLogEntryFromWire({ i: "x", cT: 0, t: "case", n: "A v. B" })).toBeNull();
  });

  it("reads the newest entry of a newest-first log; clearing restores none", () => {
    const set = { id: "set", creationTime: 2, type: "cSN", shortName: "Warhol Found." };
    const edit = { id: "edit", creationTime: 3, type: "cSN", shortName: "  Warhol  " };
    const clear = { id: "clear", creationTime: 4, type: "cSN", shortName: null };
    const caseEntry = { id: "case", creationTime: 1, type: "case", name: "Andy Warhol Found. v. Goldsmith" };
    expect(getCitationShortName([caseEntry])).toBeNull();
    expect(getCitationShortName([set, caseEntry])).toBe("Warhol Found.");
    expect(getCitationShortName([edit, set, caseEntry])).toBe("Warhol");
    expect(getCitationShortName([clear, edit, set, caseEntry])).toBeNull();
    expect(getCitationShortName([{ ...clear, shortName: "   " }, set])).toBeNull();
  });
});
