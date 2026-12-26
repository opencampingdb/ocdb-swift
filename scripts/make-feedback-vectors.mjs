// Writes what @opencampingdb/ocdb-js/feedback answers to many inputs, which the tests
// hold this package to: its checks and text, and whole sessions of its
// clients against an intake that answers well and badly.
//
//   npm install --no-save @opencampingdb/ocdb-js@0.2.0
//   node scripts/make-feedback-vectors.mjs [cases] [seed] [file]
//
// A bigger number of cases and another seed, written to another file, look
// further than the committed vectors do. Run the tests over them with
// OCDB_VECTORS=<file>.

import { createHash } from "node:crypto";
import { writeFileSync } from "node:fs";
import * as sdk from "@opencampingdb/ocdb-js/feedback";

const count = Number(process.argv[2] ?? 60);
const file = process.argv[4] ?? new URL("../Tests/OpenCampingDBFeedbackTests/Fixtures/vectors.json", import.meta.url);

// A small seeded generator (mulberry32), so the same command writes the same file.
let state = Number(process.argv[3] ?? 1);
const random = () => {
  state = (state + 0x6d2b79f5) | 0;
  let t = Math.imul(state ^ (state >>> 15), 1 | state);
  t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
  return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
};
const below = (n) => Math.floor(random() * n);
const pick = (list) => list[below(list.length)];
const maybe = (chance, value) => (random() < chance ? value() : undefined);
const some = (list, most) => Array.from({ length: 1 + below(most) }, () => pick(list));

/** `text` with a few characters or pieces dropped, doubled, swapped or put in. */
function mutated(text, pieces) {
  let out = [...text];
  for (let i = below(3); i >= 0; i--) {
    const at = below(out.length + 1);
    const how = below(4);
    if (how === 0) out.splice(at, 1 + below(2));
    else if (how === 1) out.splice(at, 0, ...pick(pieces));
    else if (how === 2) out.splice(at, 1, ...pick(pieces));
    else out.splice(at, 0, ...out.slice(at, at + below(6)));
  }
  return out.join("");
}

const NOW = Date.UTC(2026, 10, 15, 3, 4, 5, 678);
const cases = {};
/** Each input once, with the answer. */
function table(name, inputs, answer) {
  const seen = new Set();
  cases[name] = [];
  for (const input of inputs) {
    const key = JSON.stringify(input);
    if (seen.has(key) || key.includes("\\ud")) continue;
    seen.add(key);
    cases[name].push([input, answer(...(Array.isArray(input) ? input : [input])) ?? null]);
  }
}
const fuzzed = (seeds, pieces, times = count) => [...seeds, ...Array.from({ length: times }, () => mutated(pick(seeds), pieces))];

// Opening hours

const HOURS = [
  "24/7", "Mo-Fr 08:00-17:00", "Mo-Fr 08:00-17:00; Sa 09:00-12:00", "Apr-Oct", "Apr-Oct Mo-Su 08:00-18:00", "Dec-Feb: 09:00-17:00", "sunrise-sunset", "(sunrise-01:00)-(sunset+01:30)", "PH off", "Mo-Fr 08:00-12:00,13:00-17:00; PH off",
  "Sa,Su,PH 10:00-16:00", "PH,Sa 10:00-16:00", "SH Mo 09:00-12:00", "Feb-Apr closed", "Feb-Apr off", "Apr 01-Oct 31", "Apr 01-Oct 31: 08:00-17:00", "Dec 25 off", "Dec 25-26 off", "Dec 25,26,28-30 off", "easter -2 days off", "easter-Apr 30", "easter", "Mo[1] 09:00-12:00",
  "Su[-1] 09:00-12:00", "Su[1,3-4] +2 days 09:00-12:00", "Apr Su[1]-Oct Su[1]", "2026 Apr-Oct", "2026-2028/2", "2026+", "week 01-10/2 Mo 10:00-11:00", "week 53", "08:00+", "22:00-02:00", "18:00-26:00", "08:00-17:00+", "\"by appointment\"", "Mo \"call first\"", "open \"gate code\"", "unknown", "closed",
  "Mo-Fr 08:00-17:00 || \"by appointment\"", "Mo-Fr 08:00-17:00, Sa 09:00-12:00", "8am-5pm", "Monday 08:00-17:00", "8:00-17:00", "0800-1700", "dawn-dusk", "Jan", "Jan,Mar-Apr", "Dec,Feb 28: 10:00-12:00", "2027 Feb 08:00-17:00", "2026 Dec 24-2027 Jan 02 off", "May-Sep Mo-Fr 08:00-17:00", "Apr 01-Sep 30 Sa,Su", "Nov-Mar 06:00-22:00", "Apr-Oct: Mo-Fr 08:00-17:00,18:00-20:00",
  "Mo-Fr 08:00-17:00; Dec 25 off; easter off", "\"weekends\": 08:00-17:00", "Apr-Oct closed \"flooded\"", "Mar-Feb closed", "Feb 28", "Feb 30", "Feb 01-Feb 28", "Jan 01-Feb 29", "", " ", "Mo-Fr 24:00-25:00", "Mo 08:00-48:00", "Mo 08:00-48:01", "Mo-Fr  08:00 - 17:00", "PH Mo 08:00-09:00", "Mo-Fr 08:00-17:00 open",
];
const HOUR_PIECES = ["Mo", "Su", "PH", "SH", "Jan", "Apr", "Dec 25", "easter", "week", "2026", "2027", "24/7", "08:00", "17:00", "-", ",", ";", ":", " ", "+", "/2", "[1]", "[-1]", "off", "closed", "open", "||", "sunrise", "(sunset+00:30)", "\"x\"", "26", "28", "1", "0", " day", " days", "é"];
const hours = fuzzed(HOURS, HOUR_PIECES, count * 5);
table("hoursProblem", hours, sdk.openingHoursProblem);
const RANGES = ["Apr-Oct", "Dec-Feb", "Jan-Jan", "Apr", "apr-Oct", "Oct-Apr"];
table("openMonths", hours.slice(0, HOURS.length + count), sdk.openMonths);
table("withoutOpenMonths", hours.slice(0, HOURS.length + count), sdk.withoutOpenMonths);
table("withOpenMonths", hours.slice(0, HOURS.length + count).map((h) => [h, pick(RANGES)]), (hours, range) => {
  try {
    return sdk.withOpenMonths(hours, range);
  } catch {
    return null;
  }
});
table("monthsInRange", RANGES, sdk.monthsInRange);

