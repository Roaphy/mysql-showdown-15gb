-- db-stress-suite: remove everything the suite created.
-- mysql -u root < sql/03-reset.sql
DROP DATABASE IF EXISTS stressdb;
