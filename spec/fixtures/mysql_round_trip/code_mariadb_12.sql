-- requires mariadb >= 12.3
-- Triggers for several events. Everything here is prefixed mycode_.

CREATE TABLE mycode_fired (id int PRIMARY KEY, fired varchar(200) DEFAULT '');
CREATE TRIGGER mycode_tr_b_update BEFORE UPDATE ON mycode_fired FOR EACH ROW SET NEW.fired = CONCAT(NEW.fired, 'b,');
CREATE TRIGGER mycode_tr_z_insert BEFORE INSERT ON mycode_fired FOR EACH ROW SET NEW.fired = CONCAT(NEW.fired, 'z,');
CREATE TRIGGER mycode_tr_y_both BEFORE UPDATE OR INSERT ON mycode_fired FOR EACH ROW SET NEW.fired = CONCAT(NEW.fired, 'y,');
CREATE TRIGGER mycode_tr_a_insert BEFORE INSERT ON mycode_fired FOR EACH ROW SET NEW.fired = CONCAT(NEW.fired, 'a,');
CREATE TRIGGER mycode_tr_c_first BEFORE INSERT OR UPDATE ON mycode_fired FOR EACH ROW PRECEDES mycode_tr_y_both SET NEW.fired = CONCAT(NEW.fired, 'c,');
CREATE TRIGGER mycode_tr_all AFTER DELETE OR INSERT OR UPDATE ON mycode_fired FOR EACH ROW SET @fired = 1;
CREATE TRIGGER mycode_tr_column BEFORE UPDATE OF fired ON mycode_fired FOR EACH ROW SET NEW.fired = CONCAT(NEW.fired, 'column,');
