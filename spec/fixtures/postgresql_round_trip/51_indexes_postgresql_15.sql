-- requires server_version_num >= 150000
CREATE TABLE idx_v15 (org int, id int, note text,
  CONSTRAINT idx_v15_fk FOREIGN KEY (org, id) REFERENCES idx_users (org, id) ON DELETE SET NULL (id) ON UPDATE CASCADE);
CREATE UNIQUE INDEX idx_v15_nulls ON idx_v15 (org, note) INCLUDE (id) NULLS NOT DISTINCT WITH (fillfactor = 90) WHERE id > 0;
-- PostgreSQL prints (day) or (hotel) as SET column for these two partitions, whose columns are numbered differently
CREATE TABLE idx_nights (day int, hotel int, room int) PARTITION BY LIST (day);
CREATE TABLE idx_nights_1 (gone int, day int, hotel int, room int);
CREATE TABLE idx_nights_2 (gone int, day int, hotel int, room int);
ALTER TABLE idx_nights_1 DROP COLUMN gone;
ALTER TABLE idx_nights_2 DROP COLUMN gone;
ALTER TABLE idx_nights ATTACH PARTITION idx_nights_1 FOR VALUES IN (1);
ALTER TABLE idx_nights ATTACH PARTITION idx_nights_2 FOR VALUES IN (2);
ALTER TABLE idx_nights ADD CONSTRAINT idx_nights_fk FOREIGN KEY (hotel, room) REFERENCES idx_users (org, id) ON DELETE SET NULL (room);
ALTER TABLE idx_nights ADD CONSTRAINT idx_nights_hotel_fk FOREIGN KEY (hotel) REFERENCES idx_users ON DELETE SET DEFAULT (hotel);
ALTER TABLE idx_nights_2 RENAME CONSTRAINT idx_nights_fk TO idx_nights_2_fk;