// Charges

const CHARGES = ["57 AUD/night", "15 AUD/person/night", "5 AUD/vehicle", "2.95 AUD", "0 AUD", "57 aud/night", "057 AUD", "1.234 AUD", "57AUD/night", "57 AUD / night", "57 AUD/night/person", "3 AUD/1.5 litre", "10 AUD/adult/week", "57 AUD/", "10 AUD/hour/hour", "$57", "9999999.99 AUD/year", "12345678 AUD"];
const CHARGE_PIECES = ["0", "5", ".", " ", "/", "AUD", "night", "person", "\u00a0", "x_1", "@", ";", "(", ")"];
table("charge", fuzzed(CHARGES, CHARGE_PIECES), sdk.parseCharge);
table("chargeConditions", fuzzed(["75 AUD/night @ (Dec-Jan)", "75 AUD/night @ (Dec-Jan); 40 AUD/night @ (May-Aug)", "5 AUD @ stay < 2 hours", "5 AUD @ (a (b) c)", "5 AUD @ ((a); (b))", "5 AUD @ ()", "5 AUD", "5 AUD @ (PH; SH)", "5 AUD @ (a);"], CHARGE_PIECES), sdk.chargeConditions);

// Text

const TEXTS = [
  "lake eppalock rest area", "BIG4 SHOWGROUND CAMPING", "Lake Eppalock REST Area", "St. Mary's-by-the-sea", "the end of THE road", "O'BRIENS CREEK", "gday  mate ,how are you ?", "Great spot!!!! We loved it....... sooooo good", "TOILETS WERE FILTHY. DO NOT STAY HERE! i mean it",
  "Call me on 0412 345 678", "Call 02 6123 4567 or email bob@example.com", "See www.example.com/page and http://example.org", "camp.com.au has it", "Mt.Buller is nice", "Open 0800-1700 daily", "Visited 2026-10-30 and 30/10/2026", "2026-10-30 2026-11-01", "Fuuuuck this", "sh1t place", "s h i t", "f.u.c.k off", "assess the bass", "Scunthorpe",
  "buy now click here", "good good good good good", "nice Nice NICE nice nice", "qwrtpsdfgh", "aaaaaaaaaaaaaaaaaaaaaaaa", "1234 5678", "!!!", "", "  ", "a\tb\u200bc\r\nd\n\n\n\ne", "Café déjà vu", "Cafe\u0301 I\u0307stanbul", "ΑΒΓΔΕΖΗ ΣΊΣΥΦΟΣ", "🏕🏕🏕🏕 camp", "III Corps Memorial", "4wd only, UHF 40", "NSW NATIONAL PARK near the RIVER", "i think i'm ok; i’ll go",
  "straße GROSSE STRASSE", "bitch@example", "$hit", "@rse", "1300 123 456", "earn $500 crypto", "p\u0336r\u0336ick", "ﬁne ﬁsh", "Ⅷ Ⅷ", "no\u00a0break\u3000space", "email me: a.b+c@sub.example.co.uk!", "kill  yourself", "nigger", "Coonabarabran", "abo", "about", "ß", "ŉ", "ǆ ǅ Ǆ", "The Rocks - lookout", "e.g. this one", "3.5m clearance", "well-known WELL-KNOWN SPOT",
];
const TEXT_PIECES = [" ", "  ", ".", "!", "?", "\n", "-", "'", "’", "A", "z", "é", "É", "ß", "İ", "ı", "Σ", "ς", "0", "9", "04", "@", "$", "www.", ".com", ".au", "/", "(", ")", "\u200b", "\u00a0", "\ufeff", "🏕", "NSW", "THE", "of", "shit", "\u0301", ",", "_", "#", "ooo", "***"];
const texts = fuzzed(TEXTS, TEXT_PIECES, count * 4);
table("contactDetails", texts, sdk.findContactDetails);
table("contactDetailsInHours", texts, sdk.findContactDetailsInHours);
table("tidyName", texts, sdk.tidyName);
table("tidyText", texts, sdk.tidyText);
table("tidyCaption", texts, sdk.tidyCaption);
table("textProblem", texts, sdk.textProblem);
const PHONES = ["0261234567", "02 6123 4567", "+61412345678", "+61 (0)4 1234 5678", "+61 2 6123 4567", "1300123456", "1800 123 456", "131234", "13 12 34", "+1 212 555 0100", "0412-345-678", "0612345678", "61412345678", "hello", " 0412  345 678 "];
table("formatPhone", fuzzed(PHONES, ["0", "1", "4", "+", " ", "-", "(", ")", ".", "61", "a", "\t"]), sdk.formatPhone);

// Links and addresses

