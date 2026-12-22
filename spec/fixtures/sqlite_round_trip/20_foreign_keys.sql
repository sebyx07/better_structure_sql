-- Cycles, and tables created before the tables they refer to in name order
CREATE TABLE a_departments (id INTEGER PRIMARY KEY, manager_id INTEGER REFERENCES b_employees (id) DEFERRABLE INITIALLY DEFERRED);
CREATE TABLE b_employees (
  id INTEGER PRIMARY KEY,
  department_id INTEGER NOT NULL REFERENCES a_departments,
  boss_id INTEGER REFERENCES b_employees (id) ON DELETE SET NULL
);

CREATE TABLE c_places (code TEXT, country TEXT, PRIMARY KEY (code, country));
CREATE TABLE a_visits (
  id INTEGER PRIMARY KEY,
  code TEXT,
  country TEXT,
  CONSTRAINT fk_visits_places FOREIGN KEY (code, country) REFERENCES c_places (code, country)
    ON UPDATE CASCADE ON DELETE RESTRICT NOT DEFERRABLE
);
