-- ============================================================
--  CityDrive schema  (Laurentian shared-server edition)
--  No CREATE DATABASE here: load it INTO your own database.
--      mysql -u <you> -p
--      MariaDB> use <you>db;
--      MariaDB> source schema.sql;
-- ============================================================

-- ============================================================
--  CityDrive — a city-wide robotaxi database
--  schema_mariadb.sql  |  Target: MariaDB 10.6+ (InnoDB)
--  10.2.1+ enforces CHECK and supports generated columns, CTEs,
--  window functions and InnoDB SPATIAL indexes. 10.6+ adds
--  SELECT ... FOR UPDATE SKIP LOCKED (used later in queries.sql).
-- ============================================================

-- ============================================================
--  FLEET
-- ============================================================
CREATE TABLE car_models (
  model_id     INT AUTO_INCREMENT PRIMARY KEY,
  model_name   VARCHAR(80)  NOT NULL UNIQUE,
  battery_kwh  DECIMAL(6,2) NOT NULL CHECK (battery_kwh > 0),
  sensor_suite VARCHAR(120)
) ENGINE=InnoDB;

CREATE TABLE cars (
  car_id      INT AUTO_INCREMENT PRIMARY KEY,
  model_id    INT NOT NULL,
  status      ENUM('free','on_ride','charging','needs_charge','offline')
              NOT NULL DEFAULT 'free',
  battery_pct DECIMAL(5,2) NOT NULL DEFAULT 100 CHECK (battery_pct BETWEEN 0 AND 100),
  location    POINT NOT NULL,
  CONSTRAINT fk_cars_model FOREIGN KEY (model_id)
      REFERENCES car_models(model_id) ON DELETE RESTRICT,
  SPATIAL INDEX sx_cars_location (location)
) ENGINE=InnoDB;

-- sensors: UNIQUE(car_id, sensor_id) lets detections use a composite FK,
-- which guarantees a detection's sensor belongs to the same car.
CREATE TABLE sensors (
  sensor_id INT AUTO_INCREMENT PRIMARY KEY,
  car_id    INT NOT NULL,
  type      ENUM('lidar','camera','radar') NOT NULL,
  health    DECIMAL(3,2) NOT NULL DEFAULT 1.00 CHECK (health BETWEEN 0 AND 1),
  CONSTRAINT fk_sensors_car FOREIGN KEY (car_id)
      REFERENCES cars(car_id) ON DELETE CASCADE,
  UNIQUE KEY uq_sensor_car (car_id, sensor_id)
) ENGINE=InnoDB;

CREATE TABLE maintenance (
  maint_id     INT AUTO_INCREMENT PRIMARY KEY,
  car_id       INT NOT NULL,
  type         VARCHAR(60)   NOT NULL,
  cost         DECIMAL(10,2) NOT NULL CHECK (cost >= 0),
  service_date DATE          NOT NULL,
  CONSTRAINT fk_maint_car FOREIGN KEY (car_id)
      REFERENCES cars(car_id) ON DELETE RESTRICT
) ENGINE=InnoDB;

-- ============================================================
--  CITY LAYOUT
-- ============================================================
CREATE TABLE zones (
  zone_id          INT AUTO_INCREMENT PRIMARY KEY,
  name             VARCHAR(80) NOT NULL UNIQUE,
  boundary         POLYGON     NOT NULL,
  congestion_level TINYINT     NOT NULL DEFAULT 0 CHECK (congestion_level BETWEEN 0 AND 5),
  SPATIAL INDEX sx_zones_boundary (boundary)
) ENGINE=InnoDB;

CREATE TABLE intersections (
  node_id  INT AUTO_INCREMENT PRIMARY KEY,
  location POINT NOT NULL,
  SPATIAL INDEX sx_nodes_location (location)
) ENGINE=InnoDB;

