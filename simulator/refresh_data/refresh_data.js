// Re-reads the CityDrive database and rewrites the data embedded in the simulator page.
// Usage:  node refresh_data.js                 (cars, zones, stations, models -> ../CityDrive Fleet Simulator.html)
//         node refresh_data.js --report        (also re-run report Queries 3-7 and 9-11)
//         node refresh_data.js other.html      (update another copy)
// Only the database-derived blocks change; the layout, animation and queries are untouched.
// Note: by default the stored report results (Queries 3-11) are left exactly as printed in the
// report. Several of those queries have ties and no tie-breaker, so re-running them can list tied
// rows in a different order (or pick different tied rows at a LIMIT cut-off) than the report shows.
const path = require("path");
require("dotenv").config({ path: path.join(__dirname, ".env") });
const mariadb = require("mariadb");
const fs = require("fs");

const ARGS = process.argv.slice(2);
const WITH_REPORT = ARGS.includes("--report");
const FILE = ARGS.find((a) => !a.startsWith("--")) || path.join(__dirname, "..", "CityDrive Fleet Simulator.html");
const pool = mariadb.createPool({
  host: process.env.DB_HOST || "127.0.0.1", port: Number(process.env.DB_PORT || 3306),
  user: process.env.DB_USER || "citydrive", password: process.env.DB_PASSWORD || "citydrive",
  database: process.env.DB_NAME || "citydrive", bigIntAsNumber: true, decimalAsNumber: true,
});
const r5 = (x) => Number(Number(x).toFixed(5));
const r2 = (x) => Number(Number(x).toFixed(2));

const REPORT = {
  Q3DATA: `SELECT z.name AS zone, COUNT(*) AS rides FROM rides r
    JOIN zones z ON z.zone_id = (SELECT z2.zone_id FROM zones z2 ORDER BY ST_Distance_Sphere(ST_Centroid(z2.boundary), r.pickup) LIMIT 1)
    GROUP BY z.name ORDER BY rides DESC LIMIT 8`,
  Q4DATA: `SELECT z.name AS zone, SUM(i.severity='high') AS high, SUM(i.severity='medium') AS medium, SUM(i.severity='low') AS low, COUNT(*) AS total
    FROM incidents i JOIN detections d ON d.detection_id=i.detection_id
    JOIN zones z ON z.zone_id=(SELECT z2.zone_id FROM zones z2 ORDER BY ST_Distance_Sphere(ST_Centroid(z2.boundary), d.location) LIMIT 1)
    GROUP BY z.name ORDER BY total DESC LIMIT 8`,
  Q5DATA: `SELECT DATE_FORMAT(paid_ts,'%Y-%m-%d') AS day, COUNT(*) AS payments, ROUND(SUM(IF(kind='charge',amount,-amount)),2) AS net_revenue
    FROM payments WHERE status='succeeded' GROUP BY DATE(paid_ts) ORDER BY DATE(paid_ts) DESC LIMIT 10`,
  Q6DATA: `SELECT r.rider_id, r.name, COUNT(DISTINCT rd.ride_id) AS rides, ROUND(SUM(p.amount),2) AS total_spent
    FROM riders r JOIN rides rd ON rd.rider_id=r.rider_id
    JOIN payments p ON p.ride_id=rd.ride_id AND p.kind='charge' AND p.status='succeeded'
    GROUP BY r.rider_id, r.name ORDER BY total_spent DESC LIMIT 8`,
  Q7DATA: `SELECT car_id, detections, incidents, RANK() OVER (ORDER BY incidents DESC, detections DESC) AS risk_rank FROM (
      SELECT c.car_id, COUNT(DISTINCT d.detection_id) AS detections, COUNT(DISTINCT i.incident_id) AS incidents
      FROM cars c LEFT JOIN detections d ON d.car_id=c.car_id LEFT JOIN incidents i ON i.detection_id=d.detection_id
      GROUP BY c.car_id) t ORDER BY risk_rank LIMIT 10`,
  Q9DATA: `SELECT u.username, o.status AS operator_status, COUNT(h.request_id) AS handled, SUM(h.status='resolved') AS resolved
    FROM remote_operators o JOIN app_users u ON u.user_id=o.user_id
    LEFT JOIN help_requests h ON h.operator_id=o.operator_id
    GROUP BY o.operator_id, u.username, o.status ORDER BY handled DESC`,
  Q10DATA: `SELECT c.car_id, COUNT(rd.ride_id) AS trips, ROUND(SUM(TIMESTAMPDIFF(MINUTE, rd.start_ts, rd.end_ts))) AS drive_minutes,
      ROUND(100.0*COUNT(rd.ride_id)/SUM(COUNT(rd.ride_id)) OVER (),1) AS pct_of_completed
    FROM cars c JOIN rides rd ON rd.car_id=c.car_id AND rd.status='completed'
    GROUP BY c.car_id ORDER BY trips DESC LIMIT 10`,
  Q11DATA: `WITH RECURSIVE reachable AS (
      SELECT from_node_id AS node, to_node_id AS nxt, 1 AS hops FROM road_segments WHERE from_node_id=1
      UNION ALL
      SELECT rs.from_node_id, rs.to_node_id, r.hops+1 FROM road_segments rs JOIN reachable r ON rs.from_node_id=r.nxt WHERE r.hops<4)
    SELECT hops, COUNT(*) AS segments_reached FROM reachable GROUP BY hops ORDER BY hops`,
};

