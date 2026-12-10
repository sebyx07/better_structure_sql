-- Version-portable trigger fixture independent of SQL-standard function bodies.
CREATE TABLE events (id integer NOT NULL) PARTITION BY RANGE (id);
CREATE TABLE a_events_left PARTITION OF events FOR VALUES FROM (0) TO (10);
CREATE TABLE events_right PARTITION OF events FOR VALUES FROM (10) TO (20);
CREATE TABLE events_same PARTITION OF events FOR VALUES FROM (20) TO (30) PARTITION BY RANGE (id);
CREATE TABLE a_events_nested PARTITION OF events_same DEFAULT;
CREATE TABLE events_default PARTITION OF events DEFAULT;
CREATE FUNCTION capture_change() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEW;
END
$$;
CREATE TRIGGER capture_event AFTER INSERT ON events
  FOR EACH ROW EXECUTE FUNCTION capture_change();
ALTER TABLE events ENABLE ALWAYS TRIGGER capture_event;
ALTER TABLE ONLY a_events_left ENABLE REPLICA TRIGGER capture_event;
ALTER TABLE ONLY events_right DISABLE TRIGGER capture_event;
ALTER TABLE ONLY events_default ENABLE TRIGGER capture_event;
-- events_same retains ALWAYS, even though its mode equals its parent's mode.
CREATE TABLE ordinary_events (id integer PRIMARY KEY);
CREATE TABLE ordinary_children (event_id integer REFERENCES ordinary_events(id));
CREATE TRIGGER capture_ordinary BEFORE INSERT ON ordinary_events
  FOR EACH ROW EXECUTE FUNCTION capture_change();
