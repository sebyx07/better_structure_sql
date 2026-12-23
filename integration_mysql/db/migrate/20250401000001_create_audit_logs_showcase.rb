# frozen_string_literal: true

# A partitioned table, a scheduled event, and a comment on every kind of object that can have one
class CreateAuditLogsShowcase < ActiveRecord::Migration[8.1]
  def up
    execute <<~SQL
      CREATE TABLE audit_logs (
        id bigint NOT NULL AUTO_INCREMENT COMMENT 'Unique together with the day',
        logged_on date NOT NULL,
        account_id int unsigned NOT NULL COMMENT 'No foreign key: partitioned tables cannot have one',
        action varchar(50) NOT NULL COMMENT 'It''s a verb; "create", "delete", ...',
        PRIMARY KEY (id, logged_on),
        KEY idx_audit_logs_account (account_id, logged_on) COMMENT 'History of one account'
      ) COMMENT = 'One row per change, one partition per year'
      PARTITION BY RANGE COLUMNS (logged_on) (
        PARTITION p2025 VALUES LESS THAN ('2026-01-01') COMMENT = 'First year',
        PARTITION p2026 VALUES LESS THAN ('2027-01-01'),
        PARTITION p_later VALUES LESS THAN (MAXVALUE)
      )
    SQL
    execute <<~SQL
      CREATE PROCEDURE purge_audit_logs(IN days int) COMMENT 'Called every night by an event'
      BEGIN
        DELETE FROM audit_logs WHERE logged_on < CURRENT_DATE - INTERVAL days DAY;
      END
    SQL
    execute <<~SQL
      CREATE EVENT purge_audit_logs_nightly
        ON SCHEDULE EVERY 1 DAY STARTS '2025-04-01 03:00:00'
        ON COMPLETION PRESERVE
        COMMENT 'Keeps two years'
        DO CALL purge_audit_logs(730)
    SQL
  end

  def down
    execute 'DROP EVENT purge_audit_logs_nightly'
    execute 'DROP PROCEDURE purge_audit_logs'
    drop_table :audit_logs
  end
end