const LINKS = [
  "https://example.com", "https://WWW.Example.org./camp", "http://example.com", "https://www.nsw.gov.au/page", "https://gov.au", "https://notgov.au", "https://user@example.com", "https://:@example.com", "https://example.com:443/", "https://example.com:8443/", "https://localhost", "https://a.local", "https://a.local.", "https://127.0.0.1", "https://2130706433", "https://0x7f.1", "https://1.2.3", "https://256.1.1.1",
  "https://[::1]/", "https:example.com", "https:/example.com", "https:\\\\example.com\\x", "https://exa mple.com", "https://bit.ly/abc", "https://sub.bit.ly", "https://notbit.ly", "https://www.facebook.com/x", "https://m.fb.com/x", "https://facebook.com.evil.com", "https://instagram.com/x", "https://tiktok.com/@x", "https://twitter.com/x", "https://x.com/x", "https://bücher.example/", "https://xn--bcher-kva.example/",
  "https://ex%61mple.com", "https://example.com%2f.gov.au", "https://evil.com#.gov.au", "https://evil.com?.gov.au", "https://evil.com\\.gov.au", "https://evil.com/.gov.au", " https://example.com ", "https://example。com", "https://ｅｘａｍｐｌｅ.com", "https://exa\u00admple.com", "https://a..b.com", "https://.example.com", "https://example.com..", "https://", "https://-a.com", "https://a_b.com", "ftp://example.com", "https://a@b@example.com", "HTTPS://EXAMPLE.COM", "https://exa\tmple.com", "https://example.com:", "https://example.com:0", "https://example.com:99999", "https://1.2.3.4.5", "https://a.0x1", "https://ex<ample.com", "https://ex%ample.com", "https://faß.de",
  "https://::@example.com", "javascript:alert(1)", "example.com", "", "0412 345 678", "+61 412 345 678", "12345", "bob@example.com", "bob@example", "a b@example.com", "bob@exam\u0085ple.com", `https://example.com/${"a".repeat(300)}`,
];
const LINK_PIECES = [".", "/", ":", "@", "#", "?", "\\", "%2e", "%41", "www.", "gov.au", "com", "0", "0x", "1", "[", "]", " ", "é", "-", "_", "\t", "a"];
const links = fuzzed(LINKS, LINK_PIECES, count * 3);
table("contactProblem", links.map((link) => [pick(sdk.CONTACT_FACTS.filter((f) => f !== "address")), link]).concat(LINKS.flatMap((link) => ["website", "x", "facebook", "phone", "email"].map((f) => [f, link]))), sdk.contactProblem);
table("sourceProblem", links.map((link) => [link, pick(["https://example.com/", "https://www.example.org", "http://example.com", ...LINKS])]), sdk.sourceLinkProblem);
table("evidenceProblem", links, sdk.evidenceLinkProblem);
table("endpoint", [...links, "http://localhost:8787", "http://127.0.0.1/", "http://[::1]:1", "http://localhost.evil.com", "https://feedback.example.org/base/", "https://a.b:65536", "https://a.b:65535"], (endpoint) => {
  try {
    sdk.createFeedbackClient({ endpoint, appKey: "k", appVersion: "1", storage: {} });
    return true;
  } catch {
    return false;
  }
});

// Facts, submissions and the rest

const ID = (n) => `ocdb_${String(n).padStart(26, "0")}`;
const FACT_VALUES = [true, false, "donation", "offroad", "yes", "seasonal", "leashed", "May-Sep", "May-May", "2wd", "4wd", "public", "heavy_vehicles_only", "20h", "3d", "0d", "1000d", "tank_fill", "flush", " Parks Victoria ", "Shire council, call 0412 345 678", "big4", "big5", ...HOURS.slice(0, 12), ...CHARGES.slice(0, 6), ...LINKS.slice(0, 6), "0412 345 678", "+61", "bob@example.com", "", " ", 1, null, ["yes"], { street: "Main St" }, "75 AUD/night @ (Dec-Jan)", "75 AUD @ (call 0412 345 678)", "x".repeat(201)];
const factNames = [...Object.keys(sdk.OWNER_FACTS), "access", "water_type", "fuels", "nonsense"];
table("factValue", factNames.flatMap((name) => FACT_VALUES.map((value) => [name, value])).filter(() => random() < 0.25 + count / 1000), (name, value) => [
  Object.hasOwn(sdk.FACTS, name) ? sdk.FACTS[name](value) : null,
  Object.hasOwn(sdk.OWNER_FACTS, name) ? sdk.OWNER_FACTS[name](value) : null,
  sdk.factFreeText(name, value),
]);
cases.factNames = [Object.keys(sdk.FACTS), Object.keys(sdk.OWNER_FACTS), sdk.CONTACT_FACTS, sdk.SITE_FEATURES, sdk.HELD_REASONS, sdk.PHOTO_HELD_REASONS];
cases.consent = [sdk.CONSENT_TITLE, sdk.CONSENT_TEXT, sdk.CONSENT_LEARN_MORE_URL, sdk.OWNER_TERMS_URL, sdk.OWNER_TERMS_SUMMARY];

