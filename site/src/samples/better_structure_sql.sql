SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SET check_function_bodies = false;

SET search_path TO "$user", public;

SET default_tablespace = '';

SET default_table_access_method = heap;

-- Tables

CREATE TABLE IF NOT EXISTS "accounts" (
  "id" bigserial,
  "email" varchar NOT NULL,
  "created_at" timestamp(6) NOT NULL,
  "updated_at" timestamp(6) NOT NULL,
  PRIMARY KEY ("id")
);

CREATE TABLE IF NOT EXISTS "invoices" (
  "id" bigserial,
  "account_id" bigint NOT NULL,
  "status" varchar NOT NULL DEFAULT 'draft'::character varying,
  "total" numeric(12,2),
  "created_at" timestamp(6) NOT NULL,
  "updated_at" timestamp(6) NOT NULL,
  PRIMARY KEY ("id")
);

-- Indexes
CREATE UNIQUE INDEX index_accounts_on_email ON public.accounts USING btree (email);
CREATE INDEX index_invoices_on_account_id ON public.invoices USING btree (account_id);

-- Foreign Keys
ALTER TABLE "invoices" ADD CONSTRAINT "fk_rails_afb4b1e584" FOREIGN KEY (account_id) REFERENCES accounts(id);
