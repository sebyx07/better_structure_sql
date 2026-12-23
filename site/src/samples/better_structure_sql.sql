SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SET check_function_bodies = false;

SET search_path TO "$user", public;

-- Sequences
CREATE SEQUENCE IF NOT EXISTS "accounts_id_seq"
  START WITH 1
  MINVALUE 1
  MAXVALUE 9223372036854775807;
CREATE SEQUENCE IF NOT EXISTS "invoices_id_seq"
  START WITH 1
  MINVALUE 1
  MAXVALUE 9223372036854775807;

SET default_tablespace = '';

SET default_table_access_method = heap;

-- Tables

CREATE TABLE IF NOT EXISTS "accounts" (
  "id" bigint NOT NULL DEFAULT nextval('accounts_id_seq'::regclass),
  "email" varchar NOT NULL,
  "created_at" timestamp(6) NOT NULL,
  "updated_at" timestamp(6) NOT NULL,
  PRIMARY KEY ("id")
);

ALTER SEQUENCE "accounts_id_seq" OWNED BY "accounts"."id";

CREATE TABLE IF NOT EXISTS "invoices" (
  "id" bigint NOT NULL DEFAULT nextval('invoices_id_seq'::regclass),
  "account_id" bigint NOT NULL,
  "status" varchar NOT NULL DEFAULT 'draft'::character varying,
  "total" numeric(12,2),
  "created_at" timestamp(6) NOT NULL,
  "updated_at" timestamp(6) NOT NULL,
  PRIMARY KEY ("id")
);

ALTER SEQUENCE "invoices_id_seq" OWNED BY "invoices"."id";

-- Indexes
CREATE UNIQUE INDEX index_accounts_on_email ON public.accounts USING btree (email);
CREATE INDEX index_invoices_on_account_id ON public.invoices USING btree (account_id);

-- Foreign Keys
ALTER TABLE "invoices" ADD CONSTRAINT "fk_rails_afb4b1e584" FOREIGN KEY (account_id) REFERENCES accounts(id);
