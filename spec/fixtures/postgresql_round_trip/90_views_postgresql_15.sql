-- requires server_version_num >= 150000
CREATE VIEW views_invoker WITH (security_invoker = true, security_barrier = false) AS SELECT id FROM views_items;