const text = () => pick(texts);
const word = () => pick(["", "Main Street", "12", "Bright", "x".repeat(101), "bob@example.com", ...TEXTS.slice(0, 12)]);
const link = () => pick(["https://example.com/a", "https://www.nsw.gov.au/x", ...links]);
const odd = () => pick([null, 1, true, "", [], {}, "x"]);
const address = () => ({ street: maybe(0.8, word), place: maybe(0.2, word), unit: maybe(0.2, word), housenumber: maybe(0.4, word), suburb: maybe(0.6, word), state: maybe(0.7, () => pick([...sdk.ADDRESS_STATES, "nsw", 1])), postcode: maybe(0.6, () => pick(["2000", "200", "20000", 2000])), country: maybe(0.05, word) });
const location = () => ({ lat: pick([-33.8688197, 0, 90, -90.1, -12.3456785, 151.2]), lon: pick([151.2092955, -180, 180.5, 133.000000499, 0]) });
const firstHand = () => maybe(0.25, () => pick(["seen_nearby", "says_so", "no"]));
const fact = () => {
  const name = pick([...Object.keys(sdk.FACTS), "nonsense"]);
  const good = FACT_VALUES.filter((v) => Object.hasOwn(sdk.FACTS, name) && sdk.FACTS[name](v));
  return [name, name === "address" ? address() : random() < 0.75 && good.length ? pick(good) : pick(FACT_VALUES)];
};
function report() {
  const kind = pick([...sdk.REPORT_KINDS, "fact", "fact", "new_place", "new_place", "nonsense"]);
  const [name, value] = fact();
  const takesFact = ["fact", "doubt", "clear", "contact"].includes(kind);
  return {
    kind,
    fact: takesFact || random() < 0.05 ? (kind === "contact" ? pick([...sdk.CONTACT_FACTS, name]) : name) : undefined,
    value: kind === "fact" ? value : ["name", "description"].includes(kind) ? text() : maybe(0.05, () => value),
    note: maybe(0.3, () => pick([text(), "x".repeat(2001), "a\u2028b", 5])),
    first_hand: firstHand(),
    source: maybe(["fact", "closed", "remove"].includes(kind) ? 0.4 : 0.05, link),
    reason: ["remove", "contact"].includes(kind) || random() < 0.05 ? pick([...sdk.NEW_PLACE_REPORT_REASONS, ...sdk.CONTACT_REPORT_REASONS]) : undefined,
    place_kind: ["kind", "new_place"].includes(kind) || random() < 0.05 ? pick(["campground", "free_camp", "X", undefined]) : undefined,
    file: kind === "commons_mismatch" || random() < 0.03 ? pick(["Camp site.jpg", " Lake 2.JPG ", "File:x.jpg", "x", "a|b.jpg", "IMG 0412345678.jpg", "www.example.com.jpg", "x".repeat(256), ""]) : undefined,
    ...(kind === "new_place" || random() < 0.03
      ? { name: maybe(0.7, text), contacts: maybe(0.4, () => pick([{ phone: "0412 345 678" }, { website: link(), email: "bob@example.com" }, {}, { fax: "1" }, odd()])), address: maybe(0.3, address), description: maybe(0.4, text), fee: maybe(0.4, () => pick([true, false, "donation", "yes"])) }
      : {}),
  };
}
const PHOTO = `pho_${"0".repeat(26)}`;
const REVIEW = `rev_${"0".repeat(26)}`;
const TOKEN = "t".repeat(43);
const photoTarget = () => pick([{ photo: PHOTO }, { commons: "Camp site.jpg" }, { photo: "x" }, { commons: "File:x.jpg" }, {}, { photo: PHOTO, commons: "Camp site.jpg" }]);
const ownerFacts = () => Object.fromEntries(some(factNames, 3).map((name) => [name, pick([...FACT_VALUES.filter((v) => Object.hasOwn(sdk.OWNER_FACTS, name) && sdk.OWNER_FACTS[name](v)), pick(FACT_VALUES)])]));
const bodies = {
  report,
  review: () => ({ stars: pick([1, 5, 0, 2.5, "3"]), text: pick([text(), text(), undefined, null, 4]), visited: pick(["2026-10", "2026-11", "2026-12", "2026-13", "x"]), visited_nearby: pick([undefined, true, false]) }),
  check: () => ({ visited: pick(["2026-11-15", "2026-11-16", "2026-02-30", "2024-02-29", "2026-1-1"]), still_there: pick([true, false, "yes"]), nearby: pick([undefined, true, false]) }),
  review_report: () => ({ review: pick([REVIEW, "rev_x"]), reason: pick([...sdk.REVIEW_REPORT_REASONS, "x"]) }),
  photo: () => ({ full_sha256: pick(["a".repeat(64), "A".repeat(64)]), full_bytes: pick([1, 1500000, 1500001, 0, 1.5]), thumb_sha256: "b".repeat(64), thumb_bytes: pick([200000, 200001]), focus: maybe(0.4, () => pick([{ x: 0.5, y: 0.123 }, { x: 0.1234, y: 0 }, { x: 0 }, { x: 0, y: 2 }, { x: 0, y: 0, z: 0 }])), caption: maybe(0.4, () => pick([text(), "x".repeat(201), "a\nb", 1])), taken: maybe(0.4, () => pick(["2026-11", "2026-12", "1989-12", "x", 1])), extra: maybe(0.05, () => 1) }),
  photo_report: () => ({ photo: pick([PHOTO, "x"]), reason: pick([...sdk.PHOTO_REPORT_REASONS, "x"]) }),
  photo_removal: () => ({ photo: pick([PHOTO, "x"]), extra: maybe(0.1, () => 1) }),
  photo_vote: () => ({ ...photoTarget(), vote: pick(["helpful", "not_helpful", "none", "x", undefined]), helpful: maybe(0.2, () => pick([true, false, 1])) }),
  photo_hero: () => ({ ...photoTarget(), none: maybe(0.3, () => pick([true, false])) }),
};
const owner = () => pick([{ name: " Bob ", email: "bob@example.com" }, { name: "", email: "x" }, { name: "Bob" }, null]);
function submission() {
  const type = pick([...sdk.FEEDBACK_TYPES, ...sdk.OWNER_TYPES, "report", "report", "report", "report", "fee", "x"]);
  const isOwner = sdk.OWNER_TYPES.includes(type);
  const isNew = ["photo_erasure", "review_erasure", "owner_listing"].includes(type);
  const body = bodies[type]?.();
  const isNewPlace = body?.kind === "new_place";
  const out = {
    type,
    place: random() < 0.04 ? pick([undefined, "x", null, ID(1)]) : isNew || isNewPlace ? null : ID(7),
    device: random() < 0.03 ? "x" : "0123abcd-0000-4000-8000-00000000000A",
    app_version: random() < 0.03 ? pick(["", "x".repeat(33), 1]) : "1.2.3",
    contributor: maybe(isOwner ? 0.03 : 0.8, () => (random() < 0.05 ? "short" : "contributor_0123456789")),
    location: isNewPlace || type === "owner_listing" || (body?.kind === "wrong_location" && random() < 0.7) || random() < 0.03 ? (random() < 0.05 ? odd() : location()) : undefined,
    consent: isOwner ? undefined : random() < 0.03 ? pick([false, "true"]) : true,
    terms_accepted: isOwner && random() < 0.95 ? true : undefined,
    contributor_proof: maybe(0.08, () => pick(["abc.def", "abc", "a".repeat(2050) + ".b"])),
    token: ["owner_update", "photo_hero"].includes(type) || random() < 0.02 ? pick([TOKEN, TOKEN, "x"]) : undefined,
    owner: ["owner_claim", "owner_listing"].includes(type) ? owner() : undefined,
    claim: ["owner_claim", "owner_listing"].includes(type) ? pick([{ proof_url: "https://example.com/camp" }, { proof_url: link() }, {}, undefined]) : undefined,
    listing: type === "owner_listing" ? pick([{ name: text(), description: maybe(0.5, text), facts: { phone: "0412 345 678", ...ownerFacts() } }, { name: "x", facts: ownerFacts() }, { name: "x" }, undefined]) : undefined,
    update: type === "owner_update" ? { facts: maybe(0.6, ownerFacts), description: maybe(0.3, text), status: maybe(0.4, () => pick(["open", "temporarily_closed", "x"])), reopens: maybe(0.3, () => pick(["2027-01-01", "x"])), name: maybe(0.2, text), location: maybe(0.2, location), extra: maybe(0.03, odd) } : undefined,
    extra: maybe(0.02, odd),
  };
  if (body) out[type] = random() < 0.02 ? odd() : body;
  if (random() < 0.03) out[pick(["check", "report", "owner"])] ??= odd();
  return JSON.parse(JSON.stringify(out));
}
/** Half of them good, which few are by chance. */
const isGood = (input) => sdk.validateSubmission(input, new Date(NOW)).ok;
table("submission", Array.from({ length: count * 8 }, (_, i) => {
  let input = submission();
  for (let tries = 0; i % 2 && !isGood(input) && tries < 50; tries++) input = submission();
  return input;
}), (input) => {
  const checked = sdk.validateSubmission(input, new Date(NOW));
  return checked.ok ? { value: checked.value } : { errors: checked.errors };
});
table("addressProblems", Array.from({ length: count }, () => JSON.parse(JSON.stringify(address()))), (value) => sdk.addressProblems(value));
table("takenMonth", ["2026:11:03 14:22:01", "2026-11-03", " 2026:12:01", "1989:12:31 00:00:00", "2026:13:01", "0000:00:00 00:00:00", "", "2026", "1990-01"], (value) => sdk.photoTakenMonth(value, new Date(NOW)));
const VERSIONS = ["20261030T160000Z-abc1234", "20261330T160000Z-abc1234", "20260229T000000Z-abc1234", "20240229T235959Z", "20261030T240000Z-a", "x", "20261030T160000Zabc"];
table("dataVersionTime", VERSIONS, sdk.dataVersionTime);
table("time", ["2026-11-15", "2026-11-15T03:04:05Z", "2026-11-15T03:04:05.678Z", "2026-11-15T03:04:05.6789+10:30", "2026-11-15T03:04-01:00", "2024-02-29T00:00:00Z", "2026-02-29", "2026-13-01", "x", "1969-12-31T23:59:59Z", "2000-03-01T00:00:00Z"], (value) => {
  const time = Date.parse(value);
  // JavaScript rolls some impossible days over, and this package refuses them.
  return Number.isNaN(time) || value === "2026-02-29" ? null : time;
});
table("timeText", [0, NOW, 951782400000, 951868799999, -1, 4102444800000, 1709164800000], (ms) => new Date(ms).toISOString());