CREATE TABLE road_segments (
  segment_id   INT AUTO_INCREMENT PRIMARY KEY,
  zone_id      INT NOT NULL,
  from_node_id INT NOT NULL,
  to_node_id   INT NOT NULL,
  geom         LINESTRING NOT NULL,
  speed_limit  SMALLINT   NOT NULL CHECK (speed_limit BETWEEN 5 AND 120),
  CONSTRAINT fk_rs_zone FOREIGN KEY (zone_id)      REFERENCES zones(zone_id)         ON DELETE RESTRICT,
  CONSTRAINT fk_rs_from FOREIGN KEY (from_node_id) REFERENCES intersections(node_id) ON DELETE RESTRICT,
  CONSTRAINT fk_rs_to   FOREIGN KEY (to_node_id)   REFERENCES intersections(node_id) ON DELETE RESTRICT,
  CONSTRAINT chk_rs_nodes CHECK (from_node_id <> to_node_id),
  SPATIAL INDEX sx_rs_geom (geom)
) ENGINE=InnoDB;

CREATE TABLE stations (
  station_id INT AUTO_INCREMENT PRIMARY KEY,
  zone_id    INT      NOT NULL,
  capacity   SMALLINT NOT NULL CHECK (capacity > 0),
  location   POINT    NOT NULL,
  CONSTRAINT fk_st_zone FOREIGN KEY (zone_id)
      REFERENCES zones(zone_id) ON DELETE RESTRICT,
  SPATIAL INDEX sx_st_location (location)
) ENGINE=InnoDB;

-- ============================================================
--  DEMAND
-- ============================================================
CREATE TABLE riders (
  rider_id    INT AUTO_INCREMENT PRIMARY KEY,
  name        VARCHAR(100) NOT NULL,
  email       VARCHAR(160) NOT NULL UNIQUE,
  rating      DECIMAL(3,2) NOT NULL DEFAULT 5.00 CHECK (rating BETWEEN 0 AND 5),
  signup_date DATE         NOT NULL
) ENGINE=InnoDB;

-- rides: the generated column active_car_id + UNIQUE key is MySQL's stand-in
-- for a partial index — it enforces "at most one active ride per car".
CREATE TABLE rides (
  ride_id       BIGINT AUTO_INCREMENT PRIMARY KEY,
  rider_id      INT    NOT NULL,
  car_id        INT    NULL,
  pickup        POINT  NOT NULL,
  dropoff       POINT  NOT NULL,
  requested_ts  DATETIME NOT NULL,
  start_ts      DATETIME NULL,
  end_ts        DATETIME NULL,
  status        ENUM('requested','assigned','in_progress','completed','cancelled')
                NOT NULL DEFAULT 'requested',
  active_car_id INT GENERATED ALWAYS AS
                (IF(status IN ('assigned','in_progress'), car_id, NULL)) STORED,
  CONSTRAINT fk_rides_rider FOREIGN KEY (rider_id) REFERENCES riders(rider_id) ON DELETE RESTRICT,
  CONSTRAINT fk_rides_car   FOREIGN KEY (car_id)   REFERENCES cars(car_id)     ON DELETE RESTRICT,
  CONSTRAINT chk_ride_start CHECK (start_ts IS NULL OR start_ts >= requested_ts),
  CONSTRAINT chk_ride_end   CHECK (end_ts   IS NULL OR end_ts   >  start_ts),
  UNIQUE KEY uq_one_active_ride_per_car (active_car_id)
) ENGINE=InnoDB;

-- ============================================================
--  PERCEPTION AND SAFETY
-- ============================================================
CREATE TABLE detections (
  detection_id BIGINT AUTO_INCREMENT PRIMARY KEY,
  car_id       INT NOT NULL,
  sensor_id    INT NOT NULL,
  object_type  ENUM('pedestrian','cyclist','vehicle','debris','road_block','traffic_light') NOT NULL,
  confidence   DECIMAL(3,2) NOT NULL CHECK (confidence BETWEEN 0 AND 1),
  location     POINT    NOT NULL,
  ts           DATETIME NOT NULL,
  CONSTRAINT fk_det_sensor FOREIGN KEY (car_id, sensor_id)
      REFERENCES sensors(car_id, sensor_id) ON DELETE RESTRICT,
  SPATIAL INDEX sx_det_location (location),
  INDEX ix_det_car_ts     (car_id, ts),
  INDEX ix_det_type_conf  (object_type, confidence)
) ENGINE=InnoDB;

