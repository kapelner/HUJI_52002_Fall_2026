-- the data of the Lecture 11 demo, simulated inside Postgres: 10 million rows, 20 features (about 2 GB on disk)
--   createdb lec11 && psql lec11 -f big_table.sql
SELECT setseed(0.52002);
CREATE UNLOGGED TABLE big AS                              -- UNLOGGED: no crash protection, but faster to fill
  SELECT id,
         10 * sin(pi() * x1 * x2) + 20 * (x3 - 0.5)^2 + 10 * x4 * (x5 > 0.5)::int + random_normal() AS y,
         x1, x2, x3, x4, x5, x6, x7, x8, x9, x10, x11, x12, x13, x14, x15, x16, x17, x18, x19, x20
    FROM (SELECT id, random() AS x1,  random() AS x2,  random() AS x3,  random() AS x4,  random() AS x5,
                 random() AS x6,  random() AS x7,  random() AS x8,  random() AS x9,  random() AS x10,
                 random() AS x11, random() AS x12, random() AS x13, random() AS x14, random() AS x15,
                 random() AS x16, random() AS x17, random() AS x18, random() AS x19, random() AS x20
            FROM generate_series(1, 10000000) AS id) AS s;
ALTER TABLE big ADD PRIMARY KEY (id);
VACUUM ANALYZE big;
