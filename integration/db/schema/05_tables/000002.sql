CREATE TABLE IF NOT EXISTS "large_table_024" (
  "id" bigint NOT NULL DEFAULT nextval('large_table_024_id_seq'::regclass),
  "name" varchar NOT NULL,
  "description" text,
  "status" integer DEFAULT 0,
  "price" numeric(10,2),
  "active" boolean DEFAULT true,
  "metadata" jsonb DEFAULT '{}'::jsonb,
  "ip_address" inet,
  "external_id" uuid,
  "created_at" timestamp(6) NOT NULL,
  "updated_at" timestamp(6) NOT NULL,
  "related_id" bigint,
  PRIMARY KEY ("id"),
  CONSTRAINT "chk_large_table_024_status" CHECK (((status >= 0) AND (status <= 10)))
);

ALTER SEQUENCE "large_table_024_id_seq" OWNED BY "large_table_024"."id";

CREATE TABLE IF NOT EXISTS "large_table_025" (
  "id" bigint NOT NULL DEFAULT nextval('large_table_025_id_seq'::regclass),
  "name" varchar NOT NULL,
  "description" text,
  "status" integer DEFAULT 0,
  "price" numeric(10,2),
  "active" boolean DEFAULT true,
  "metadata" jsonb DEFAULT '{}'::jsonb,
  "ip_address" inet,
  "external_id" uuid,
  "created_at" timestamp(6) NOT NULL,
  "updated_at" timestamp(6) NOT NULL,
  PRIMARY KEY ("id"),
  CONSTRAINT "chk_large_table_025_status" CHECK (((status >= 0) AND (status <= 10)))
);

ALTER SEQUENCE "large_table_025_id_seq" OWNED BY "large_table_025"."id";

CREATE TABLE IF NOT EXISTS "large_table_026" (
  "id" bigint NOT NULL DEFAULT nextval('large_table_026_id_seq'::regclass),
  "name" varchar NOT NULL,
  "description" text,
  "status" integer DEFAULT 0,
  "price" numeric(10,2),
  "active" boolean DEFAULT true,
  "metadata" jsonb DEFAULT '{}'::jsonb,
  "ip_address" inet,
  "external_id" uuid,
  "created_at" timestamp(6) NOT NULL,
  "updated_at" timestamp(6) NOT NULL,
  "related_id" bigint,
  PRIMARY KEY ("id"),
  CONSTRAINT "chk_large_table_026_status" CHECK (((status >= 0) AND (status <= 10)))
);

ALTER SEQUENCE "large_table_026_id_seq" OWNED BY "large_table_026"."id";

CREATE TABLE IF NOT EXISTS "large_table_027" (
  "id" bigint NOT NULL DEFAULT nextval('large_table_027_id_seq'::regclass),
  "name" varchar NOT NULL,
  "description" text,
  "status" integer DEFAULT 0,
  "price" numeric(10,2),
  "active" boolean DEFAULT true,
  "metadata" jsonb DEFAULT '{}'::jsonb,
  "ip_address" inet,
  "external_id" uuid,
  "created_at" timestamp(6) NOT NULL,
  "updated_at" timestamp(6) NOT NULL,
  PRIMARY KEY ("id"),
  CONSTRAINT "chk_large_table_027_status" CHECK (((status >= 0) AND (status <= 10)))
);

ALTER SEQUENCE "large_table_027_id_seq" OWNED BY "large_table_027"."id";

CREATE TABLE IF NOT EXISTS "large_table_028" (
  "id" bigint NOT NULL DEFAULT nextval('large_table_028_id_seq'::regclass),
  "name" varchar NOT NULL,
  "description" text,
  "status" integer DEFAULT 0,
  "price" numeric(10,2),
  "active" boolean DEFAULT true,
  "metadata" jsonb DEFAULT '{}'::jsonb,
  "ip_address" inet,
  "external_id" uuid,
  "created_at" timestamp(6) NOT NULL,
  "updated_at" timestamp(6) NOT NULL,
  "related_id" bigint,
  PRIMARY KEY ("id"),
  CONSTRAINT "chk_large_table_028_status" CHECK (((status >= 0) AND (status <= 10)))
);