CREATE TABLE incidents (
  incident_id  BIGINT AUTO_INCREMENT PRIMARY KEY,
  detection_id BIGINT  NOT NULL UNIQUE,
  severity     ENUM('low','medium','high') NOT NULL,
  ts           DATETIME NOT NULL,
  reviewed     BOOLEAN  NOT NULL DEFAULT FALSE,
  CONSTRAINT fk_inc_det FOREIGN KEY (detection_id)
      REFERENCES detections(detection_id) ON DELETE RESTRICT
) ENGINE=InnoDB;

CREATE TABLE charging_sessions (
  session_id BIGINT AUTO_INCREMENT PRIMARY KEY,
  car_id     INT NOT NULL,
  station_id INT NOT NULL,
  start_ts   DATETIME NOT NULL,
  end_ts     DATETIME NULL,
  kwh_added  DECIMAL(6,2) NULL CHECK (kwh_added IS NULL OR kwh_added >= 0),
  CONSTRAINT fk_cs_car     FOREIGN KEY (car_id)     REFERENCES cars(car_id)        ON DELETE RESTRICT,
  CONSTRAINT fk_cs_station FOREIGN KEY (station_id) REFERENCES stations(station_id) ON DELETE RESTRICT,
  CONSTRAINT chk_cs_time   CHECK (end_ts IS NULL OR end_ts > start_ts)
) ENGINE=InnoDB;

-- ============================================================
--  ROUTING AND TRAFFIC
-- ============================================================
CREATE TABLE routes (
  route_id       BIGINT AUTO_INCREMENT PRIMARY KEY,
  ride_id        BIGINT NOT NULL,
  version        INT    NOT NULL,
  created_ts     DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  est_minutes    DECIMAL(6,2) NOT NULL CHECK (est_minutes > 0),
  is_active      BOOLEAN NOT NULL DEFAULT TRUE,
  active_ride_id BIGINT GENERATED ALWAYS AS (IF(is_active, ride_id, NULL)) STORED,
  CONSTRAINT fk_routes_ride FOREIGN KEY (ride_id) REFERENCES rides(ride_id) ON DELETE RESTRICT,
  UNIQUE KEY uq_route_ride_ver (ride_id, version),
  UNIQUE KEY uq_one_active_route (active_ride_id)
) ENGINE=InnoDB;

-- route_segments: weak entity, keyed by (route_id, seq_no) = an ordered path.
CREATE TABLE route_segments (
  route_id   BIGINT NOT NULL,
  seq_no     INT    NOT NULL CHECK (seq_no > 0),
  segment_id INT    NOT NULL,
  PRIMARY KEY (route_id, seq_no),
  CONSTRAINT fk_rseg_route FOREIGN KEY (route_id)   REFERENCES routes(route_id)         ON DELETE CASCADE,
  CONSTRAINT fk_rseg_seg   FOREIGN KEY (segment_id) REFERENCES road_segments(segment_id) ON DELETE RESTRICT
) ENGINE=InnoDB;

CREATE TABLE traffic_snapshots (
  snapshot_id   BIGINT AUTO_INCREMENT PRIMARY KEY,
  segment_id    INT      NOT NULL,
  ts            DATETIME NOT NULL,
  avg_speed_kmh DECIMAL(5,2) NOT NULL CHECK (avg_speed_kmh >= 0),
  vehicle_count INT          NOT NULL CHECK (vehicle_count >= 0),
  CONSTRAINT fk_ts_seg FOREIGN KEY (segment_id) REFERENCES road_segments(segment_id) ON DELETE RESTRICT,
  INDEX ix_ts_seg_ts (segment_id, ts)
) ENGINE=InnoDB;

