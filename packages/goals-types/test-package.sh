#!/bin/bash
set -e

TGZ=$(npm pack)

rm -rf test-env
mkdir test-env
cd test-env

npm init -y
npm install typescript @types/node --save-dev
npm install ../$TGZ

cat << 'INNER_EOF' > test.ts
import { WireLongRunningOperationEntry, WireCourseMetadataLogEntry, WireReadingAssignmentLogEntry, WireSyllabusParseResultLogEntry, WireClassMapping, WireDocNoteLogEntry } from "@thkp-eng/goals-types";

let a: WireLongRunningOperationEntry | undefined;
let b: WireCourseMetadataLogEntry | undefined;
let c: WireReadingAssignmentLogEntry | undefined;
let d: WireSyllabusParseResultLogEntry | undefined;
let e: WireClassMapping | undefined;
let f: WireDocNoteLogEntry | undefined;

import { BlockTreeDocument, DocBlock, InvalidBlockTreeDocumentError, UnsupportedBlockTreeDocumentVersionError, encodeBlocks, isBlockTreeDocument, tryDecodeBlockTreeDocument } from "@thkp-eng/goals-types";

const blocks: DocBlock[] = [{ t: "paragraph", text: { s: "x", marks: [{ k: "bold", a: 0, b: 1 }] } }];
const g: BlockTreeDocument | null = tryDecodeBlockTreeDocument(encodeBlocks(blocks));
const h: boolean = isBlockTreeDocument("# Markdown");
const i: string = new InvalidBlockTreeDocumentError("/blocks", "reason").path;
const j: number = new UnsupportedBlockTreeDocumentVersionError(2).version;
const media: DocBlock[] = [
  { t: "pdf", url: "gg://a/x.pdf", startPage: 1, endPage: 2 },
  { t: "video", url: "gg://a/v.mp4", startTime: 1.5, endTime: 3 },
  { t: "audio", url: "gg://a/a.mp3", alt: "Argument" },
];
const k: string = encodeBlocks(media);
INNER_EOF

cat << 'INNER_EOF' > tsconfig.json
{
  "compilerOptions": {
    "target": "ESNext",
    "module": "NodeNext",
    "moduleResolution": "NodeNext",
    "strict": true,
    "skipLibCheck": false,
    "esModuleInterop": true
  }
}
INNER_EOF

npx tsc --noEmit

echo "Consumer package test passed"