ALTER SEQUENCE "large_table_028_id_seq" OWNED BY "large_table_028"."id";

CREATE TABLE IF NOT EXISTS "large_table_029" (
  "id" bigint NOT NULL DEFAULT nextval('large_table_029_id_seq'::regclass),
  "name" varchar NOT NULL,
  "description" text,
  "status" integer DEFAULT 0,
  "price" numeric(10,2),
  "active" boolean DEFAULT true,
  "metadata" jsonb DEFAULT '{}'::jsonb,
  "ip_address" inet,
  "external_id" uuid,
  "created_at" timestamp(6) NOT NULL,
  "updated_at" timestamp(6) NOT NULL,
  PRIMARY KEY ("id"),
  CONSTRAINT "chk_large_table_029_status" CHECK (((status >= 0) AND (status <= 10)))
);

ALTER SEQUENCE "large_table_029_id_seq" OWNED BY "large_table_029"."id";

CREATE TABLE IF NOT EXISTS "large_table_030" (
  "id" bigint NOT NULL DEFAULT nextval('large_table_030_id_seq'::regclass),
  "name" varchar NOT NULL,
  "description" text,
  "status" integer DEFAULT 0,
  "price" numeric(10,2),
  "active" boolean DEFAULT true,
  "metadata" jsonb DEFAULT '{}'::jsonb,
  "ip_address" inet,
  "external_id" uuid,
  "created_at" timestamp(6) NOT NULL,
  "updated_at" timestamp(6) NOT NULL,
  "related_id" bigint,
  PRIMARY KEY ("id"),
  CONSTRAINT "chk_large_table_030_status" CHECK (((status >= 0) AND (status <= 10)))
);

ALTER SEQUENCE "large_table_030_id_seq" OWNED BY "large_table_030"."id";

CREATE TABLE IF NOT EXISTS "large_table_031" (
  "id" bigint NOT NULL DEFAULT nextval('large_table_031_id_seq'::regclass),
  "name" varchar NOT NULL,
  "description" text,
  "status" integer DEFAULT 0,
  "price" numeric(10,2),
  "active" boolean DEFAULT true,
  "metadata" jsonb DEFAULT '{}'::jsonb,
  "ip_address" inet,
  "external_id" uuid,
  "created_at" timestamp(6) NOT NULL,
  "updated_at" timestamp(6) NOT NULL,
  PRIMARY KEY ("id"),
  CONSTRAINT "chk_large_table_031_status" CHECK (((status >= 0) AND (status <= 10)))
);

ALTER SEQUENCE "large_table_031_id_seq" OWNED BY "large_table_031"."id";

CREATE TABLE IF NOT EXISTS "large_table_032" (
  "id" bigint NOT NULL DEFAULT nextval('large_table_032_id_seq'::regclass),
  "name" varchar NOT NULL,
  "description" text,
  "status" integer DEFAULT 0,
  "price" numeric(10,2),
  "active" boolean DEFAULT true,
  "metadata" jsonb DEFAULT '{}'::jsonb,
  "ip_address" inet,
  "external_id" uuid,
  "created_at" timestamp(6) NOT NULL,
  "updated_at" timestamp(6) NOT NULL,
  "related_id" bigint,
  PRIMARY KEY ("id"),
  CONSTRAINT "chk_large_table_032_status" CHECK (((status >= 0) AND (status <= 10)))
);

ALTER SEQUENCE "large_table_032_id_seq" OWNED BY "large_table_032"."id";

CREATE TABLE IF NOT EXISTS "large_table_033" (
  "id" bigint NOT NULL DEFAULT nextval('large_table_033_id_seq'::regclass),
  "name" varchar NOT NULL,
  "description" text,
  "status" integer DEFAULT 0,
  "price" numeric(10,2),
  "active" boolean DEFAULT true,
  "metadata" jsonb DEFAULT '{}'::jsonb,
  "ip_address" inet,
  "external_id" uuid,
  "created_at" timestamp(6) NOT NULL,
  "updated_at" timestamp(6) NOT NULL,
  PRIMARY KEY ("id"),
  CONSTRAINT "chk_large_table_033_status" CHECK (((status >= 0) AND (status <= 10)))
);