CREATE TABLE road_closures (
  closure_id  BIGINT AUTO_INCREMENT PRIMARY KEY,
  segment_id  INT    NOT NULL,
  incident_id BIGINT NULL,
  reason      VARCHAR(120) NOT NULL,
  start_ts    DATETIME NOT NULL,
  end_ts      DATETIME NULL,
  CONSTRAINT fk_rc_seg FOREIGN KEY (segment_id)  REFERENCES road_segments(segment_id) ON DELETE RESTRICT,
  CONSTRAINT fk_rc_inc FOREIGN KEY (incident_id) REFERENCES incidents(incident_id)    ON DELETE SET NULL,
  CONSTRAINT chk_rc_time CHECK (end_ts IS NULL OR end_ts > start_ts)
) ENGINE=InnoDB;

-- ============================================================
--  PRICING AND PAYMENTS
-- ============================================================
-- Note: MySQL has no exclusion constraint, so "no overlapping rules per zone"
-- is enforced by a BEFORE INSERT/UPDATE trigger (see triggers.sql), not here.
CREATE TABLE pricing_rules (
  rule_id    INT AUTO_INCREMENT PRIMARY KEY,
  zone_id    INT NOT NULL,
  base_fare  DECIMAL(6,2) NOT NULL CHECK (base_fare >= 0),
  per_km     DECIMAL(5,2) NOT NULL CHECK (per_km   >= 0),
  per_min    DECIMAL(5,2) NOT NULL CHECK (per_min  >= 0),
  valid_from DATE NOT NULL,
  valid_to   DATE NOT NULL,
  CONSTRAINT fk_pr_zone  FOREIGN KEY (zone_id) REFERENCES zones(zone_id) ON DELETE RESTRICT,
  CONSTRAINT chk_pr_dates CHECK (valid_to > valid_from)
) ENGINE=InnoDB;

CREATE TABLE surge_events (
  surge_id INT AUTO_INCREMENT PRIMARY KEY,
  zone_id  INT NOT NULL,
  factor   DECIMAL(4,2) NOT NULL CHECK (factor >= 1),
  start_ts DATETIME NOT NULL,
  end_ts   DATETIME NOT NULL,
  CONSTRAINT fk_se_zone FOREIGN KEY (zone_id) REFERENCES zones(zone_id) ON DELETE RESTRICT,
  CONSTRAINT chk_se_time CHECK (end_ts > start_ts)
) ENGINE=InnoDB;

CREATE TABLE promo_codes (
  promo_id     INT AUTO_INCREMENT PRIMARY KEY,
  code         VARCHAR(30)  NOT NULL UNIQUE,
  discount_pct DECIMAL(5,2) NOT NULL CHECK (discount_pct BETWEEN 0 AND 100),
  max_uses     INT          NOT NULL DEFAULT 1 CHECK (max_uses > 0),
  expires_on   DATE         NOT NULL
) ENGINE=InnoDB;

-- ride_promos: join table for the many-to-many between rides and promo_codes.
CREATE TABLE ride_promos (
  ride_id  BIGINT NOT NULL,
  promo_id INT    NOT NULL,
  PRIMARY KEY (ride_id, promo_id),
  CONSTRAINT fk_rp_ride  FOREIGN KEY (ride_id)  REFERENCES rides(ride_id)        ON DELETE CASCADE,
  CONSTRAINT fk_rp_promo FOREIGN KEY (promo_id) REFERENCES promo_codes(promo_id) ON DELETE RESTRICT
) ENGINE=InnoDB;

CREATE TABLE payments (
  payment_id BIGINT AUTO_INCREMENT PRIMARY KEY,
  ride_id    BIGINT NOT NULL,
  kind       ENUM('charge','refund')            NOT NULL DEFAULT 'charge',
  amount     DECIMAL(10,2)                       NOT NULL CHECK (amount > 0),
  status     ENUM('pending','succeeded','failed') NOT NULL DEFAULT 'pending',
  paid_ts    DATETIME NULL,
  CONSTRAINT fk_pay_ride FOREIGN KEY (ride_id) REFERENCES rides(ride_id) ON DELETE RESTRICT
) ENGINE=InnoDB;

