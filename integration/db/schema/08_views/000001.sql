CREATE OR REPLACE VIEW "active_documents" AS
SELECT id,
    tenant_id,
    slug,
    title
   FROM documents
  WHERE (archived_at IS NULL);

CREATE OR REPLACE VIEW "active_products_view" AS
SELECT p.id,
    p.name,
    p.sku,
    p.price,
    p.stock_quantity,
    c.name AS category_name,
    p.created_at
   FROM (products p
     JOIN categories c ON ((c.id = p.category_id)))
  WHERE (p.is_active = true)
  ORDER BY p.created_at DESC;

CREATE OR REPLACE VIEW "large_view_00" AS
SELECT id,
    name,
    status,
    active,
    created_at
   FROM large_table_000
  WHERE (active = true);

CREATE OR REPLACE VIEW "large_view_01" AS
SELECT id,
    name,
    status,
    active,
    created_at
   FROM large_table_002
  WHERE (active = true);

CREATE OR REPLACE VIEW "large_view_02" AS
SELECT id,
    name,
    status,
    active,
    created_at
   FROM large_table_004
  WHERE (active = true);

CREATE OR REPLACE VIEW "large_view_03" AS
SELECT id,
    name,
    status,
    active,
    created_at
   FROM large_table_006
  WHERE (active = true);

CREATE OR REPLACE VIEW "large_view_04" AS
SELECT id,
    name,
    status,
    active,
    created_at
   FROM large_table_008
  WHERE (active = true);

CREATE OR REPLACE VIEW "large_view_05" AS
SELECT id,
    name,
    status,
    active,
    created_at
   FROM large_table_010
  WHERE (active = true);

CREATE OR REPLACE VIEW "large_view_06" AS
SELECT id,
    name,
    status,
    active,
    created_at
   FROM large_table_012
  WHERE (active = true);

CREATE OR REPLACE VIEW "large_view_07" AS
SELECT id,
    name,
    status,
    active,
    created_at
   FROM large_table_014
  WHERE (active = true);

CREATE OR REPLACE VIEW "large_view_08" AS
SELECT id,
    name,
    status,
    active,
    created_at
   FROM large_table_016
  WHERE (active = true);

CREATE OR REPLACE VIEW "large_view_09" AS
SELECT id,
    name,
    status,
    active,
    created_at
   FROM large_table_018
  WHERE (active = true);

CREATE OR REPLACE VIEW "large_view_10" AS
SELECT id,
    name,
    status,
    active,
    created_at
   FROM large_table_020
  WHERE (active = true);

CREATE OR REPLACE VIEW "large_view_11" AS
SELECT id,
    name,
    status,
    active,
    created_at
   FROM large_table_022
  WHERE (active = true);

CREATE OR REPLACE VIEW "large_view_12" AS
SELECT id,
    name,
    status,
    active,
    created_at
   FROM large_table_024
  WHERE (active = true);

CREATE OR REPLACE VIEW "large_view_13" AS
SELECT id,
    name,
    status,
    active,
    created_at
   FROM large_table_026
  WHERE (active = true);

CREATE OR REPLACE VIEW "large_view_14" AS
SELECT id,
    name,
    status,
    active,
    created_at
   FROM large_table_028
  WHERE (active = true);

CREATE OR REPLACE VIEW "large_view_15" AS
SELECT id,
    name,
    status,
    active,
    created_at
   FROM large_table_030
  WHERE (active = true);

CREATE OR REPLACE VIEW "large_view_16" AS
SELECT id,
    name,
    status,
    active,
    created_at
   FROM large_table_032
  WHERE (active = true);

CREATE OR REPLACE VIEW "large_view_17" AS
SELECT id,
    name,
    status,
    active,
    created_at
   FROM large_table_034
  WHERE (active = true);

CREATE OR REPLACE VIEW "large_view_18" AS
SELECT id,
    name,
    status,
    active,
    created_at
   FROM large_table_036
  WHERE (active = true);

CREATE OR REPLACE VIEW "large_view_19" AS
SELECT id,
    name,
    status,
    active,
    created_at
   FROM large_table_038
  WHERE (active = true);

CREATE OR REPLACE VIEW "user_post_stats" AS
SELECT u.id AS user_id,
    u.email,
    count(p.id) AS total_posts,
    count(p.id) FILTER (WHERE (p.published_at IS NOT NULL)) AS published_posts,
    max(p.published_at) AS last_published_at
   FROM (users u
     LEFT JOIN posts p ON ((p.user_id = u.id)))
  GROUP BY u.id, u.email;

CREATE MATERIALIZED VIEW IF NOT EXISTS "product_category_summary" AS
SELECT c.id AS category_id,
    c.name AS category_name,
    count(p.id) AS product_count,
    avg(p.price) AS avg_price,
    min(p.price) AS min_price,
    max(p.price) AS max_price,
    sum(p.stock_quantity) AS total_stock
   FROM (categories c
     LEFT JOIN products p ON (((p.category_id = c.id) AND (p.is_active = true))))
  GROUP BY c.id, c.name;

CREATE INDEX index_product_category_summary_on_avg_price ON public.product_category_summary USING btree (avg_price);
CREATE UNIQUE INDEX index_product_category_summary_on_category_id ON public.product_category_summary USING btree (category_id);
