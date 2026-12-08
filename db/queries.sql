-- =====================================================================
--  CityDrive: all queries in one file.  Run after schema.sql and seed.sql:
--      mariadb pvyasdb < queries.sql
--  PART 1: twelve demonstration queries (spatial, window, recursive CTE, SKIP LOCKED).
--  PART 2: views, HAVING, multi-joins, subqueries, functions, ALTER,
--          INSERT/UPDATE/DELETE (rolled back), index, trigger, stored procedure.
--  The data-changing statements in Part 2 run inside a transaction that ends
--  with ROLLBACK, so the seeded data is left unchanged.
-- =====================================================================

-- ################  PART 1: TWELVE DEMONSTRATION QUERIES  ################
-- ============================================================
--  CityDrive — queries.sql
--  12 demo queries for the live presentation.
--  Run any of these in MySQL/MariaDB client, or click them in the
--  web dashboard (they are the exact same SQL the app runs).
--      mysql -u citydrive -p citydrive < queries.sql
--  Each query showcases a different database concept (noted in the header).
-- ============================================================
USE citydrive;

-- 1) Fleet status breakdown                          [GROUP BY + aggregate]
SELECT status, COUNT(*) AS cars, ROUND(AVG(battery_pct),1) AS avg_battery
FROM cars
GROUP BY status
ORDER BY cars DESC;

-- 2) Nearest free cars to the Four Corners           [SPATIAL: ST_Distance_Sphere]
SELECT c.car_id, m.model_name, ROUND(c.battery_pct) AS battery_pct,
       ROUND(ST_Distance_Sphere(c.location, POINT(-80.9740, 46.4480))) AS metres_away
FROM cars c
JOIN car_models m ON m.model_id = c.model_id
WHERE c.status = 'free'
ORDER BY metres_away
LIMIT 8;

-- 3) Rides per zone                                  [SPATIAL point-in-zone + GROUP BY]
--    Each pickup point is assigned to the zone whose centroid is closest.
SELECT z.name AS zone, COUNT(*) AS rides
FROM rides r
JOIN zones z ON z.zone_id = (
    SELECT z2.zone_id FROM zones z2
    ORDER BY ST_Distance_Sphere(ST_Centroid(z2.boundary), r.pickup) LIMIT 1)
GROUP BY z.name
ORDER BY rides DESC
LIMIT 8;

-- 4) Incidents by severity, per zone                 [JOIN chain + conditional aggregate]
SELECT z.name AS zone,
       SUM(i.severity = 'high')   AS high,
       SUM(i.severity = 'medium') AS medium,
       SUM(i.severity = 'low')    AS low,
       COUNT(*)                   AS total
FROM incidents i
JOIN detections d ON d.detection_id = i.detection_id
JOIN zones z ON z.zone_id = (
    SELECT z2.zone_id FROM zones z2
    ORDER BY ST_Distance_Sphere(ST_Centroid(z2.boundary), d.location) LIMIT 1)
GROUP BY z.name
ORDER BY total DESC
LIMIT 8;

-- 5) Daily revenue                                   [DATE bucket + signed SUM]
SELECT DATE(paid_ts) AS day,
       COUNT(*)      AS payments,
       ROUND(SUM(IF(kind = 'charge', amount, -amount)), 2) AS net_revenue
FROM payments
WHERE status = 'succeeded'
GROUP BY DATE(paid_ts)
ORDER BY day DESC
LIMIT 10;

-- 6) Top riders by spend                             [multi-table JOIN + GROUP BY]
SELECT r.rider_id, r.name,
       COUNT(DISTINCT rd.ride_id)  AS rides,
       ROUND(SUM(p.amount), 2)     AS total_spent
FROM riders r
JOIN rides rd   ON rd.rider_id = r.rider_id
JOIN payments p ON p.ride_id = rd.ride_id AND p.kind = 'charge' AND p.status = 'succeeded'
GROUP BY r.rider_id, r.name
ORDER BY total_spent DESC
LIMIT 8;

-- 7) Fleet safety leaderboard                        [WINDOW FUNCTION: RANK()]
SELECT car_id, detections, incidents,
       RANK() OVER (ORDER BY incidents DESC, detections DESC) AS risk_rank
