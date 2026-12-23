SET @saved_time_zone = @@time_zone, time_zone = 'SYSTEM';
CREATE EVENT `purge_audit_logs_nightly` ON SCHEDULE EVERY 1 DAY STARTS '2025-04-01 03:00:00' ON COMPLETION PRESERVE ENABLE COMMENT 'Keeps two years' DO CALL purge_audit_logs(730);
SET time_zone = @saved_time_zone;
