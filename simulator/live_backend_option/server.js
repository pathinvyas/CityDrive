// CityDrive backend API (optional) — serves live fleet data from MariaDB.
// "/" opens the simulator page, "/map" opens a simple page that plots the cars straight from the database.
require("dotenv").config();
const express = require("express");
const mariadb = require("mariadb");
const path = require("path");

const pool = mariadb.createPool({
  host: process.env.DB_HOST || "127.0.0.1",
  port: Number(process.env.DB_PORT || 3306),
  user: process.env.DB_USER || "citydrive",
  password: process.env.DB_PASSWORD || "citydrive",
  database: process.env.DB_NAME || "citydrive",
  connectionLimit: 5,
  bigIntAsNumber: true,
  decimalAsNumber: true,
});

const app = express();

// Allow the Flutter web/desktop app (any origin) to call this API.
app.use((req, res, next) => {
  res.header("Access-Control-Allow-Origin", "*");
  res.header("Access-Control-Allow-Headers", "*");
  res.header("Access-Control-Allow-Methods", "GET,OPTIONS");
  if (req.method === "OPTIONS") return res.sendStatus(204);
  next();
});

async function q(sql, params) {
  const conn = await pool.getConnection();
  try { return await conn.query(sql, params); }
  finally { conn.release(); }
}

// Serve the pages: '/' = the simulator, '/map' = simple live view of the database.
app.get("/", (req, res) => res.sendFile(path.join(__dirname, "..", "CityDrive Fleet Simulator.html")));
app.get("/map", (req, res) => res.sendFile(path.join(__dirname, "citydrive_map.html")));

// 'POLYGON((lng lat, lng lat, ...))' -> [{lat, lng}, ...]
function parseRing(wkt) {
  const m = wkt && wkt.match(/\(\(([^)]+)\)\)/);
  if (!m) return [];
  return m[1].split(",").map((pair) => {
    const [lng, lat] = pair.trim().split(/\s+/).map(Number);
    return { lat, lng };
  });
}

app.get("/api/health", async (req, res) => {
  try { await q("SELECT 1"); res.json({ ok: true }); }
  catch (e) { res.status(500).json({ ok: false, error: String(e) }); }
});

// Every car with its live position, status and battery.
app.get("/api/cars", async (req, res) => {
  try {
    const rows = await q(
      `SELECT c.car_id, m.model_name, c.status, c.battery_pct,
              ST_X(c.location) AS lng, ST_Y(c.location) AS lat
       FROM cars c JOIN car_models m ON m.model_id = c.model_id
       ORDER BY c.car_id`);
    res.json(rows);
  } catch (e) { res.status(500).json({ error: String(e) }); }
});

// Charging stations.
app.get("/api/stations", async (req, res) => {
  try {
    const rows = await q(
      `SELECT station_id, zone_id, capacity,
              ST_X(location) AS lng, ST_Y(location) AS lat
       FROM stations ORDER BY station_id`);
    res.json(rows);
  } catch (e) { res.status(500).json({ error: String(e) }); }
});

// Service zones as polygons.
app.get("/api/zones", async (req, res) => {
  try {
    const rows = await q(
      `SELECT zone_id, name, congestion_level, ST_AsText(boundary) AS wkt FROM zones ORDER BY zone_id`);
    res.json(rows.map((r) => ({
      zone_id: r.zone_id, name: r.name,
      congestion_level: r.congestion_level, ring: parseRing(r.wkt),
    })));
  } catch (e) { res.status(500).json({ error: String(e) }); }
});

// Fleet status counts for the side panel.
app.get("/api/stats", async (req, res) => {
  try {
    const rows = await q(
      `SELECT status, COUNT(*) AS cars, ROUND(AVG(battery_pct),1) AS avg_battery
       FROM cars GROUP BY status ORDER BY cars DESC`);
    res.json(rows);
  } catch (e) { res.status(500).json({ error: String(e) }); }
});

const PORT = Number(process.env.PORT || 3000);
app.listen(PORT, () => console.log(`CityDrive API listening on http://localhost:${PORT}`));