FROM (
    SELECT c.car_id,
           COUNT(DISTINCT d.detection_id) AS detections,
           COUNT(DISTINCT i.incident_id)  AS incidents
    FROM cars c
    LEFT JOIN detections d ON d.car_id = c.car_id
    LEFT JOIN incidents  i ON i.detection_id = d.detection_id
    GROUP BY c.car_id
) t
ORDER BY risk_rank
LIMIT 10;

-- 8) Low battery + distance to nearest station       [CORRELATED SUBQUERY + spatial]
SELECT c.car_id, ROUND(c.battery_pct) AS battery_pct,
       (SELECT ROUND(MIN(ST_Distance_Sphere(c.location, s.location)))
        FROM stations s) AS nearest_station_m
FROM cars c
WHERE c.status IN ('needs_charge', 'charging') OR c.battery_pct < 20
ORDER BY c.battery_pct ASC
LIMIT 10;

-- 9) Remote operator workload                        [LEFT JOIN + GROUP BY]
SELECT u.username, o.status AS operator_status,
       COUNT(h.request_id)        AS handled,
       SUM(h.status = 'resolved') AS resolved
FROM remote_operators o
JOIN app_users u ON u.user_id = o.user_id
LEFT JOIN help_requests h ON h.operator_id = o.operator_id
GROUP BY o.operator_id, u.username, o.status
ORDER BY handled DESC;

-- 10) Car utilization share                          [WINDOW: SUM() OVER ()]
SELECT c.car_id,
       COUNT(rd.ride_id) AS trips,
       ROUND(SUM(TIMESTAMPDIFF(MINUTE, rd.start_ts, rd.end_ts))) AS drive_minutes,
       ROUND(100.0 * COUNT(rd.ride_id) / SUM(COUNT(rd.ride_id)) OVER (), 1) AS pct_of_completed
FROM cars c
JOIN rides rd ON rd.car_id = c.car_id AND rd.status = 'completed'
GROUP BY c.car_id
ORDER BY trips DESC
LIMIT 10;

-- 11) Road network reach from node #1                [RECURSIVE CTE: graph traversal]
WITH RECURSIVE reachable AS (
    SELECT from_node_id AS node, to_node_id AS nxt, 1 AS hops
    FROM road_segments
    WHERE from_node_id = 1
    UNION ALL
    SELECT rs.from_node_id, rs.to_node_id, r.hops + 1
    FROM road_segments rs
    JOIN reachable r ON rs.from_node_id = r.nxt
    WHERE r.hops < 4
)
SELECT hops, COUNT(*) AS segments_reached
FROM reachable
GROUP BY hops
ORDER BY hops;

-- 12) Dispatch: claim the next ride request          [CONCURRENCY: FOR UPDATE SKIP LOCKED]
--     Two dispatchers can run this at once and never grab the same ride.
SELECT ride_id, rider_id, requested_ts
FROM rides
WHERE status = 'requested'
ORDER BY requested_ts
LIMIT 1
FOR UPDATE SKIP LOCKED;

-- ################  PART 2: VIEWS, DML, ALTER, TRIGGER AND MORE  ################
-- ---------------------------------------------------------------------
-- A. VIEWS
-- ---------------------------------------------------------------------
-- A1) Fleet overview: one row per car with model and sensor count
CREATE OR REPLACE VIEW v_fleet_overview AS
SELECT c.car_id, m.model_name, c.status, c.battery_pct,
       COUNT(s.sensor_id) AS sensors
FROM cars c
JOIN car_models m   ON m.model_id = c.model_id
LEFT JOIN sensors s ON s.car_id   = c.car_id
GROUP BY c.car_id, m.model_name, c.status, c.battery_pct;

-- A2) Ride details: rider, car, model and money in one place (4 joins)
CREATE OR REPLACE VIEW v_ride_details AS
SELECT r.ride_id, rd.name AS rider, r.status AS ride_status,
       c.car_id, m.model_name,
       TIMESTAMPDIFF(MINUTE, r.start_ts, r.end_ts) AS minutes,
       p.amount, p.kind
FROM rides r
JOIN riders rd     ON rd.rider_id = r.rider_id
JOIN cars c        ON c.car_id    = r.car_id
JOIN car_models m  ON m.model_id  = c.model_id
LEFT JOIN payments p ON p.ride_id = r.ride_id AND p.status = 'succeeded';

-- A3) Rider spend: aggregated view built on another view
CREATE OR REPLACE VIEW v_rider_spend AS
SELECT rider, COUNT(*) AS paid_rides,
       ROUND(SUM(IF(kind = 'charge', amount, -amount)), 2) AS net_spent