// Standing

const at = (hours) => new Date(NOW - hours * 3600000).toISOString();
table("standing", Array.from({ length: count * 3 }, () => {
  const evidence = () => ({ device: pick(["a", "b", "c", "adder"]), source: maybe(0.4, () => pick(["s1", "s2", "s3"])), day: at(pick([-5, 1, 10, 30, 50, 90])) });
  return JSON.parse(JSON.stringify({
    added: at(100),
    contributor: { device: "adder", source: maybe(0.5, () => pick(["s1", "s4"])), blocked: random() < 0.15, firstPlace: false },
    checks: random() < 0.8 ? some([1], 4).map(() => ({ ...evidence(), stillThere: random() < 0.75, nearby: random() < 0.85 })) : [],
    reports: random() < 0.6 ? some([1], 3).map(() => ({ ...evidence(), reason: "fake" })) : [],
    withdrawnAt: maybe(0.2, () => at(pick([80, 76, 50, 20, -5]))) ?? null,
    duplicateOf: maybe(0.15, () => ID(2)) ?? null,
    moderator: maybe(0.3, () => ({ action: pick(["restore", "restore", "hide"]), at: at(pick([-5, 5, 30, 60])) })) ?? null,
    now: at(0),
  }));
}), sdk.newPlaceStanding);

// Recent changes

