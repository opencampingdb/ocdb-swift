// Writes Sources/OpenCampingDBPlaces/Generated.swift, the facts of a place and
// the kind table, from the data repository's schema/place.schema.json and
// schema/kinds.json.
//
//   node scripts/generate-types.mjs <ref>
//
// <ref> is a commit or tag of opencampingdb/data, read from
// raw.githubusercontent.com, so the output names the schema it came from. Run
// it when a new format adds a fact, then commit the file.
//
// Every list of strings becomes an open type, so a value from a later release
// never stops a place from being read.

import { writeFile } from "node:fs/promises";

const ref = process.argv[2];
if (!ref) {
  console.error("usage: node scripts/generate-types.mjs <ref of opencampingdb/data>");
  process.exit(2);
}

async function load(path) {
  const url = `https://raw.githubusercontent.com/opencampingdb/data/${ref}/${path}`;
  const res = await fetch(url);
  if (!res.ok) throw new Error(`${url}: HTTP ${res.status}`);
  return res.json();
}

const schema = await load("schema/place.schema.json");
const kinds = await load("schema/kinds.json");

const KEYWORDS = new Set(["operator", "public", "private", "default", "in", "is", "as", "for", "case", "internal", "open"]);
const RENAMED = { "2wd": "twoWheelDrive", awd: "allWheelDrive", "4wd": "fourWheelDrive" };
const camel = (name) => RENAMED[name] ?? name.toLowerCase().replace(/_+([a-z0-9])/g, (_, c) => c.toUpperCase());
const pascal = (name) => camel(name).replace(/^./, (c) => c.toUpperCase());
const safe = (name) => {
  if (!/^[a-z][A-Za-z0-9]*$/.test(name)) throw new Error(`${name} is not a Swift name: add it to RENAMED`);
  return KEYWORDS.has(name) ? `\`${name}\`` : name;
};
const quote = (text) => {
  if (/["\\\n]/.test(text)) throw new Error(`cannot quote ${text}`);
  return `"${text}"`;
};

function doc(node, indent) {
  const parts = [];
  if (typeof node.description === "string") parts.push(node.description);
  if (typeof node["x-osm"] === "string") parts.push(`OSM: ${node["x-osm"]}`);
  if (parts.length === 0) return [];
  const lines = parts.join("\n\n").split("\n").map((line) => `${indent}///${line ? ` ${line}` : ""}`);
  return node.deprecated === true ? [...lines, `${indent}///`, `${indent}/// Retired: no new values are taken.`] : lines;
}

function openType(name, values, indent) {
  const inner = `${indent}    `;
  return [
    `${indent}public struct ${name}: OpenValue {`,
    ...values.map((v) => `${inner}public static let ${safe(camel(v))} = Self(rawValue: ${quote(v)})`),
    "",
    `${inner}public let rawValue: String`,
    `${inner}public init(rawValue: String) { self.rawValue = rawValue }`,
    `${indent}}`,
  ];
}

/** A list that mixes true, false and strings, such as fee. */
function flagType(name, values, indent) {
  const inner = `${indent}    `;
  const words = values.filter((v) => typeof v === "string");
  return [
    `${indent}public enum ${name}: Hashable, Sendable, Decodable {`,
    `${inner}case yes`,
    `${inner}case no`,
    ...words.map((v) => `${inner}case ${safe(camel(v))}`),
    `${inner}/// A value this version of the package does not know.`,
    `${inner}case other(String)`,
    "",
    `${inner}public init(from decoder: any Decoder) throws {`,
    `${inner}    let value = try decoder.singleValueContainer()`,
    `${inner}    if let flag = try? value.decode(Bool.self) {`,
    `${inner}        self = flag ? .yes : .no`,
    `${inner}        return`,
    `${inner}    }`,
    `${inner}    let word = try value.decode(String.self)`,
    `${inner}    switch word {`,
    ...words.map((v) => `${inner}    case ${quote(v)}: self = .${camel(v)}`),
    `${inner}    default: self = .other(word)`,
    `${inner}    }`,
    `${inner}}`,
    `${indent}}`,
  ];
}

const OSM_TYPES = new Set(["node", "way", "relation"]);

/** The Swift type of a property, with any type it needs declared in `nested`. */
function typeOf(name, node, parent, nested, indent) {
  if (Array.isArray(node.enum)) {
    if (node.enum.every((v) => OSM_TYPES.has(v))) return "OSMElementType";
    const typeName = name === "type" ? `${parent}Type` : pascal(name);
    nested.push(node.enum.every((v) => typeof v === "string") ? openType(typeName, node.enum, indent) : flagType(typeName, node.enum, indent));
    return typeName;
  }
  switch (node.type) {
    case "string":
      return "String";
    case "integer":
      return "Int";
    case "number":
      return "Double";
    case "boolean":
      return "Bool";
    case "array":
      // fuels holds fuel types, entrances holds entrances.
      return `[${typeOf(name.replace(/s$/, ""), node.items, parent, nested, indent)}]`;
    case "object": {
      const typeName = pascal(name);
      nested.push(structOf(typeName, node, indent));
      return typeName;
    }
    default:
      throw new Error(`${parent}.${name}: no Swift type for ${JSON.stringify(node).slice(0, 200)}`);
  }
}

function structOf(name, node, indent, conformances = "Hashable, Sendable, Decodable") {
  const inner = `${indent}    `;
  const required = new Set(node.required ?? []);
  const nested = [];
  const fields = [];
  for (const [key, child] of Object.entries(node.properties)) {
    const type = typeOf(key, child, name, nested, inner);
    fields.push({ key, name: camel(key), type, needed: required.has(key), doc: doc(child, inner) });
  }
  return [
    `${indent}public struct ${name}: ${conformances} {`,
    ...fields.flatMap((f) => [...f.doc, `${inner}public let ${safe(f.name)}: ${f.type}${f.needed ? "" : "?"}`]),
    "",
    `${inner}private enum CodingKeys: String, CodingKey {`,
    ...fields.map((f) => `${inner}    case ${safe(f.name)}${f.name === f.key ? "" : ` = ${quote(f.key)}`}`),
    `${inner}}`,
    "",
    `${inner}public init(from decoder: any Decoder) throws {`,
    `${inner}    let values = try decoder.container(keyedBy: CodingKeys.self)`,
    ...fields.map((f) => `${inner}    ${safe(f.name)} = ${f.needed ? `try values.decode(${f.type}.self, forKey: .${f.name})` : `values.known(.${f.name})`}`),
    `${inner}}`,
    ...nested.flatMap((lines) => ["", ...lines]),
    `${indent}}`,
  ];
}

const props = schema.properties;
const osm = props.osm.oneOf.find((n) => n.type === "object");
const rating = props.rating.oneOf.find((n) => n.type === "object");
const sources = Object.values(props.fact_sources.patternProperties)[0].enum;

const out = [
  `// Generated by scripts/generate-types.mjs from opencampingdb/data at ${ref}.`,
  "// Do not edit by hand: run the script again.",
  "",
  "/// The kind of a place, such as `free_camp`. New kinds may arrive in any release: show one you do not know under its group.",
  ...openType("Kind", kinds.kinds.map((k) => k.code), ""),
  "",
  "/// The family a kind belongs to, such as `overnight` for places to stay.",
  ...openType("PlaceGroup", kinds.groups, ""),
  "",
  "/// Where a value came from. Treat a source you do not know as not from OpenStreetMap.",
  ...openType("FactSource", sources, ""),
  "",
  ...doc(props.status, ""),
  ...openType("PlaceStatus", props.status.enum.filter((v) => v !== "merged"), ""),
  "",
  ...doc(props.standing, ""),
  ...openType("PlaceStanding", props.standing.enum, ""),
  "",
  "/// The type of an OpenStreetMap object.",
  ...openType("OSMElementType", [...OSM_TYPES], ""),
  "",
  "extension Kind {",
  "    /// Every kind this version of the package knows, with its label and group.",
  "    static let known: [String: (label: String, group: PlaceGroup)] = [",
  ...kinds.kinds.map((k) => `        ${quote(k.code)}: (${quote(k.label)}, .${camel(k.group)}),`),
  "    ]",
  "}",
  "",
  ...doc(osm, ""),
  "/// The OpenStreetMap object a place comes from.",
  ...structOf("OSMObject", osm, ""),
  "",
  "/// The rating travellers gave a place.",
  ...structOf("PlaceRating", rating, ""),
  "",
  ...doc(props.label, ""),
  ...structOf("PlaceLabel", props.label, ""),
  "",
  "/// The name of a yes or no fact, to filter by or count.",
  ...openType("YesNoFact", Object.entries(props.facts.properties).filter(([, node]) => node.type === "boolean").map(([key]) => key), ""),
  "",
  "/// The facts of a place. Every fact is optional: a missing fact means not known, never no and never safe.",
  ...structOf("Facts", props.facts, ""),
  "",
];

await writeFile(new URL("../Sources/OpenCampingDBPlaces/Generated.swift", import.meta.url), out.join("\n"));
console.log(`Generated.swift written from ${ref}`);
