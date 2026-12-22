-- requires mariadb >= 11.7
-- UUID and INET4 (10.7 and 10.10), vectors (11.7), sequences in defaults

CREATE TABLE mytables_ma11_types (
  id uuid PRIMARY KEY DEFAULT uuid(),
  address inet4 DEFAULT '127.0.0.1',
  embedding vector(4) NOT NULL,
  VECTOR INDEX mytables_ma11_vector (embedding) M=8 DISTANCE=cosine
);
CREATE SEQUENCE mytables_ma11_ids START WITH 10 INCREMENT BY 5;
CREATE TABLE mytables_ma11_sequence (id int DEFAULT nextval(mytables_ma11_ids), b int DEFAULT (next value for mytables_ma11_ids + 1));