const PLACE = { id: ID(7), name: null, kind: "campground", group: "overnight", location: { lat: -30, lon: 150 }, status: "open", updated: "2026-11-01T00:00:00Z", facts: { showers: true, pets: "no" }, fact_sources: { showers: "osm", pets: "osm" }, fact_dates: { showers: "2026-01-01T00:00:00Z" } };
table("recentChanges", Array.from({ length: count }, () => [
  some([1], 5).map((_, i) => ({ place: pick([ID(7), ID(7), ID(8)]), fact: pick(["showers", "pets", "website", "address"]), value: pick([null, true, "yes", { street: "Main St" }]), accepted: `2026-11-1${below(4)}T00:00:00Z`, in_data_at: pick([null, "2026-11-10T00:00:00Z", "2026-11-12T00:00:00Z"]) })),
  pick(["20261111T000000Z-abc1234", "20261110T000000Z-abc1234", "x"]),
  [{ place: ID(7), fact: "showers", value: true, received: "2026-11-01T00:00:00Z", sources: 1 }, { place: ID(7), fact: "pets", value: "yes", received: "2026-11-01T00:00:00Z", sources: 2 }, { place: ID(8), fact: "pets", value: "yes", received: "2026-11-01T00:00:00Z", sources: 1 }],
]), (changes, version, values) => {
  const place = sdk.withRecentChanges(PLACE, changes, version);
  return { place, unconfirmed: sdk.unconfirmedValuesFor(place, values).map((v) => v.fact) };
});
cases.recentPlace = PLACE;

// JPEG files

const segment = (marker, payload) => [0xff, marker, (payload.length + 2) >> 8, (payload.length + 2) & 255, ...payload];
const ascii = (value) => [...Buffer.from(value, "latin1")];
function jpeg() {
  const parts = [
    segment(0xe0, ascii("JFIF\0\x01\x02\x01\0H\0H\0\0")), segment(0xe1, ascii("Exif\0\0GPS")), segment(0xe1, ascii("http://ns.adobe.com/xap")), segment(0xe2, ascii("ICC_PROFILE\0x")), segment(0xe2, ascii("MPF\0x")), segment(0xed, ascii("Photoshop")), segment(0xfe, ascii("by Bob")),
    segment(0xe0, ascii("JFIF\0abc")), segment(0xe0, ascii("JFXX\0x")), segment(0xe2, ascii("FPXR\0")), segment(0xeb, ascii("JP")), segment(0xee, ascii("Adobe\0d")), segment(0xee, []), segment(0xef, ascii("x")),
    segment(0xc0, [8, 0, 10, 0, 20, 3]), segment(0xc4, [1, 2, 3]), [0xff], [0xff, 0xd0], [0xff, 0x01], [0, 1], segment(0xda, [1, 2]).concat([5, 0xff, 0, 6, 0xff, 0xd1, 7]),
  ];
  const bytes = [0xff, 0xd8, ...(random() < 0.9 ? parts[0] : []), ...some(parts, 7).flat(), ...(random() < 0.8 ? [0xff, 0xd9] : []), ...(random() < 0.3 ? pick([[0, 0], [0xff, 0xd8, 0xff, 0xe1], [0, 7]]) : [])];
  return bytes.slice(0, random() < 0.15 ? below(bytes.length) : bytes.length);
}
table("jpeg", Array.from({ length: count * 2 }, () => Buffer.from(jpeg()).toString("base64")), (data) => {
  const bytes = new Uint8Array(Buffer.from(data, "base64"));
  const size = sdk.jpegSize(bytes);
  return { size: size ? [size.width, size.height] : null, metadata: sdk.jpegMetadata(bytes), stripped: Buffer.from(sdk.stripJpegMetadata(bytes)).toString("base64") };
});

// Whole sessions of the clients. Each step is a call, with the intake's answers to the requests it makes. Every
// request, answer to the app, and stored value is kept.

const JPEG_FILE = Buffer.from([0xff, 0xd8, ...segment(0xe1, ascii("Exif\0\0GPS")), ...segment(0xc0, [8, 0, 10, 0, 20, 3]), ...segment(0xda, [1]), 9, 0xff, 0xd9]);
const THUMB_FILE = Buffer.from([0xff, 0xd8, ...segment(0xc0, [8, 0, 1, 0, 2, 3]), 0xff, 0xd9]);
let feedbackIDs = 0;
const newID = (prefix) => `${prefix}_${String(++feedbackIDs).padStart(26, "0")}`;

/** What the intake says of one item. */
function itemAnswer(prefix) {
  const roll = random();
  if (roll < 0.62) return { status: 202, id: newID(prefix), ...pick([{}, { state: "live" }, { state: "held", held_reason: pick(sdk.HELD_REASONS) }, { state: "held" }, { state: "x" }]) };
  if (roll < 0.66) return { status: 200 };
  if (roll < 0.74) return { status: 429, error: "rate_limited", retry_after: pick([undefined, 5, 120, 1e7, -1]) };
  if (roll < 0.8) return { status: pick([500, 503, 408]) };
  if (roll < 0.84) return { status: 401, error: pick(["attestation_invalid", "attestation_required"]), reason: pick([undefined, "unknown_key", "malformed"]), details: pick([undefined, ["counter"]]) };
  if (roll < 0.86) return { status: 401, error: "human_check_failed" };
  if (roll < 0.9) return { status: pick([400, 404, 403]) };
  return { status: pick([400, 401, 403, 409, 410]), error: "refused", details: ["no"] };
}

