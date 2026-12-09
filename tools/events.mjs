// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
//
// Writes an lm event log (keyboard only) to stdout.
//
// usage: node events.mjs START GAP DIRECTIVE...
//
// Events are placed at macroinstruction boundaries, from START on, GAP
// boundaries apart. Each DIRECTIVE is one of:
//
//   TEXT                type TEXT; "\n" in TEXT is Return
//   @wait=N             leave N boundaries before the next event
//   @hold=KEY,N         press the Space Cadet key KEY (its name in
//                       cadet-keys.ts, such as "W" or "Space"), keep it
//                       down for N boundaries, release it
//
// The key tables come from webcadr's web/cadet-keys.ts; WEBCADR names the
// webcadr checkout (default ../webcadr beside this repository).

const webcadr = process.env.WEBCADR ?? new URL("../../webcadr", import.meta.url).pathname;
const { CADET_KEYS, CADET_TYPING } = await import(`${webcadr}/web/cadet-keys.ts`);

const HEADER = "# usim adapter events 2: virtual time 1 us per macroinstruction and per clock read, 60 Hz tick every 16667 us";
const RELEASE = 0o400;

const [, , startArg, gapArg, ...directives] = process.argv;
if (startArg === undefined || gapArg === undefined) {
  console.error("usage: node events.mjs START GAP DIRECTIVE...");
  process.exit(2);
}
const gap = Number(gapArg);
let at = Number(startArg);
if (!Number.isSafeInteger(at) || !Number.isSafeInteger(gap) || gap < 1)
  throw new Error("START and GAP must be integers, GAP at least 1");
const lines = [HEADER];

const key = (name) => {
  const code = CADET_KEYS.get(name);
  if (code === undefined) throw new Error(`no Space Cadet key named ${name}`);
  return code;
};
const emit = (code) => { lines.push(`${at} key ${code.toString(8)}`); at += gap; };
const press = (name, shifted) => {
  if (shifted) emit(key("Left Shift"));
  emit(key(name));
  emit(key(name) | RELEASE);
  if (shifted) emit(key("Left Shift") | RELEASE);
};
const typeChar = (ch) => {
  if (ch === "\n") return press("Return", false);
  if (ch === " ") return press("Space", false);
  const typing = CADET_TYPING.get(ch);
  if (typing === undefined) throw new Error(`no way to type ${JSON.stringify(ch)}`);
  press(typing[0], typing[1]);
};

for (const directive of directives) {
  const wait = directive.match(/^@wait=(\d+)$/);
  const hold = directive.match(/^@hold=(.+),(\d+)$/);
  if (wait) {
    at += Number(wait[1]);
  } else if (hold) {
    if (Number(hold[2]) < 1) throw new Error(`${directive}: hold at least 1 boundary`);
    // The press goes on the current boundary and the release N later,
    // so the hold lasts exactly N boundaries.
    lines.push(`${at} key ${key(hold[1]).toString(8)}`);
    at += Number(hold[2]);
    emit(key(hold[1]) | RELEASE);
  } else {
    for (const ch of directive) typeChar(ch);
  }
}
console.log(lines.join("\n"));
console.error(`last event before boundary ${at}`);