ALTER SEQUENCE "large_table_033_id_seq" OWNED BY "large_table_033"."id";

CREATE TABLE IF NOT EXISTS "large_table_034" (
  "id" bigint NOT NULL DEFAULT nextval('large_table_034_id_seq'::regclass),
  "name" varchar NOT NULL,
  "description" text,
  "status" integer DEFAULT 0,
  "price" numeric(10,2),
  "active" boolean DEFAULT true,
  "metadata" jsonb DEFAULT '{}'::jsonb,
  "ip_address" inet,
  "external_id" uuid,
  "created_at" timestamp(6) NOT NULL,
  "updated_at" timestamp(6) NOT NULL,
  "related_id" bigint,
  PRIMARY KEY ("id"),
  CONSTRAINT "chk_large_table_034_status" CHECK (((status >= 0) AND (status <= 10)))
);

ALTER SEQUENCE "large_table_034_id_seq" OWNED BY "large_table_034"."id";

CREATE TABLE IF NOT EXISTS "large_table_035" (
  "id" bigint NOT NULL DEFAULT nextval('large_table_035_id_seq'::regclass),
  "name" varchar NOT NULL,
  "description" text,
  "status" integer DEFAULT 0,
  "price" numeric(10,2),
  "active" boolean DEFAULT true,
  "metadata" jsonb DEFAULT '{}'::jsonb,
  "ip_address" inet,
  "external_id" uuid,
  "created_at" timestamp(6) NOT NULL,
  "updated_at" timestamp(6) NOT NULL,
  PRIMARY KEY ("id"),
  CONSTRAINT "chk_large_table_035_status" CHECK (((status >= 0) AND (status <= 10)))
);

ALTER SEQUENCE "large_table_035_id_seq" OWNED BY "large_table_035"."id";

CREATE TABLE IF NOT EXISTS "large_table_036" (
  "id" bigint NOT NULL DEFAULT nextval('large_table_036_id_seq'::regclass),
  "name" varchar NOT NULL,
  "description" text,
  "status" integer DEFAULT 0,
  "price" numeric(10,2),
  "active" boolean DEFAULT true,
  "metadata" jsonb DEFAULT '{}'::jsonb,
  "ip_address" inet,
  "external_id" uuid,
  "created_at" timestamp(6) NOT NULL,
  "updated_at" timestamp(6) NOT NULL,
  "related_id" bigint,
  PRIMARY KEY ("id"),
  CONSTRAINT "chk_large_table_036_status" CHECK (((status >= 0) AND (status <= 10)))
);

ALTER SEQUENCE "large_table_036_id_seq" OWNED BY "large_table_036"."id";

CREATE TABLE IF NOT EXISTS "large_table_037" (
  "id" bigint NOT NULL DEFAULT nextval('large_table_037_id_seq'::regclass),
  "name" varchar NOT NULL,
  "description" text,
  "status" integer DEFAULT 0,
  "price" numeric(10,2),
  "active" boolean DEFAULT true,
  "metadata" jsonb DEFAULT '{}'::jsonb,
  "ip_address" inet,
  "external_id" uuid,
  "created_at" timestamp(6) NOT NULL,
  "updated_at" timestamp(6) NOT NULL,
  PRIMARY KEY ("id"),
  CONSTRAINT "chk_large_table_037_status" CHECK (((status >= 0) AND (status <= 10)))
);

ALTER SEQUENCE "large_table_037_id_seq" OWNED BY "large_table_037"."id";