FROM v_ride_details
WHERE amount IS NOT NULL
GROUP BY rider;

SELECT * FROM v_fleet_overview WHERE status = 'needs_charge' ORDER BY battery_pct LIMIT 5;
SELECT * FROM v_rider_spend ORDER BY net_spent DESC LIMIT 5;

-- ---------------------------------------------------------------------
-- B. SELECT / WHERE / ORDER BY / GROUP BY / HAVING
-- ---------------------------------------------------------------------
-- B1) Models whose cars average under 60% battery  (HAVING on an aggregate)
SELECT model_name, COUNT(*) AS cars, ROUND(AVG(battery_pct),1) AS avg_battery
FROM v_fleet_overview
WHERE status <> 'offline'
GROUP BY model_name
HAVING AVG(battery_pct) < 60
ORDER BY avg_battery;

-- B2) Cars with 2+ maintenance jobs costing over $2,000 in total
SELECT car_id, COUNT(*) AS jobs, ROUND(SUM(cost),2) AS total_cost
FROM maintenance
GROUP BY car_id
HAVING COUNT(*) >= 2 AND SUM(cost) > 2000
ORDER BY total_cost DESC;

-- B3) Riders with at least 3 completed rides (WHERE filters rows, HAVING filters groups)
SELECT rider_id, COUNT(*) AS completed_rides
FROM rides
WHERE status = 'completed'
GROUP BY rider_id
HAVING COUNT(*) >= 3
ORDER BY completed_rides DESC, rider_id
LIMIT 10;

-- ---------------------------------------------------------------------
-- C. MULTIPLE JOINS (6 tables)
-- ---------------------------------------------------------------------
-- C1) Completed ride: rider, car and model, detections on that car, incident severity
SELECT rd.name, r.ride_id, m.model_name, d.object_type, i.severity
FROM rides r
JOIN riders rd      ON rd.rider_id     = r.rider_id
JOIN cars c         ON c.car_id        = r.car_id
JOIN car_models m   ON m.model_id      = c.model_id
JOIN detections d   ON d.car_id        = c.car_id
JOIN incidents i    ON i.detection_id  = d.detection_id
WHERE r.status = 'completed' AND i.severity = 'high'
ORDER BY r.ride_id
LIMIT 8;

-- C2) LEFT JOIN: every operator with the help requests they resolved (0 if none)
SELECT u.username, ro.skill_level, COUNT(h.request_id) AS resolved
FROM remote_operators ro
JOIN app_users u        ON u.user_id = ro.user_id
LEFT JOIN help_requests h ON h.operator_id = ro.operator_id AND h.status = 'resolved'
GROUP BY u.username, ro.skill_level
ORDER BY resolved DESC;

-- ---------------------------------------------------------------------
-- D. SUBQUERIES (nested, correlated, aggregate)
-- ---------------------------------------------------------------------
-- D1) Riders who spent more than the average rider (scalar aggregate subquery)
SELECT rider, net_spent
FROM v_rider_spend
WHERE net_spent > (SELECT AVG(net_spent) FROM v_rider_spend)
ORDER BY net_spent DESC
LIMIT 5;

-- D2) Cars that recorded a high-severity incident (nested IN, two levels)
SELECT car_id, status
FROM cars
WHERE car_id IN (SELECT car_id FROM detections
                 WHERE detection_id IN (SELECT detection_id FROM incidents
                                        WHERE severity = 'high'))
ORDER BY car_id;

-- D3) Cars that have never had an incident (correlated NOT EXISTS)
SELECT c.car_id, c.status
FROM cars c
WHERE NOT EXISTS (SELECT 1 FROM detections d
                  JOIN incidents i ON i.detection_id = d.detection_id
                  WHERE d.car_id = c.car_id)
ORDER BY c.car_id
LIMIT 8;

-- D4) Most expensive payment per rider (correlated aggregate subquery)
SELECT rd.name, p.amount
FROM payments p
JOIN rides r   ON r.ride_id = p.ride_id
JOIN riders rd ON rd.rider_id = r.rider_id
WHERE p.kind = 'charge'
  AND p.amount = (SELECT MAX(p2.amount) FROM payments p2
                  JOIN rides r2 ON r2.ride_id = p2.ride_id
                  WHERE r2.rider_id = r.rider_id AND p2.kind = 'charge')
ORDER BY p.amount DESC
LIMIT 5;