// replace "const NAME=<json>;" (single line or multi-line) with fresh data
function setConst(html, name, value) {
  const re = new RegExp("const " + name + "=\\[[\\s\\S]*?\\];\\n");
  if (!re.test(html)) throw new Error("block not found in page: " + name);
  return html.replace(re, () => "const " + name + "=" + JSON.stringify(value) + ";\n");
}

(async () => {
  const c = await pool.getConnection();
  const zr = await c.query(`SELECT zone_id AS id, name, ST_Y(ST_Centroid(boundary)) AS lat, ST_X(ST_Centroid(boundary)) AS lng FROM zones ORDER BY zone_id`);
  const sr = await c.query(`SELECT station_id AS id, zone_id, ST_Y(location) AS lat, ST_X(location) AS lng FROM stations ORDER BY station_id`);
  const models = (await c.query(`SELECT model_name FROM car_models ORDER BY model_id`)).map((r) => r.model_name);
  const cr = await c.query(
    `SELECT c.car_id AS id, m.model_name AS model, c.status, c.battery_pct AS battery,
            ST_Y(c.location) AS lat, ST_X(c.location) AS lng,
            (SELECT COUNT(*) FROM rides rd WHERE rd.car_id = c.car_id) AS rides,
            (SELECT COUNT(*) FROM incidents i JOIN detections d ON d.detection_id = i.detection_id WHERE d.car_id = c.car_id) AS incidents
     FROM cars c JOIN car_models m ON m.model_id = c.model_id ORDER BY c.car_id`);
  const rep = {};
  if (WITH_REPORT) for (const [k, sql] of Object.entries(REPORT)) rep[k] = await c.query(sql);
  c.release();

  const zname = {}; zr.forEach((z) => (zname[z.id] = z.name));
  const zones = zr.map((z) => ({ id: z.id, name: z.name, lat: r5(z.lat), lng: r5(z.lng) }));
  const stations = sr.map((s) => ({ id: s.id, name: (zname[s.zone_id] || "Zone " + s.zone_id) + " depot", lat: r5(s.lat), lng: r5(s.lng) }));
  const dbcars = cr.map((x) => ({ id: x.id, model: x.model, status: x.status, battery: r2(x.battery), lat: r5(x.lat), lng: r5(x.lng), rides: Number(x.rides), incidents: Number(x.incidents) }));

  let html = fs.readFileSync(FILE, "utf8");
  html = setConst(html, "ZONES", zones);
  html = setConst(html, "STATIONS", stations);
  html = setConst(html, "MODELS", models);
  html = setConst(html, "DBCARS", dbcars);
  if (WITH_REPORT) for (const k of Object.keys(REPORT)) html = setConst(html, k, rep[k]);
  fs.writeFileSync(FILE, html);
  console.log(`updated ${FILE}\n  cars ${dbcars.length}, zones ${zones.length}, stations ${stations.length}, models ${models.length}, report queries ${WITH_REPORT ? Object.keys(REPORT).length : "kept as in report"}`);
  process.exit(0);
})().catch((e) => { console.error("FAILED:", e.message); process.exit(1); });