CREATE TABLE IF NOT EXISTS "large_table_038" (
  "id" bigint NOT NULL DEFAULT nextval('large_table_038_id_seq'::regclass),
  "name" varchar NOT NULL,
  "description" text,
  "status" integer DEFAULT 0,
  "price" numeric(10,2),
  "active" boolean DEFAULT true,
  "metadata" jsonb DEFAULT '{}'::jsonb,
  "ip_address" inet,
  "external_id" uuid,
  "created_at" timestamp(6) NOT NULL,
  "updated_at" timestamp(6) NOT NULL,
  "related_id" bigint,
  PRIMARY KEY ("id"),
  CONSTRAINT "chk_large_table_038_status" CHECK (((status >= 0) AND (status <= 10)))
);

ALTER SEQUENCE "large_table_038_id_seq" OWNED BY "large_table_038"."id";

CREATE TABLE IF NOT EXISTS "large_table_039" (
  "id" bigint NOT NULL DEFAULT nextval('large_table_039_id_seq'::regclass),
  "name" varchar NOT NULL,
  "description" text,
  "status" integer DEFAULT 0,
  "price" numeric(10,2),
  "active" boolean DEFAULT true,
  "metadata" jsonb DEFAULT '{}'::jsonb,
  "ip_address" inet,
  "external_id" uuid,
  "created_at" timestamp(6) NOT NULL,
  "updated_at" timestamp(6) NOT NULL,
  PRIMARY KEY ("id"),
  CONSTRAINT "chk_large_table_039_status" CHECK (((status >= 0) AND (status <= 10)))
);

ALTER SEQUENCE "large_table_039_id_seq" OWNED BY "large_table_039"."id";

CREATE TABLE IF NOT EXISTS "large_table_040" (
  "id" bigint NOT NULL DEFAULT nextval('large_table_040_id_seq'::regclass),
  "name" varchar NOT NULL,
  "description" text,
  "status" integer DEFAULT 0,
  "price" numeric(10,2),
  "active" boolean DEFAULT true,
  "metadata" jsonb DEFAULT '{}'::jsonb,
  "ip_address" inet,
  "external_id" uuid,
  "created_at" timestamp(6) NOT NULL,
  "updated_at" timestamp(6) NOT NULL,
  "related_id" bigint,
  PRIMARY KEY ("id"),
  CONSTRAINT "chk_large_table_040_status" CHECK (((status >= 0) AND (status <= 10)))
);

ALTER SEQUENCE "large_table_040_id_seq" OWNED BY "large_table_040"."id";

CREATE TABLE IF NOT EXISTS "large_table_041" (
  "id" bigint NOT NULL DEFAULT nextval('large_table_041_id_seq'::regclass),
  "name" varchar NOT NULL,
  "description" text,
  "status" integer DEFAULT 0,
  "price" numeric(10,2),
  "active" boolean DEFAULT true,
  "metadata" jsonb DEFAULT '{}'::jsonb,
  "ip_address" inet,
  "external_id" uuid,
  "created_at" timestamp(6) NOT NULL,
  "updated_at" timestamp(6) NOT NULL,
  PRIMARY KEY ("id"),
  CONSTRAINT "chk_large_table_041_status" CHECK (((status >= 0) AND (status <= 10)))
);

ALTER SEQUENCE "large_table_041_id_seq" OWNED BY "large_table_041"."id";

CREATE TABLE IF NOT EXISTS "large_table_042" (
  "id" bigint NOT NULL DEFAULT nextval('large_table_042_id_seq'::regclass),
  "name" varchar NOT NULL,
  "description" text,
  "status" integer DEFAULT 0,
  "price" numeric(10,2),
  "active" boolean DEFAULT true,
  "metadata" jsonb DEFAULT '{}'::jsonb,
  "ip_address" inet,
  "external_id" uuid,
  "created_at" timestamp(6) NOT NULL,
  "updated_at" timestamp(6) NOT NULL,
  "related_id" bigint,
  PRIMARY KEY ("id"),
  CONSTRAINT "chk_large_table_042_status" CHECK (((status >= 0) AND (status <= 10)))
);

ALTER SEQUENCE "large_table_042_id_seq" OWNED BY "large_table_042"."id";