function respond(url, init, isPhotos) {
  const prefix = isPhotos ? "pho" : "fb";
  if (random() < 0.08) return null;
  if (random() < 0.04) return { status: pick([200, 403, 503, 404]), body: "<html>" };
  if (url.includes("/progress")) {
    const ids = new URL(url).searchParams.get("ids").split(",");
    return { status: pick([200, 200, 200, 429]), body: { items: ids.filter(() => random() < 0.9).map((id) => ({ id, state: pick([...sdk.PROGRESS_STATES, "x"]), reason: "why", held_reason: pick([...sdk.HELD_REASONS, ...sdk.PHOTO_HELD_REASONS]), by: pick(["rules", "reviewer", "x"]), place: ID(3), received: "2026-11-01T00:00:00Z", decided_at: "2026-11-02T00:00:00.5Z", in_data_at: "2026-11-03T00:00:00Z" })) } };
  }
  if (url.endsWith("/pass") && random() < 0.7) return { status: 200, body: { pass: `pass${below(100)}`, expires: new Date(clock + pick([60, 299, 301, 3600]) * 1000).toISOString() } };
  if (url.endsWith("/batch")) {
    const { items } = JSON.parse(init.body);
    const roll = random();
    if (roll < 0.06) return { status: pick([404, 405]), body: { error: "not_found" } };
    if (roll < 0.12) return { status: pick([400, 403, 413]), body: { error: "bad_batch" } };
    if (roll < 0.76) return { status: 200, body: { items: items.map(() => (random() < 0.03 ? pick([null, {}]) : itemAnswer(prefix))) } };
    if (roll < 0.8) return { status: 200, body: { items: [] } };
  }
  const { status, retry_after, ...body } = itemAnswer(prefix);
  if (url.endsWith("/photos") && random() < 0.1) return { status: 403, body: { error: "app_update_required", minimum: pick([undefined, "2.0"]) } };
  return { status, retryAfter: retry_after === undefined ? undefined : String(retry_after), body: { ...body, code: "OCDB-1234", token: TOKEN } };
}

let clock = NOW;

