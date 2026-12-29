-- requires mysql >= 9.7
-- Kinds of views that MySQL 9 has added. Everything here is prefixed mycode_.

CREATE TABLE mycode_customers (id INT PRIMARY KEY, name VARCHAR(20));
CREATE TABLE mycode_orders (id INT PRIMARY KEY, customer_id INT, total INT, FOREIGN KEY (customer_id) REFERENCES mycode_customers (id));

CREATE JSON RELATIONAL DUALITY VIEW mycode_v_duality AS
  SELECT JSON_DUALITY_OBJECT(WITH (INSERT, UPDATE, DELETE) '_id': id, 'name': name,
    'orders': (SELECT JSON_ARRAYAGG(JSON_DUALITY_OBJECT('id': id, 'total': total)) FROM mycode_orders WHERE mycode_orders.customer_id = mycode_customers.id))
  FROM mycode_customers;
CREATE SQL SECURITY INVOKER JSON DUALITY VIEW mycode_v_duality_invoker AS SELECT JSON_DUALITY_OBJECT('_id': id) FROM mycode_customers;

CREATE MATERIALIZED VIEW mycode_v_z_materialized (id, orders) AS SELECT customer_id, COUNT(*) FROM mycode_orders GROUP BY customer_id;
CREATE VIEW mycode_v_a_reads_materialized AS SELECT id FROM mycode_v_z_materialized;