-- ---------------------------------------------------------------------
-- E. FUNCTIONS: string, math, date
-- ---------------------------------------------------------------------
-- E1) String functions
SELECT rider_id,
       UPPER(name)                              AS shout_name,
       SUBSTRING_INDEX(name, ' ', 1)            AS first_name,
       CONCAT(LEFT(email, LOCATE('@', email) - 1), ' at ',
              SUBSTRING_INDEX(email, '@', -1))  AS email_readable,
       LENGTH(name)                             AS name_len,
       LPAD(rider_id, 5, '0')                   AS member_no
FROM riders
ORDER BY rider_id
LIMIT 5;

-- E2) Math functions
SELECT car_id, battery_pct,
       ROUND(battery_pct)            AS rounded,
       CEIL(battery_pct / 10) * 10   AS bucket_up,
       FLOOR(battery_pct / 10) * 10  AS bucket_down,
       MOD(car_id, 5)                AS group_of_5,
       ROUND(SQRT(battery_pct), 2)   AS root,
       ABS(battery_pct - 50)         AS from_half
FROM cars
ORDER BY car_id
LIMIT 5;

-- E3) Date and time functions
SELECT ride_id, requested_ts,
       DATE_FORMAT(requested_ts, '%a %b %e, %Y %H:%i') AS pretty,
       DAYNAME(requested_ts)                           AS weekday,
       HOUR(requested_ts)                              AS hour_of_day,
       TIMESTAMPDIFF(MINUTE, start_ts, end_ts)         AS trip_minutes,
       DATEDIFF(CURDATE(), DATE(requested_ts))         AS days_ago
FROM rides
WHERE status = 'completed'
ORDER BY ride_id
LIMIT 5;

-- E4) Functions in a group: rides by weekday
SELECT DAYNAME(requested_ts) AS weekday, COUNT(*) AS rides,
       ROUND(AVG(TIMESTAMPDIFF(MINUTE, start_ts, end_ts)), 1) AS avg_minutes
FROM rides
WHERE status = 'completed'
GROUP BY DAYNAME(requested_ts), DAYOFWEEK(requested_ts)
ORDER BY DAYOFWEEK(requested_ts);

-- ---------------------------------------------------------------------
-- F. ALTER TABLE (kept: harmless, and safe to re-run)
-- ---------------------------------------------------------------------
ALTER TABLE riders ADD COLUMN IF NOT EXISTS phone VARCHAR(20) NULL AFTER email;
ALTER TABLE riders ADD INDEX IF NOT EXISTS ix_riders_signup (signup_date);
ALTER TABLE riders MODIFY COLUMN phone VARCHAR(25) NULL;
SHOW COLUMNS FROM riders;
SHOW INDEX FROM riders;

-- ---------------------------------------------------------------------
-- G. INSERT / UPDATE / DELETE  (inside a transaction, rolled back at the end)
-- ---------------------------------------------------------------------
START TRANSACTION;
SELECT COUNT(*) AS riders_before FROM riders;

-- G1) INSERT: a new rider, then a ride request from them (no car assigned yet)
INSERT INTO riders (name, email, phone, rating, signup_date)
VALUES ('Alex Demo', 'alex.demo@citydrive.ca', '705-555-0101', 4.50, CURDATE());
SET @rider = LAST_INSERT_ID();

INSERT INTO rides (rider_id, pickup, dropoff, requested_ts, status)
VALUES (@rider, POINT(-80.9740, 46.4480), POINT(-80.9900, 46.4900), NOW(), 'requested');
SET @ride = LAST_INSERT_ID();

-- G2) INSERT ... SELECT: a pending payment copied from a pricing rule
INSERT INTO payments (ride_id, kind, amount, status)
SELECT @ride, 'charge', base_fare, 'pending' FROM pricing_rules ORDER BY rule_id LIMIT 1;

-- G3) UPDATE with CASE: charging cars gain 10%, and go back to free at 80% or more
UPDATE cars
SET battery_pct = LEAST(100, battery_pct + 10),
    status = CASE WHEN battery_pct + 10 >= 80 THEN 'free' ELSE status END
WHERE status = 'charging';
SELECT ROW_COUNT() AS charging_cars_updated;

