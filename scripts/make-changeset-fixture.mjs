// Writes the changeset fixture the tests apply: a changeset recorded by
// SQLite's own session extension, over every kind of value and change, with
// the SQL of the database before and after it.
//
//   node scripts/make-changeset-fixture.mjs
//
// Needs Node 22.5 or later, for node:sqlite.

import { writeFileSync } from "node:fs";
import { DatabaseSync } from "node:sqlite";

const folder = new URL("../Tests/OpenCampingDBPlacesTests/Fixtures/", import.meta.url);
const long = "long ".repeat(4000);

const before = `
CREATE TABLE "values" (id TEXT PRIMARY KEY NOT NULL, "a ""quoted"" name" TEXT, whole INTEGER, real REAL, bytes BLOB, "group" TEXT);
CREATE TABLE pairs (note TEXT, b INTEGER NOT NULL, a TEXT NOT NULL, PRIMARY KEY (a, b));
CREATE TABLE numbered (id INTEGER PRIMARY KEY NOT NULL, name TEXT);
CREATE INDEX values_group ON "values" ("group");
INSERT INTO "values" VALUES ('changed', 'old', 1, 1.5, x'00ff', NULL), ('deleted', '', -1, -0.1, x'', 'g'), ('emptied', 'text', 2, 2.5, x'01', 'g'), ('kept', 'same', 3, 3.5, NULL, NULL);
INSERT INTO pairs VALUES ('one', 1, 'x'), ('two', 2, 'x'), (NULL, 1, 'y');
INSERT INTO numbered VALUES (1, 'a'), (-5, 'b');
`;
const changes = `
UPDATE "values" SET "a ""quoted"" name" = 'Coöperative café 🏕', whole = 9223372036854775807, real = 0.1, "group" = 'now set' WHERE id = 'changed';
UPDATE "values" SET "a ""quoted"" name" = '', whole = NULL, real = NULL, bytes = x'', "group" = NULL WHERE id = 'emptied';
DELETE FROM "values" WHERE id = 'deleted';
INSERT INTO "values" VALUES ('added', '${long}', -9223372036854775808, 1e300, zeroblob(300), 'x'), ('nulls', NULL, NULL, NULL, NULL, NULL);
UPDATE pairs SET note = 'uno' WHERE a = 'x' AND b = 1;
UPDATE pairs SET b = 7 WHERE a = 'y';
DELETE FROM pairs WHERE a = 'x' AND b = 2;
INSERT INTO numbered VALUES (4294967296, 'c');
UPDATE numbered SET name = 'd' WHERE id = -5;
`;

const db = new DatabaseSync(":memory:");
db.exec(before);
const session = db.createSession();
db.exec(changes);
writeFileSync(new URL("changeset.bin", folder), session.changeset());
writeFileSync(new URL("before.sql", folder), before);
writeFileSync(new URL("changes.sql", folder), changes);