-- ============================================================
--  ACCESS CONTROL
-- ============================================================
CREATE TABLE app_users (
  user_id    INT AUTO_INCREMENT PRIMARY KEY,
  username   VARCHAR(60)  NOT NULL UNIQUE,
  email      VARCHAR(160) NOT NULL UNIQUE,
  created_ts DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP
) ENGINE=InnoDB;

CREATE TABLE roles (
  role_id   INT AUTO_INCREMENT PRIMARY KEY,
  role_name VARCHAR(40) NOT NULL UNIQUE
) ENGINE=InnoDB;

CREATE TABLE user_roles (
  user_id INT NOT NULL,
  role_id INT NOT NULL,
  PRIMARY KEY (user_id, role_id),
  CONSTRAINT fk_ur_user FOREIGN KEY (user_id) REFERENCES app_users(user_id) ON DELETE CASCADE,
  CONSTRAINT fk_ur_role FOREIGN KEY (role_id) REFERENCES roles(role_id)     ON DELETE CASCADE
) ENGINE=InnoDB;

CREATE TABLE audit_log (
  log_id     BIGINT AUTO_INCREMENT PRIMARY KEY,
  user_id    INT NOT NULL,
  action     VARCHAR(120) NOT NULL,
  table_name VARCHAR(64)  NOT NULL,
  row_pk     VARCHAR(64)  NOT NULL,
  ts         DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP,
  CONSTRAINT fk_al_user FOREIGN KEY (user_id) REFERENCES app_users(user_id) ON DELETE RESTRICT
) ENGINE=InnoDB;

-- ============================================================
--  REMOTE OPERATIONS
-- ============================================================
-- remote_operators is a specialization of app_users (one operator per user).
CREATE TABLE remote_operators (
  operator_id INT AUTO_INCREMENT PRIMARY KEY,
  user_id     INT NOT NULL UNIQUE,
  skill_level TINYINT NOT NULL CHECK (skill_level BETWEEN 1 AND 3),
  status      ENUM('offline','available','busy') NOT NULL DEFAULT 'offline',
  CONSTRAINT fk_ro_user FOREIGN KEY (user_id) REFERENCES app_users(user_id) ON DELETE RESTRICT
) ENGINE=InnoDB;

CREATE TABLE shifts (
  shift_id    INT AUTO_INCREMENT PRIMARY KEY,
  operator_id INT NOT NULL,
  start_ts    DATETIME NOT NULL,
  end_ts      DATETIME NOT NULL,
  CONSTRAINT fk_sh_op   FOREIGN KEY (operator_id) REFERENCES remote_operators(operator_id) ON DELETE CASCADE,
  CONSTRAINT chk_sh_time CHECK (end_ts > start_ts)
) ENGINE=InnoDB;

-- help_requests: a car asks a human for help; the CHECK ties status to assignment.
CREATE TABLE help_requests (
  request_id  BIGINT AUTO_INCREMENT PRIMARY KEY,
  car_id      INT NOT NULL,
  operator_id INT NULL,
  opened_ts   DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  resolved_ts DATETIME NULL,
  status      ENUM('open','assigned','resolved') NOT NULL DEFAULT 'open',
  outcome     VARCHAR(160) NULL,
  CONSTRAINT fk_hr_car FOREIGN KEY (car_id)      REFERENCES cars(car_id)                  ON DELETE RESTRICT,
  CONSTRAINT fk_hr_op  FOREIGN KEY (operator_id) REFERENCES remote_operators(operator_id) ON DELETE RESTRICT,
  CONSTRAINT chk_hr_assign CHECK (
      (status = 'open'  AND operator_id IS NULL)
   OR (status <> 'open' AND operator_id IS NOT NULL))
) ENGINE=InnoDB;

-- ============================================================
--  End of schema — 29 tables.
--  Next: seed.sql (populate), triggers.sql (logic), queries.sql (demo).
-- ============================================================
