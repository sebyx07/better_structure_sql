CREATE TABLE IF NOT EXISTS `accounts` (
  `id` int unsigned NOT NULL AUTO_INCREMENT,
  `region` char(2) NOT NULL,
  `code` varchar(20) COLLATE latin1_bin NOT NULL,
  `status` enum('active','it''s','closed') NOT NULL DEFAULT 'active',
  `flags` set('a','b','c') DEFAULT 'a,b',
  `price` decimal(10,2) NOT NULL DEFAULT 0.00,
  `quantity` smallint unsigned NOT NULL DEFAULT 1,
  `total` decimal(12,2) GENERATED ALWAYS AS ((`price` * `quantity`)) STORED,
  `label` varchar(50) GENERATED ALWAYS AS (concat(`region`,_utf8mb4'-',convert(`code` using utf8mb4))) VIRTUAL,
  `active` tinyint(1) NOT NULL DEFAULT 1,
  `bits` bit(3) DEFAULT b'101',
  `token` varchar(36) DEFAULT (uuid()),
  `note` varchar(100) DEFAULT 'paren(s) & ''quotes'' \\ backslash',
  `key` varchar(10),
  `bio` text,
  `created_at` datetime(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  `updated_at` timestamp NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (`id`),
  CONSTRAINT `chk_accounts_note` CHECK ((`note` <> _utf8mb4'x\'y')),
  CONSTRAINT `chk_accounts_price` CHECK ((`price` >= 0)),
  FULLTEXT KEY `ft_accounts_bio` (`bio`),
  KEY `idx_accounts_lower_note` ((lower(`note`))),
  KEY `idx_accounts_note_prefix` (`note`(10)),
  KEY `idx_accounts_price_desc` (`price` DESC, `quantity`),
  UNIQUE KEY `uq_accounts_region_code` (`region`, `code`)
) ENGINE=InnoDB DEFAULT COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS `ar_internal_metadata` (
  `key` varchar(255) NOT NULL,
  `value` varchar(255),
  `created_at` datetime(6) NOT NULL,
  `updated_at` datetime(6) NOT NULL,
  PRIMARY KEY (`key`)
) ENGINE=InnoDB DEFAULT COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS `audit_logs` (
  `id` bigint NOT NULL AUTO_INCREMENT COMMENT 'Unique together with the day',
  `logged_on` date NOT NULL,
  `account_id` int unsigned NOT NULL COMMENT 'No foreign key: partitioned tables cannot have one',
  `action` varchar(50) NOT NULL COMMENT 'It''s a verb; "create", "delete", ...',
  PRIMARY KEY (`id`, `logged_on`),
  KEY `idx_audit_logs_account` (`account_id`, `logged_on`) COMMENT 'History of one account'
) ENGINE=InnoDB DEFAULT COLLATE=utf8mb4_unicode_ci COMMENT='One row per change, one partition per year'
PARTITION BY RANGE  COLUMNS(logged_on)
(PARTITION p2025 VALUES LESS THAN ('2026-01-01') COMMENT = 'First year' ENGINE = InnoDB,
 PARTITION p2026 VALUES LESS THAN ('2027-01-01') ENGINE = InnoDB,
 PARTITION p_later VALUES LESS THAN (MAXVALUE) ENGINE = InnoDB);

CREATE TABLE IF NOT EXISTS `better_structure_sql_schema_versions` (
  `id` bigint NOT NULL AUTO_INCREMENT,
  `content` longtext NOT NULL,
  `zip_archive` longblob,
  `pg_version` varchar(255) NOT NULL,
  `format_type` varchar(255) NOT NULL,
  `output_mode` varchar(255) NOT NULL,
  `content_size` bigint NOT NULL,
  `line_count` int NOT NULL,
  `file_count` int,
  `created_at` datetime(6) NOT NULL,
  `updated_at` datetime(6) NOT NULL,
  `content_hash` varchar(32) NOT NULL,
  PRIMARY KEY (`id`),
  KEY `index_better_structure_sql_schema_versions_on_content_hash` (`content_hash`),
  KEY `index_better_structure_sql_schema_versions_on_created_at` (`created_at` DESC),
  KEY `index_better_structure_sql_schema_versions_on_output_mode` (`output_mode`)
) ENGINE=InnoDB DEFAULT COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS `categories` (
  `id` bigint NOT NULL AUTO_INCREMENT,
  `name` varchar(255) NOT NULL,
  `description` text,
  `slug` varchar(255) NOT NULL,
  `created_at` datetime(6) NOT NULL,
  `updated_at` datetime(6) NOT NULL,
  PRIMARY KEY (`id`),
  UNIQUE KEY `index_categories_on_slug` (`slug`)
) ENGINE=InnoDB DEFAULT COLLATE=utf8mb4_unicode_ci COMMENT='Product and content categories for organization';

CREATE TABLE IF NOT EXISTS `entries` (
  `id` bigint NOT NULL AUTO_INCREMENT,
  `region` char(2) NOT NULL,
  `code` varchar(20) COLLATE latin1_bin NOT NULL,
  `account_id` int unsigned,
  PRIMARY KEY (`id`),
  KEY `fk_entries_account` (`account_id`),
  KEY `fk_entries_region_code` (`region`, `code`),
  CONSTRAINT `fk_entries_account` FOREIGN KEY (`account_id`) REFERENCES `accounts` (`id`) ON DELETE SET NULL ON UPDATE CASCADE,
  CONSTRAINT `fk_entries_region_code` FOREIGN KEY (`region`, `code`) REFERENCES `accounts` (`region`, `code`) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS `order_items` (
  `id` bigint NOT NULL AUTO_INCREMENT,
  `order_id` bigint,
  `product_id` bigint,
  `quantity` int NOT NULL DEFAULT 1,
  `price` decimal(10,2) NOT NULL,
  `created_at` datetime(6) NOT NULL,
  `updated_at` datetime(6) NOT NULL,
  PRIMARY KEY (`id`),
  KEY `index_order_items_on_order_id` (`order_id`),
  UNIQUE KEY `index_order_items_on_order_id_and_product_id` (`order_id`, `product_id`),
  KEY `index_order_items_on_product_id` (`product_id`),
  CONSTRAINT `fk_rails_e3cb28f071` FOREIGN KEY (`order_id`) REFERENCES `orders` (`id`),
  CONSTRAINT `fk_rails_f1a29ddd47` FOREIGN KEY (`product_id`) REFERENCES `products` (`id`)
) ENGINE=InnoDB DEFAULT COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS `orders` (
  `id` bigint NOT NULL AUTO_INCREMENT,
  `user_id` bigint,
  `total` decimal(10,2) NOT NULL,
  `status` varchar(255) NOT NULL DEFAULT 'pending',
  `created_at` datetime(6) NOT NULL,
  `updated_at` datetime(6) NOT NULL,
  PRIMARY KEY (`id`),
  KEY `index_orders_on_status` (`status`),
  KEY `index_orders_on_user_id` (`user_id`),
  CONSTRAINT `fk_rails_f868b47f6a` FOREIGN KEY (`user_id`) REFERENCES `users` (`id`)
) ENGINE=InnoDB DEFAULT COLLATE=utf8mb4_unicode_ci COMMENT='Customer orders with order items';

CREATE TABLE IF NOT EXISTS `posts` (
  `id` bigint NOT NULL AUTO_INCREMENT,
  `title` varchar(255) NOT NULL,
  `body` text,
  `user_id` bigint,
  `status` varchar(255) DEFAULT 'draft',
  `created_at` datetime(6) NOT NULL,
  `updated_at` datetime(6) NOT NULL,
  PRIMARY KEY (`id`),
  KEY `index_posts_on_status` (`status`),
  KEY `index_posts_on_user_id` (`user_id`),
  CONSTRAINT `fk_rails_5b5ddfd518` FOREIGN KEY (`user_id`) REFERENCES `users` (`id`)
) ENGINE=InnoDB DEFAULT COLLATE=utf8mb4_unicode_ci COMMENT='Blog posts created by users';

CREATE TABLE IF NOT EXISTS `products` (
  `id` bigint NOT NULL AUTO_INCREMENT,
  `name` varchar(255) NOT NULL,
  `description` text,
  `price` decimal(10,2) NOT NULL,
  `stock_quantity` int NOT NULL DEFAULT 0,
  `category_id` bigint,
  `metadata` json,
  `tags` json,
  `created_at` datetime(6) NOT NULL,
  `updated_at` datetime(6) NOT NULL,
  PRIMARY KEY (`id`),
  KEY `index_products_on_category_id` (`category_id`),
  KEY `index_products_on_name` (`name`),
  KEY `index_products_on_price` (`price`),
  CONSTRAINT `fk_rails_fb915499a4` FOREIGN KEY (`category_id`) REFERENCES `categories` (`id`)
) ENGINE=InnoDB DEFAULT COLLATE=utf8mb4_unicode_ci COMMENT='Product catalog with pricing and inventory';

CREATE TABLE IF NOT EXISTS `schema_migrations` (
  `version` varchar(255) NOT NULL,
  PRIMARY KEY (`version`)
) ENGINE=InnoDB DEFAULT COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS `users` (
  `id` bigint NOT NULL AUTO_INCREMENT,
  `email` varchar(255) NOT NULL,
  `encrypted_password` varchar(255),
  `uuid` varchar(36),
  `created_at` datetime(6) NOT NULL,
  `updated_at` datetime(6) NOT NULL,
  PRIMARY KEY (`id`),
  UNIQUE KEY `index_users_on_email` (`email`),
  KEY `index_users_on_uuid` (`uuid`)
) ENGINE=InnoDB DEFAULT COLLATE=utf8mb4_unicode_ci COMMENT='User accounts and authentication data';