CREATE TABLE IF NOT EXISTS "large_table_043" (
  "id" bigint NOT NULL DEFAULT nextval('large_table_043_id_seq'::regclass),
  "name" varchar NOT NULL,
  "description" text,
  "status" integer DEFAULT 0,
  "price" numeric(10,2),
  "active" boolean DEFAULT true,
  "metadata" jsonb DEFAULT '{}'::jsonb,
  "ip_address" inet,
  "external_id" uuid,
  "created_at" timestamp(6) NOT NULL,
  "updated_at" timestamp(6) NOT NULL,
  PRIMARY KEY ("id"),
  CONSTRAINT "chk_large_table_043_status" CHECK (((status >= 0) AND (status <= 10)))
);

ALTER SEQUENCE "large_table_043_id_seq" OWNED BY "large_table_043"."id";

CREATE TABLE IF NOT EXISTS "large_table_044" (
  "id" bigint NOT NULL DEFAULT nextval('large_table_044_id_seq'::regclass),
  "name" varchar NOT NULL,
  "description" text,
  "status" integer DEFAULT 0,
  "price" numeric(10,2),
  "active" boolean DEFAULT true,
  "metadata" jsonb DEFAULT '{}'::jsonb,
  "ip_address" inet,
  "external_id" uuid,
  "created_at" timestamp(6) NOT NULL,
  "updated_at" timestamp(6) NOT NULL,
  "related_id" bigint,
  PRIMARY KEY ("id"),
  CONSTRAINT "chk_large_table_044_status" CHECK (((status >= 0) AND (status <= 10)))
);

ALTER SEQUENCE "large_table_044_id_seq" OWNED BY "large_table_044"."id";

CREATE TABLE IF NOT EXISTS "large_table_045" (
  "id" bigint NOT NULL DEFAULT nextval('large_table_045_id_seq'::regclass),
  "name" varchar NOT NULL,
  "description" text,
  "status" integer DEFAULT 0,
  "price" numeric(10,2),
  "active" boolean DEFAULT true,
  "metadata" jsonb DEFAULT '{}'::jsonb,
  "ip_address" inet,
  "external_id" uuid,
  "created_at" timestamp(6) NOT NULL,
  "updated_at" timestamp(6) NOT NULL,
  PRIMARY KEY ("id"),
  CONSTRAINT "chk_large_table_045_status" CHECK (((status >= 0) AND (status <= 10)))
);

ALTER SEQUENCE "large_table_045_id_seq" OWNED BY "large_table_045"."id";

CREATE TABLE IF NOT EXISTS "large_table_046" (
  "id" bigint NOT NULL DEFAULT nextval('large_table_046_id_seq'::regclass),
  "name" varchar NOT NULL,
  "description" text,
  "status" integer DEFAULT 0,
  "price" numeric(10,2),
  "active" boolean DEFAULT true,
  "metadata" jsonb DEFAULT '{}'::jsonb,
  "ip_address" inet,
  "external_id" uuid,
  "created_at" timestamp(6) NOT NULL,
  "updated_at" timestamp(6) NOT NULL,
  "related_id" bigint,
  PRIMARY KEY ("id"),
  CONSTRAINT "chk_large_table_046_status" CHECK (((status >= 0) AND (status <= 10)))
);

ALTER SEQUENCE "large_table_046_id_seq" OWNED BY "large_table_046"."id";

CREATE TABLE IF NOT EXISTS "large_table_047" (
  "id" bigint NOT NULL DEFAULT nextval('large_table_047_id_seq'::regclass),
  "name" varchar NOT NULL,
  "description" text,
  "status" integer DEFAULT 0,
  "price" numeric(10,2),
  "active" boolean DEFAULT true,
  "metadata" jsonb DEFAULT '{}'::jsonb,
  "ip_address" inet,
  "external_id" uuid,
  "created_at" timestamp(6) NOT NULL,
  "updated_at" timestamp(6) NOT NULL,
  PRIMARY KEY ("id"),
  CONSTRAINT "chk_large_table_047_status" CHECK (((status >= 0) AND (status <= 10)))
);

ALTER SEQUENCE "large_table_047_id_seq" OWNED BY "large_table_047"."id";

