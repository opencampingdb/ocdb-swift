
CREATE TABLE "values" (id TEXT PRIMARY KEY NOT NULL, "a ""quoted"" name" TEXT, whole INTEGER, real REAL, bytes BLOB, "group" TEXT);
CREATE TABLE pairs (note TEXT, b INTEGER NOT NULL, a TEXT NOT NULL, PRIMARY KEY (a, b));
CREATE TABLE numbered (id INTEGER PRIMARY KEY NOT NULL, name TEXT);
CREATE INDEX values_group ON "values" ("group");
INSERT INTO "values" VALUES ('changed', 'old', 1, 1.5, x'00ff', NULL), ('deleted', '', -1, -0.1, x'', 'g'), ('emptied', 'text', 2, 2.5, x'01', 'g'), ('kept', 'same', 3, 3.5, NULL, NULL);
INSERT INTO pairs VALUES ('one', 1, 'x'), ('two', 2, 'x'), (NULL, 1, 'y');
INSERT INTO numbered VALUES (1, 'a'), (-5, 'b');
