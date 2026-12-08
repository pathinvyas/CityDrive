-- Run this ONCE as a MariaDB admin (root) to create the local database and user.
--   mysql -u root -p < setup_local.sql
CREATE DATABASE IF NOT EXISTS citydrive CHARACTER SET utf8mb4 COLLATE utf8mb4_general_ci;
CREATE USER IF NOT EXISTS 'citydrive'@'localhost' IDENTIFIED BY 'citydrive';
GRANT ALL PRIVILEGES ON citydrive.* TO 'citydrive'@'localhost';
FLUSH PRIVILEGES;
