CREATE TABLE IF NOT EXISTS "posts" (
  "id" bigint NOT NULL DEFAULT nextval('posts_id_seq'::regclass),
  "user_id" bigint NOT NULL,
  "title" varchar NOT NULL,
  "body" text,
  "published_at" timestamp(6),
  "created_at" timestamp(6) NOT NULL,
  "updated_at" timestamp(6) NOT NULL,
  PRIMARY KEY ("id")
);

ALTER SEQUENCE "posts_id_seq" OWNED BY "posts"."id";

CREATE TABLE IF NOT EXISTS "product_price_history" (
  "id" bigint NOT NULL DEFAULT nextval('product_price_history_id_seq'::regclass),
  "product_id" bigint NOT NULL,
  "old_price" numeric(10,2),
  "new_price" numeric(10,2) NOT NULL,
  "changed_at" timestamp NOT NULL,
  PRIMARY KEY ("id")
);

ALTER SEQUENCE "product_price_history_id_seq" OWNED BY "product_price_history"."id";

CREATE TABLE IF NOT EXISTS "products" (
  "id" bigint NOT NULL DEFAULT nextval('products_id_seq'::regclass),
  "category_id" bigint NOT NULL,
  "name" varchar NOT NULL,
  "sku" varchar NOT NULL,
  "description" text,
  "price" numeric(10,2) NOT NULL,
  "discount_percentage" numeric(5,2),
  "stock_quantity" integer NOT NULL DEFAULT 0,
  "metadata" jsonb DEFAULT '{}'::jsonb,
  "specifications" jsonb DEFAULT '{}'::jsonb,
  "tags" varchar[] DEFAULT '{}'::character varying[],
  "is_active" boolean DEFAULT true,
  "is_featured" boolean DEFAULT false,
  "created_at" timestamp(6) NOT NULL,
  "updated_at" timestamp(6) NOT NULL,
  PRIMARY KEY ("id"),
  CONSTRAINT "check_discount_range" CHECK (((discount_percentage >= (0)::numeric) AND (discount_percentage <= (100)::numeric))),
  CONSTRAINT "check_price_positive" CHECK ((price > (0)::numeric)),
  CONSTRAINT "check_stock_non_negative" CHECK ((stock_quantity >= 0))
);

ALTER SEQUENCE "products_id_seq" OWNED BY "products"."id";

CREATE TABLE IF NOT EXISTS "schema_migrations" (
  "version" varchar NOT NULL,
  PRIMARY KEY ("version")
);

CREATE TABLE IF NOT EXISTS "sessions" (
  "id" uuid NOT NULL DEFAULT uuid_generate_v4(),
  "user_id" bigint NOT NULL,
  "token" varchar NOT NULL,
  "ip_address" inet,
  "user_agent" varchar,
  "expires_at" timestamp NOT NULL,
  "last_accessed_at" timestamp,
  "created_at" timestamp(6) NOT NULL,
  "updated_at" timestamp(6) NOT NULL,
  PRIMARY KEY ("id")
);

CREATE TABLE IF NOT EXISTS "users" (
  "id" bigint NOT NULL DEFAULT nextval('users_id_seq'::regclass),
  "email" varchar NOT NULL,
  "encrypted_password" varchar,
  "uuid" uuid DEFAULT uuid_generate_v4(),
  "created_at" timestamp(6) NOT NULL,
  "updated_at" timestamp(6) NOT NULL,
  PRIMARY KEY ("id")
);

ALTER SEQUENCE "users_id_seq" OWNED BY "users"."id";