CREATE TABLE IF NOT EXISTS "large_table_048" (
  "id" bigint NOT NULL DEFAULT nextval('large_table_048_id_seq'::regclass),
  "name" varchar NOT NULL,
  "description" text,
  "status" integer DEFAULT 0,
  "price" numeric(10,2),
  "active" boolean DEFAULT true,
  "metadata" jsonb DEFAULT '{}'::jsonb,
  "ip_address" inet,
  "external_id" uuid,
  "created_at" timestamp(6) NOT NULL,
  "updated_at" timestamp(6) NOT NULL,
  "related_id" bigint,
  PRIMARY KEY ("id"),
  CONSTRAINT "chk_large_table_048_status" CHECK (((status >= 0) AND (status <= 10)))
);

ALTER SEQUENCE "large_table_048_id_seq" OWNED BY "large_table_048"."id";

CREATE TABLE IF NOT EXISTS "large_table_049" (
  "id" bigint NOT NULL DEFAULT nextval('large_table_049_id_seq'::regclass),
  "name" varchar NOT NULL,
  "description" text,
  "status" integer DEFAULT 0,
  "price" numeric(10,2),
  "active" boolean DEFAULT true,
  "metadata" jsonb DEFAULT '{}'::jsonb,
  "ip_address" inet,
  "external_id" uuid,
  "created_at" timestamp(6) NOT NULL,
  "updated_at" timestamp(6) NOT NULL,
  PRIMARY KEY ("id"),
  CONSTRAINT "chk_large_table_049_status" CHECK (((status >= 0) AND (status <= 10)))
);

ALTER SEQUENCE "large_table_049_id_seq" OWNED BY "large_table_049"."id";

CREATE TABLE IF NOT EXISTS "order_items" (
  "id" bigint NOT NULL DEFAULT nextval('order_items_id_seq'::regclass),
  "order_id" bigint NOT NULL,
  "product_id" bigint NOT NULL,
  "quantity" positive_integer NOT NULL,
  "unit_price" numeric(10,2) NOT NULL,
  "discount_amount" numeric(10,2) DEFAULT 0.0,
  "subtotal" numeric(10,2) NOT NULL,
  "product_snapshot" jsonb DEFAULT '{}'::jsonb,
  "created_at" timestamp(6) NOT NULL,
  "updated_at" timestamp(6) NOT NULL,
  PRIMARY KEY ("id"),
  CONSTRAINT "check_item_amounts_positive" CHECK (((unit_price > (0)::numeric) AND (discount_amount >= (0)::numeric) AND (subtotal >= (0)::numeric)))
);

ALTER SEQUENCE "order_items_id_seq" OWNED BY "order_items"."id";

CREATE TABLE IF NOT EXISTS "orders" (
  "id" bigint NOT NULL DEFAULT nextval('orders_id_seq'::regclass),
  "user_id" bigint NOT NULL,
  "order_number" varchar NOT NULL,
  "status" post_status NOT NULL DEFAULT 'draft'::post_status,
  "subtotal" numeric(10,2) NOT NULL DEFAULT 0.0,
  "tax_amount" numeric(10,2) NOT NULL DEFAULT 0.0,
  "shipping_cost" numeric(10,2) NOT NULL DEFAULT 0.0,
  "total_amount" numeric(10,2) NOT NULL DEFAULT 0.0,
  "shipping_address" jsonb DEFAULT '{}'::jsonb,
  "billing_address" jsonb DEFAULT '{}'::jsonb,
  "notes" text,
  "confirmed_at" timestamp,
  "shipped_at" timestamp,
  "delivered_at" timestamp,
  "created_at" timestamp(6) NOT NULL,
  "updated_at" timestamp(6) NOT NULL,
  PRIMARY KEY ("id"),
  CONSTRAINT "check_order_amounts_positive" CHECK (((subtotal >= (0)::numeric) AND (tax_amount >= (0)::numeric) AND (shipping_cost >= (0)::numeric) AND (total_amount >= (0)::numeric)))
);

ALTER SEQUENCE "orders_id_seq" OWNED BY "orders"."id";