-- G4) UPDATE with a subquery: low-battery free cars go to charge,
--     and the rider's rating is nudged up
UPDATE cars SET status = 'needs_charge'
WHERE status = 'free' AND battery_pct < (SELECT * FROM (SELECT AVG(battery_pct) * 0.7 FROM cars) t);
SELECT ROW_COUNT() AS cars_sent_to_charge;
UPDATE riders SET rating = LEAST(5, rating + 0.25) WHERE rider_id = @rider;

SELECT r.ride_id, r.status, p.amount, p.status AS pay_status, rd.rating
FROM rides r JOIN payments p ON p.ride_id = r.ride_id JOIN riders rd ON rd.rider_id = r.rider_id
WHERE r.ride_id = @ride;

-- G5) DELETE: cancel the demo ride; remove its payment first (FK), then the ride and rider
DELETE FROM payments WHERE ride_id = @ride;
DELETE FROM rides    WHERE ride_id = @ride;
DELETE FROM riders   WHERE rider_id = @rider;
-- G6) DELETE with a condition: payments older than 20 November 2026
DELETE FROM payments WHERE paid_ts < '2026-11-20';
SELECT ROW_COUNT() AS old_payments_deleted;
SELECT COUNT(*) AS riders_after_delete FROM riders;

ROLLBACK;
SELECT COUNT(*) AS riders_after_rollback FROM riders;
SELECT COUNT(*) AS payments_after_rollback FROM payments;

-- ---------------------------------------------------------------------
-- H. OVER AND BEYOND: index check, trigger, stored procedure
-- ---------------------------------------------------------------------
-- H1) EXPLAIN shows the new B-tree index and the spatial index being used
--     (FORCE INDEX because the tables are tiny and the optimizer would scan)
EXPLAIN SELECT rider_id, name FROM riders FORCE INDEX (ix_riders_signup) WHERE signup_date >= '2026-01-01';
EXPLAIN SELECT car_id FROM cars FORCE INDEX (sx_cars_location) WHERE MBRContains(ST_GeomFromText('POLYGON((-81.1 46.3,-80.8 46.3,-80.8 46.6,-81.1 46.6,-81.1 46.3))'), location);

-- H2) Trigger: every car status change is written to audit_log
DROP TRIGGER IF EXISTS trg_cars_status_audit;
DELIMITER //
CREATE TRIGGER trg_cars_status_audit AFTER UPDATE ON cars
FOR EACH ROW
BEGIN
  IF NEW.status <> OLD.status THEN
    INSERT INTO audit_log (user_id, action, table_name, row_pk)
    VALUES (1, CONCAT('status ', OLD.status, ' -> ', NEW.status), 'cars', NEW.car_id);
  END IF;
END//
DELIMITER ;

-- H3) Stored procedure: finish a ride, free the car and record the payment
--     (the caller controls the transaction)
DROP PROCEDURE IF EXISTS sp_complete_ride;
DELIMITER //
CREATE PROCEDURE sp_complete_ride(IN p_ride BIGINT, IN p_amount DECIMAL(10,2))
BEGIN
  DECLARE v_car INT;
  SELECT car_id INTO v_car FROM rides WHERE ride_id = p_ride;
  UPDATE rides SET status = 'completed', end_ts = NOW() WHERE ride_id = p_ride;
  UPDATE cars  SET status = 'free' WHERE car_id = v_car;
  INSERT INTO payments (ride_id, kind, amount, status, paid_ts)
  VALUES (p_ride, 'charge', p_amount, 'succeeded', NOW());
END//
DELIMITER ;

-- Demo (rolled back so the data stays unchanged)
START TRANSACTION;
SET @ride = (SELECT ride_id FROM rides WHERE status = 'in_progress' ORDER BY ride_id LIMIT 1);
SELECT ride_id, status, car_id FROM rides WHERE ride_id = @ride;
UPDATE cars SET status = 'charging' WHERE car_id = (SELECT car_id FROM rides WHERE ride_id = @ride);
SELECT action, table_name, row_pk FROM audit_log ORDER BY log_id DESC LIMIT 1;   -- written by the trigger
CALL sp_complete_ride(@ride, 18.40);
SELECT r.ride_id, r.status, c.status AS car_status, p.amount, p.status AS pay_status
FROM rides r JOIN cars c ON c.car_id = r.car_id JOIN payments p ON p.ride_id = r.ride_id
WHERE r.ride_id = @ride ORDER BY p.payment_id DESC LIMIT 1;
ROLLBACK;
SELECT status AS ride_status_after_rollback FROM rides WHERE ride_id = @ride;