/** Plays one session and gives its script. */
async function session(isPhotos) {
  clock = NOW;
  let uuids = 0;
  const stored = new Map();
  const script = { photos: isPhotos, attests: random() < 0.5, humanCheck: random() < 0.15, maxQueueLength: pick([100, 100, 4]), maxBatchSize: pick([50, 50, 2, 1]), steps: [] };
  let step;
  let failures = 0;
  const storage = {
    getItem: (key) => stored.get(key) ?? null,
    setItem: (key, value) => {
      if (failures > 0) {
        failures--;
        throw new Error("full");
      }
      stored.set(key, value);
    },
    removeItem: (key) => void stored.delete(key),
  };
  const send = async (url, init) => {
    const body = init.body instanceof Uint8Array ? { sha256: createHash("sha256").update(init.body).digest("hex") } : init.body === undefined ? null : JSON.parse(init.body);
    step.requests.push({ url, method: init.method, headers: init.headers, body });
    const answer = respond(url, init, isPhotos);
    step.answers.push(answer);
    if (!answer) throw new Error("offline");
    return { status: answer.status, headers: { get: () => answer.retryAfter ?? null }, json: async () => (typeof answer.body === "string" ? JSON.parse(answer.body) : answer.body) };
  };
  const options = {
    endpoint: "https://intake.example.org/base/", appKey: "example-key", appVersion: "1.2.3", storage, fetch: send, fetchPhoto: send,
    randomUUID: () => `00000000-0000-4000-8000-${String(++uuids).padStart(12, "0")}`, now: () => clock, random: () => 0.25, maxQueueLength: script.maxQueueLength, maxBatchSize: script.maxBatchSize,
    ...(script.attests ? { attest: async ({ bodySha256 }) => ({ "x-attest-assertion": bodySha256 }) } : {}),
    ...(script.humanCheck ? { humanCheck: async ({ bodySha256 }) => `human ${bodySha256}` } : {}),
    onAnswered: (answer) => void step.told.push(answer),
    onAttestationRejected: (error, refusal) => void step.told.push({ error, ...refusal }),
    onQueueUnreadable: ({ keptAt }) => void step.told.push({ keptAt }),
    resolveNewPlace: async (ref) => (ref === "gone" ? { status: "dropped" } : ref === "lost" ? { status: "unknown" } : (step.status ?? { status: "waiting" })),
    loadPhoto: async (key) => {
      if (key === "missing") return null;
      if (key === "broken") throw new Error("busy");
      return key === "bad" ? { full: THUMB_FILE, thumb: Buffer.from("no") } : { full: JPEG_FILE, thumb: THUMB_FILE };
    },
    onPhotoSettled: (settled) => void step.told.push(settled),
  };
  const make = () => (isPhotos ? sdk.createPhotoClient(options) : sdk.createFeedbackClient(options));
  let client = make();
  const refs = [];
  const newPlaceRefs = [];
  const sent = [];
  const ref = () => {
    const made = maybe(0.7, () => `r${refs.length}`);
    refs.push(made);
    return made;
  };
  const target = () => (newPlaceRefs.length && random() < 0.4 ? { newPlace: pick(newPlaceRefs) } : random() < 0.03 ? { newPlace: "nobody" } : ID(1 + below(3)));
  const contributor = "contributor_0123456789";
  const common = () => ({ contributor: random() < 0.9 ? contributor : "short", consent: random() < 0.98, ref: ref() });
  const PROOF = "abc.def";
  const feedbackSteps = [
    () => ["report", { place: target(), report: pick([{ kind: "fact", fact: "showers", value: true }, { kind: "doubt", fact: "pets" }, { kind: "closed", note: "Gate locked", first_hand: "says_so" }, { kind: "fact", fact: "showers", value: "x" }]), ...common() }],
    () => {
      const input = { place: null, location: { lat: -30.12345678, lon: 150 }, report: { kind: "new_place", name: "River bend", place_kind: "free_camp" }, ...common() };
      if (input.ref && input.consent && input.contributor === contributor) newPlaceRefs.push(input.ref);
      return ["report", input];
    },
    () => ["reportFacts", { place: target(), facts: pick([{ showers: true, pets: "yes", website: "https://example.com" }, { fee: "donation" }, { showers: true, pets: "x" }, {}]), first_hand: pick([undefined, "seen_nearby"]), ...common() }],
    () => ["review", { place: target(), review: { stars: 4, text: "Quiet spot", visited: "2026-10" }, contributorProof: maybe(0.3, () => PROOF), ...common() }],
    () => ["check", { place: target(), check: { visited: "2026-11-14", still_there: true, nearby: true }, ...common() }],
    () => ["reportReview", { place: ID(1), review: REVIEW, reason: "fake", ...common() }],
    () => ["withdraw", { place: ID(1), ...common() }],
    () => ["eraseReviews", { contributorProof: maybe(0.3, () => PROOF), ...common() }],
    () => ["newPlace", pick([...newPlaceRefs, "nobody"])],
    () => ["ownerClaim", { place: ID(1), owner: { name: "Bob", email: "bob@example.com" }, proofUrl: "https://example.com/a", termsAccepted: random() < 0.9 }],
    () => ["ownerListing", { location: { lat: -30, lon: 150 }, owner: { name: "Bob", email: "bob@example.com" }, proofUrl: "https://example.com/a", listing: { name: "Farm", facts: { phone: "0412 345 678" } }, termsAccepted: true }],
    () => ["ownerUpdate", TOKEN, { place: ID(1), update: pick([{ facts: { showers: false } }, { status: "temporarily_closed", reopens: "2027-01-01" }]), termsAccepted: true }],
  ];
  const photoPlace = () => (random() < 0.5 ? ID(1) : { newPlace: pick(["later", "later", "later", "gone", "lost"]) });
  const photoSteps = [
    ...Array(4).fill(() => ["photo", { place: photoPlace(), key: pick([undefined, "k1", "k2", "missing", "broken", "bad"]), contributor, consent: random() < 0.98, focus: maybe(0.3, () => pick([{ x: 0.12345, y: 1 }, { x: 2, y: 0 }])), caption: maybe(0.3, () => pick(["OUR CAMP SITE AT DUSK", "  ", "x".repeat(201)])), taken: maybe(0.3, () => pick(["2026-10", "2027-01"])) }]),
    () => ["photoPass", { renew: random() < 0.2 }],
    () => ["photoPass", { renew: false }],
    () => ["reportPhoto", { place: ID(1), photo: PHOTO, reason: "spam_ad", ...common() }],
    () => ["votePhoto", { place: ID(1), ...pick([{ photo: PHOTO }, { commons: "Camp site.jpg" }]), vote: "helpful", ...common() }],
    () => ["removePhoto", { place: ID(1), photo: PHOTO, contributorProof: maybe(0.3, () => PROOF), ...common() }],
    () => ["erasePhotos", { ...common() }],
    () => ["setHeroPhoto", TOKEN, { place: ID(1), ...pick([{ photo: PHOTO }, { commons: "Camp site.jpg" }, { none: true }]), consent: true }],
  ];
  const sharedSteps = [
    () => ["flush", { ignoreBackoff: random() < 0.4 }],
    () => ["flush", {}],
    () => ["pending"],
    () => ["queueSummary"],
    () => ["queuedRefs"],
    () => ["progress", [...some([...sent, ID(1), "x"], 4)]],
  ];
  for (let i = 4 + below(14); i > 0; i--) {
    step = { advance: pick([0, 0, 1000, 60000, 3600000, 90000000, 86400000 * 31, -60000]), requests: [], answers: [], told: [] };
    clock += step.advance;
    if (random() < 0.12) {
      step.restart = true;
      client = make();
    }
    if (random() < 0.03) {
      step.store = pick(["[{", "{}", "[]"]);
      step.restart = true;
      stored.set(isPhotos ? "ocdb.photos.queue" : "ocdb.feedback.queue", step.store);
      client = make();
    }
    if (random() < 0.05) step.failures = failures = 1;
    if (isPhotos && random() < 0.5) step.status = { status: "sent", place: ID(9) };
    const [call, ...args] = JSON.parse(JSON.stringify(pick([...(isPhotos ? photoSteps : feedbackSteps), ...sharedSteps])()));
    step.call = call;
    step.args = args;
    try {
      const given = call === "photo" ? [{ ...args[0], full: JPEG_FILE, thumb: THUMB_FILE }] : args;
      step.result = (await client[call](...given)) ?? null;
      for (const one of [step.result].flat()) if (typeof one?.id === "string" && one.id) sent.push(one.id);
    } catch (error) {
      step.thrown = { name: error.name, errors: error.errors, httpStatus: error.httpStatus, details: error.details };
    }
    // The hook for an unreadable queue is not waited for.
    await new Promise((resolve) => setImmediate(resolve));
    failures = 0;
    step.stored = Object.fromEntries([...stored].map(([key, value]) => { try { return [key, JSON.parse(value)]; } catch { return [key, value]; } }));
    script.steps.push(step);
  }
  return script;
}
cases.sessions = [];
for (let i = 0; i < count; i++) cases.sessions.push(await session(i % 3 === 2));
cases.files = { full: JPEG_FILE.toString("base64"), thumb: THUMB_FILE.toString("base64") };
cases.now = NOW;

writeFileSync(file, `{\n${Object.entries(cases).map(([name, value]) => `${JSON.stringify(name)}: ${Array.isArray(value) ? `[\n${value.map((v) => JSON.stringify(v)).join(",\n")}\n]` : JSON.stringify(value)}`).join(",\n")}\n}\n`);
