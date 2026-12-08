# CityDrive Fleet Simulator

An interactive map of the CityDrive robotaxi fleet for Greater Sudbury, built from the CityDrive
database (COSC 2307 final project). 60 cars drive the city's real streets, and a query console runs
the 12 report queries and marks the matching cars and zones on the map.

## Run it

Double-click **`CityDrive Fleet Simulator.html`**. That is all: it is one self-contained file with
no install and no server. It needs an internet connection only for the map tiles and for a one-time
snapping of the car routes to real streets. If the street service is unreachable, it falls back to
built-in routes and still runs.

## How it is linked to the database

The cars, zones, stations and car models in the page are the real rows from the CityDrive database,
read once and stored inside the HTML file. The results of report Queries 3-7 and 9-11 are the rows
printed in the report (taken from the Laurentian server run). The page does **not** hold a live
connection to MariaDB.

The real-time movement comes from the browser: a JavaScript timer runs every 750 ms and moves the
cars, drains batteries, sends low-battery cars to charge, and raises incidents. Queries 1, 2, 8 and
12 read this live fleet state; the others show the stored results. The scenario buttons (Dispatch,
Collision, Disengage, Surge) update the simulation and the event log; they do not insert rows into
the database. The two cars with status `offline` are treated as free in the animation.

## Folder contents

| Path | What it is |
|---|---|
| `CityDrive Fleet Simulator.html` | The simulator (open this). |
| `../db/` | The schema and sample data live in the repository-level `db/` folder. |
| `refresh_data/` | Optional: re-reads the database and refreshes the data inside the page. |
| `live_backend_option/` | Optional: a small Node/Express API that serves live data from MariaDB. |

## Optional: refresh the page from the database

If the data in MariaDB changes, update the page with:

    cd refresh_data
    cp .env.example .env        # edit DB_HOST / DB_USER / DB_PASSWORD / DB_NAME if needed
    npm install
    node refresh_data.js

This rewrites the cars, zones, stations and models inside the page and leaves everything else alone.
Add `--report` to also re-run Queries 3-7 and 9-11; those queries have ties and no tie-breaker, so
the tied rows may then appear in a different order than in the printed report.

To use a local copy of the database first (the Laurentian server is only reachable from campus or
the VPN), run `../db/setup_local.sql` as a MariaDB admin, then load `../db/schema.sql` and
`../db/seed.sql` into the new `citydrive` database, for example
`mysql -u citydrive -pcitydrive citydrive < ../db/schema.sql`.

## Optional: live API

    cd live_backend_option
    cp .env.example .env
    npm install
    npm start

Then open http://localhost:3000/map for a page that plots the cars straight from the database
(the API serves `/api/cars`, `/api/zones`, `/api/stations`, `/api/stats`). The main simulator page
is also served at http://localhost:3000/, but it still runs on its stored data.
